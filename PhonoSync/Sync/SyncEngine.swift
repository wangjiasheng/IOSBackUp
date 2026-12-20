import Foundation
import Photos
import PhonoSyncCore
import UniformTypeIdentifiers

enum SyncEngineError: LocalizedError {
    case missingServer
    case missingAsset(String)
    case importFailed(String)
    case libraryDenied

    var errorDescription: String? {
        switch self {
        case .missingServer: return "还没有可用的服务器地址"
        case .missingAsset(let id): return "相册里已经找不到这个资源：\(id)"
        case .importFailed(let name): return "写入相册失败：\(name)"
        case .libraryDenied: return "相册权限不足，请在系统设置里允许「所有照片」"
        }
    }
}

/// 一轮同步的执行器：扫描 → 拉云端列表 → 计算计划 → 按「上传 / 下载 / 删本机 / 删云端 / 清墓碑」执行。
///
/// 单步失败只记一条问题继续往下走；只有连不上服务器这类整体问题才终止本轮。
/// 映射表每处理若干项落一次盘，中途退出下次继续。
final class SyncEngine {
    private static let batchLimit = 200
    /// 单个操作（上传 / 下载 / 删除 / 请求服务器）失败后的最大自动重试次数
    private static let maxRetries = 3

    private let api: BackupApi
    private let library: PhotoLibraryService
    private let store: JournalStore
    private let settings: AppSettings
    private let tempDirectory: URL
    private let publish: @Sendable (SyncProgress) -> Void

    init(
        api: BackupApi, library: PhotoLibraryService, store: JournalStore, settings: AppSettings,
        tempDirectory: URL, publish: @escaping @Sendable (SyncProgress) -> Void
    ) {
        self.api = api
        self.library = library
        self.store = store
        self.settings = settings
        self.tempDirectory = tempDirectory
        self.publish = publish
    }

    func run() async -> SyncReport {
        var progress = SyncProgress()
        var report = SyncReport()
        progress.running = true
        let started = Int64(Date().timeIntervalSince1970 * 1000)
        progress.startedAtMillis = started
        report.startedAtMillis = started
        publish(progress)

        do {
            prepare()
            guard library.access.canSync else { throw SyncEngineError.libraryDenied }
            try await scan(&progress)
            let remote = try await loadCloud(&progress)
            let plan = SyncPlanner.plan(
                local: progressLocalAssets, remote: remote,
                journal: journal.entries, options: options
            )
            progress.totalTasks = plan.totalOperations
            publish(progress)

            try await adopt(plan.adoptions, progress: &progress, report: &report)
            try await performUploads(plan.uploads, progress: &progress, report: &report)
            try await performDownloads(plan.downloads, progress: &progress, report: &report)
            try await deleteLocal(plan.localDeleteIds, progress: &progress, report: &report)
            try await deleteCloud(plan.remoteDeletes, progress: &progress, report: &report)
            try await purgeTombstones(plan.purges, progress: &progress, report: &report)

            await store.replace(journal)
            progress.phase = .finished
            progress.itemName = ""
            progress.lastMessage = report.summaryText
        } catch is CancellationError {
            progress.phase = .cancelled
            report.cancelled = true
            await flush()
        } catch let failure as ApiFailure {
            progress.phase = .failed
            report.fatalMessage = failure.message
            await flush()
        } catch {
            progress.phase = .failed
            report.fatalMessage = error.localizedDescription
            await flush()
        }
        progress.running = false
        report.finishedAtMillis = Int64(Date().timeIntervalSince1970 * 1000)
        publish(progress)
        return report
    }

    // ------------------------------------------------------------ 阶段

    private var journal = SyncJournal()
    private var progressLocalAssets: [LocalAsset] = []
    /// 当前用户在服务端的 user_id（服务端按中文名 UTF-8 的 MD5 隔离数据），批量删除要用
    private var cloudUserId = ""
    /// 从设置里取一次，避免后台任务反复读主线程对象
    private var options = SyncPlanner.Options()
    private var chunkSize = ChunkPlanner.serverDefaultChunkSize

    func prepare() {
        options = settings.plannerOptions
        chunkSize = settings.effectiveChunkSize
    }

    private func scan(_ progress: inout SyncProgress) async throws {
        progress.phase = .scanningLocal
        progress.lastMessage = "读取本机相册…"
        publish(progress)

        journal = await store.current()
        let assets = library.scan()
        let unmapped = Set(assets.filter { journal.entry(localId: $0.localId) == nil }.map { $0.localId })
        var resolved: [LocalAsset] = []
        resolved.reserveCapacity(assets.count)
        let sizes = unmapped.isEmpty ? [:] : await library.sizes(for: unmapped)
        for asset in assets {
            var copy = asset
            if let size = sizes[asset.localId], size > 0 { copy.byteSize = size }
            resolved.append(copy)
        }
        progressLocalAssets = resolved
    }

    private func loadCloud(_ progress: inout SyncProgress) async throws -> [RemotePhoto] {
        progress.phase = .contactingServer
        progress.lastMessage = "连接服务器…"
        publish(progress)

        _ = try await withRetry { try await api.ping() }
        cloudUserId = (try? await api.stats())?.userId ?? ""
        let snapshot = try await withRetry { try await api.snapshot(includeTombstones: true) }
        var remote = snapshot.photos
        // 墓碑记录带进计划里，「云端已删 → 删本机」才判得出来
        for id in snapshot.tombstones {
            remote.append(RemotePhoto(id: id, deleted: true))
        }
        return remote
    }

    private func adopt(_ adoptions: [MediaAdoption], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !adoptions.isEmpty else { return }
        for adoption in adoptions {
            try Task.checkCancellation()
            journal.record(
                local: adoption.local, remoteId: adoption.remote.id, md5: adoption.remote.md5,
                userId: adoption.remote.userId, origin: .uploaded
            )
            report.adopted += 1
            progress.finishedTasks += 1
            progress.lastMessage = "认领 \(adoption.local.filename)"
            publish(progress)
        }
        await flush()
    }

    private func performUploads(_ assets: [LocalAsset], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !assets.isEmpty else { return }
        progress.phase = .uploading
        var rejectedByTombstone: [String] = []

        for asset in assets {
            try Task.checkCancellation()
            progress.itemName = asset.filename
            progress.itemTotalBytes = asset.byteSize
            progress.itemDoneBytes = 0
            publish(progress)
            do {
                let outcome = try await withRetry { try await upload(asset) }
                if !outcome.cloudId.isEmpty {
                    journal.record(
                        local: asset, remoteId: outcome.cloudId, md5: outcome.md5,
                        userId: cloudUserId, origin: .uploaded
                    )
                }
                report.uploaded += 1
            } catch let failure as ApiFailure where failure.isCloudDeleted {
                // 服务端拒绝：这张照片在云端是被删掉的 → 本机也该删
                rejectedByTombstone.append(asset.localId)
                report.issues.append(issue(.upload, asset.filename, failure.message))
            } catch {
                report.failed += 1
                progress.failedCount += 1
                report.issues.append(issue(.upload, asset.filename, error.localizedDescription))
            }
            progress.itemDoneBytes = 0
            progress.itemTotalBytes = 0
            progress.finishedTasks += 1
            publish(progress)
            await checkpoint(after: report.uploaded)
        }

        if !rejectedByTombstone.isEmpty {
            do {
                try await library.deleteAssets(localIds: rejectedByTombstone)
                report.localDeleted += rejectedByTombstone.count
                rejectedByTombstone.forEach { journal.remove(localId: $0) }
            } catch {
                report.failed += 1
                report.issues.append(issue(.deleteLocal, "\(rejectedByTombstone.count) 项", error.localizedDescription))
            }
        }
        await flush()
    }

    /// 单个资源上传：先只报元数据，服务端判重就直接省掉整文件导出。
    private func upload(_ asset: LocalAsset) async throws -> UploadOutcome {
        let kind = asset.kind
        let mime = Self.mime(for: asset.filename, kind: kind)
        let album = Self.album(for: kind)

        var prepared: UploadInitReply?
        if asset.byteSize > 0 {
            let reply = try await api.initiate(
                meta: UploadMeta(name: asset.filename, mime: mime, album: album, takenAtMillis: asset.takenAtMillis, width: asset.width, height: asset.height, durationMillis: asset.durationMillis),
                size: asset.byteSize,
                chunkSize: chunkSize
            )
            if reply.isDuplicate {
                return UploadOutcome(cloudId: reply.id, md5: reply.md5, duplicate: true, storedSize: reply.size)
            }
            prepared = reply
        }

        guard let photo = library.asset(for: asset.localId) else {
            journal.remove(localId: asset.localId)
            throw SyncEngineError.missingAsset(asset.localId)
        }
        let exported = try await library.export(photo, to: tempDirectory)
        defer { try? FileManager.default.removeItem(at: exported.url) }

        let md5 = try Hashing.md5Hex(of: exported.url)
        let meta = UploadMeta(
            name: exported.name, mime: exported.mime, album: album,
            takenAtMillis: exported.takenAtMillis, width: exported.width,
            height: exported.height, durationMillis: exported.durationMillis
        )
        let outcome = try await api.upload(
            fileURL: exported.url, meta: meta, size: exported.size, md5: md5,
            chunkSize: chunkSize, prepared: prepared
        )
        return outcome
    }

    private func performDownloads(_ photos: [RemotePhoto], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !photos.isEmpty else { return }
        progress.phase = .downloading
        for photo in photos {
            try Task.checkCancellation()
            progress.itemName = photo.name
            progress.itemTotalBytes = photo.size
            publish(progress)
            let target = tempDirectory.appendingPathComponent("\(UUID().uuidString)-\(PhotoLibraryService.sanitize(photo.name))")
            do {
                let kind: MediaKind = photo.isVideo ? .video : .photo
                let localId = try await withRetry {
                    _ = try await api.download(photo: photo, to: target)
                    return try await library.importMedia(from: target, kind: kind, takenAtMillis: photo.takenAt)
                }
                journal.record(
                    local: LocalAsset(localId: localId, kind: kind, filename: photo.name, byteSize: photo.size),
                    remoteId: photo.id, md5: photo.md5, userId: photo.userId, origin: .downloaded
                )
                report.downloaded += 1
            } catch {
                report.failed += 1
                progress.failedCount += 1
                report.issues.append(issue(.download, photo.name, error.localizedDescription))
            }
            try? FileManager.default.removeItem(at: target)
            progress.itemDoneBytes = 0
            progress.itemTotalBytes = 0
            progress.finishedTasks += 1
            publish(progress)
            await checkpoint(after: report.downloaded)
        }
        await flush()
    }

    private func deleteLocal(_ localIds: [String], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !localIds.isEmpty else { return }
        progress.phase = .deletingLocal
        progress.lastMessage = "删除本机 \(localIds.count) 项…"
        publish(progress)
        do {
            try await withRetry { try await library.deleteAssets(localIds: localIds) }
            localIds.forEach { journal.remove(localId: $0) }
            report.localDeleted += localIds.count
            progress.finishedTasks += localIds.count
        } catch {
            report.failed += 1
            report.issues.append(issue(.deleteLocal, "\(localIds.count) 项", error.localizedDescription))
        }
        await flush()
    }

    private func deleteCloud(_ deletes: [PendingRemoteDelete], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !deletes.isEmpty else { return }
        progress.phase = .deletingCloud
        for chunk in deletes.chunked(into: Self.batchLimit) {
            try Task.checkCancellation()
            do {
                let count = try await withRetry { try await api.batchDelete(chunk) }
                report.cloudDeleted += max(count, 0)
                chunk.forEach { journal.remove(cloudId: $0.cloudId) }
                progress.finishedTasks += chunk.count
                publish(progress)
            } catch {
                report.failed += chunk.count
                progress.failedCount += chunk.count
                report.issues.append(issue(.deleteCloud, "\(chunk.count) 项", error.localizedDescription))
            }
        }
        await flush()
    }

    private func purgeTombstones(_ cloudIds: [String], progress: inout SyncProgress, report: inout SyncReport) async throws {
        guard !cloudIds.isEmpty else { return }
        progress.phase = .purging
        for chunk in cloudIds.chunked(into: Self.batchLimit) {
            do {
                report.purged += try await withRetry { try await api.purgeDeleted(cloudIds: chunk) }
            } catch {
                report.issues.append(issue(.purge, "\(chunk.count) 条", error.localizedDescription))
            }
        }
    }

    // ------------------------------------------------------------ 失败重试

    /// 同步失败自动重试：最多重试 3 次，间隔 0.8s / 1.6s / 2.4s。
    private func withRetry<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                if error is CancellationError || Task.isCancelled || !Self.isRetryable(error) || attempt >= Self.maxRetries {
                    throw error
                }
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
            }
        }
    }

    /// 判断一个错误是否值得重试：取消、云端已删除（409）、磁盘不足（507）、权限不足、资源丢失等不重试。
    static func isRetryable(_ error: Error) -> Bool {
        if let failure = error as? ApiFailure {
            if failure.isCloudDeleted || failure.isOutOfStorage { return false }
            if failure.statusCode >= 400 && failure.statusCode < 500
                && failure.statusCode != 408 && failure.statusCode != 429 {
                return false
            }
            return true
        }
        if let engineError = error as? SyncEngineError {
            switch engineError {
            case .missingAsset, .libraryDenied:
                return false
            default:
                return true
            }
        }
        return true
    }

    // ------------------------------------------------------------ 小工具

    private func issue(_ stage: SyncIssue.Stage, _ target: String, _ message: String) -> SyncIssue {
        SyncIssue(stage: stage, target: target, message: message, atMillis: Int64(Date().timeIntervalSince1970 * 1000))
    }

    private func checkpoint(after processed: Int) async {
        guard processed > 0, processed % 10 == 0 else { return }
        await store.replace(journal)
    }

    private func flush() async {
        await store.replace(journal)
    }

    static func mime(for filename: String, kind: MediaKind) -> String {
        let path = (filename as NSString).pathExtension
        if !path.isEmpty, let type = UTType(filenameExtension: path.lowercased()), let mime = type.preferredMIMEType {
            return mime
        }
        return kind == .video ? "video/quicktime" : "image/jpeg"
    }

    static func album(for kind: MediaKind) -> String {
        kind == .video ? "视频" : "照片"
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0 ..< Swift.min($0 + size, count)]) }
    }
}
