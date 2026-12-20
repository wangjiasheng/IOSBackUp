import Foundation
import PhonoSyncCore

/// 一次上传要附带的元数据（全部走表单参数，服务端 `req.getParameter` 读取）。
struct UploadMeta {
    let name: String
    let mime: String
    let album: String
    let takenAtMillis: Int64
    let width: Int
    let height: Int
    let durationMillis: Int64
}

/// 上传结果（统一「单次上传」「分片上传」「服务端判重」三种路径）。
struct UploadOutcome {
    let cloudId: String
    let md5: String
    /// 服务端已存在同样内容，没有新写文件
    let duplicate: Bool
    let storedSize: Int64
}

/// 云端快照：正常照片 + 已删除的墓碑记录。
struct RemoteSnapshot {
    var photos: [RemotePhoto] = []
    /// 云端已删除（服务端保留记录，禁止再次上传）
    var tombstones: [String] = []
}

/// 相册备份服务（photobackup）接口封装。接口形态完全按服务端现状使用，不做任何改动。
final class BackupApi {
    /// 小文件直接 multipart，超过则走分片（服务端容器 multipart 上限约 512 MB）
    static let directUploadLimit: Int64 = 24 * 1024 * 1024
    static let pageSize = 300

    private let client: ApiClient
    private let deviceId: String
    private let deviceName: String

    init(client: ApiClient, deviceId: String, deviceName: String) {
        self.client = client
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    // ------------------------------------------------------------ 只读接口

    func ping() async throws -> PingInfo {
        try await client.get(PingInfo.self, path: "ping")
    }

    func stats() async throws -> StatsInfo {
        try await client.get(StatsInfo.self, path: "stats")
    }

    /// 分页拉取该用户的全部云端照片；`includeTombstones` 时再拉一遍 `state=deleted`。
    func snapshot(includeTombstones: Bool) async throws -> RemoteSnapshot {
        var result = RemoteSnapshot()
        var offset = 0
        while true {
            let page = try await client.get(
                PhotoListPage.self, path: "photos",
                query: ["offset": "\(offset)", "limit": "\(Self.pageSize)"]
            )
            result.photos.append(contentsOf: page.items)
            guard let next = PagedQuery.nextOffset(
                offset: offset, pageItemCount: page.items.count, total: page.total, limit: Self.pageSize
            ) else { break }
            offset = next
        }
        if includeTombstones {
            var cursor = 0
            while true {
                let page = try await client.get(
                    PhotoListPage.self, path: "photos",
                    query: ["offset": "\(cursor)", "limit": "\(Self.pageSize)", "state": "deleted"]
                )
                result.tombstones.append(contentsOf: page.items.map { $0.id })
                guard let next = PagedQuery.nextOffset(
                    offset: cursor, pageItemCount: page.items.count, total: page.total, limit: Self.pageSize
                ) else { break }
                cursor = next
            }
        }
        return result
    }

    func query(md5s: [String]) async throws -> Md5QueryResult {
        let batch = Array(md5s.prefix(500))
        return try await client.post(Md5QueryResult.self, path: "photos/query", form: ["md5s": batch.joined(separator: ",")])
    }

    // ------------------------------------------------------------ 上传

    /// 分片上传第一步：只发元数据，服务端按「文件名 + 大小」判重。
    /// 命中判重时可以直接省掉整文件导出与传输。
    func initiate(meta: UploadMeta, size: Int64, chunkSize: Int64) async throws -> UploadInitReply {
        try await client.post(
            UploadInitReply.self, path: "upload/init",
            form: [
                "name": meta.name,
                "totalSize": "\(size)",
                "chunkSize": "\(ChunkPlanner.clamp(chunkSize: chunkSize))",
                "mime": meta.mime,
                "album": meta.album,
                "takenAt": "\(meta.takenAtMillis)",
                "width": "\(meta.width)",
                "height": "\(meta.height)",
                "duration": "\(meta.durationMillis)",
                "deviceId": deviceId,
                "deviceName": deviceName,
            ]
        )
    }

    func upload(
        fileURL: URL, meta: UploadMeta, size: Int64, md5: String,
        chunkSize: Int64, prepared: UploadInitReply?
    ) async throws -> UploadOutcome {
        guard size > Self.directUploadLimit else {
            return try await uploadDirect(fileURL: fileURL, meta: meta, size: size, md5: md5)
        }
        return try await uploadChunked(fileURL: fileURL, meta: meta, size: size, md5: md5, chunkSize: chunkSize, prepared: prepared)
    }

    private func uploadDirect(
        fileURL: URL, meta: UploadMeta, size: Int64, md5: String
    ) async throws -> UploadOutcome {
        let data = try Data(contentsOf: fileURL)
        let boundary = "phono-\(UUID().uuidString)"
        // 文件的 Content-Type 由 multipart part 携带，服务端 /upload 从 part 读取 mimeType
        let fields: [String: String] = [
            "name": meta.name,
            "album": meta.album,
            "takenAt": "\(meta.takenAtMillis)",
            "width": "\(meta.width)",
            "height": "\(meta.height)",
            "duration": "\(meta.durationMillis)",
            "deviceId": deviceId,
            "deviceName": deviceName,
            "md5": md5,
        ]
        let body = Self.multipart(boundary: boundary, fields: fields, fileField: "file", fileName: meta.name, fileMime: meta.mime, fileData: data)
        let (payload, _) = try await client.raw(
            method: "POST", path: "upload", body: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: 600
        )
        let result = try JSONDecoder().decode(UploadResult.self, from: payload)
        return UploadOutcome(cloudId: result.id, md5: result.md5, duplicate: result.duplicate, storedSize: result.size)
    }

    /// 分片上传：`init` 拿会话 → 只补服务端缺的区间 → `complete` 二次校验入库。
    private func uploadChunked(
        fileURL: URL, meta: UploadMeta, size: Int64, md5: String,
        chunkSize: Int64, prepared: UploadInitReply?
    ) async throws -> UploadOutcome {
        let initReply: UploadInitReply
        if let prepared {
            initReply = prepared
        } else {
            initReply = try await initiate(meta: meta, size: size, chunkSize: chunkSize)
        }
        if initReply.isDuplicate {
            return UploadOutcome(cloudId: initReply.id, md5: initReply.md5, duplicate: true, storedSize: initReply.size)
        }
        guard var session = initReply.session else {
            throw ApiError.badResponse("分片初始化没有返回 uploadId")
        }
        let effectiveChunk = session.chunkSize > 0 ? session.chunkSize : chunkSize

        while true {
            let pending = ChunkPlanner.pendingChunks(total: session.totalSize, done: session.ranges, chunkSize: effectiveChunk)
            if pending.isEmpty { break }
            // 同一时刻只串行传一个分片，A13 上内存占用可控
            let range = pending[0]
            let bytes = try Self.readBytes(of: fileURL, range: range)
            let (payload, _) = try await client.postBytes(
                path: "upload/chunk",
                query: ["uploadId": session.uploadId, "offset": "\(range.start)"],
                bytes: bytes,
                timeout: 300
            )
            if let updated = try? JSONDecoder().decode(UploadSession.self, from: payload) {
                session = updated
            } else {
                // 响应不是会话结构时，回读一次服务端状态，避免本地推断出错
                session = try await client.get(
                    UploadSession.self, path: "upload/status", query: ["uploadId": session.uploadId]
                )
            }
            try Task.checkCancellation()
        }

        let result = try await completeOrRepair(
            fileURL: fileURL, uploadId: session.uploadId, md5: md5,
            chunkSize: effectiveChunk, totalSize: session.totalSize
        )
        return UploadOutcome(cloudId: result.id, md5: result.md5, duplicate: result.duplicate, storedSize: result.size)
    }

    /// 完成上传；若服务端整体 MD5 校验不一致（或分片没覆盖完整文件），照安卓端做法：
    /// 逐片比对本地与服务端区间 MD5，对不一致的片再用二分法定位到具体偏移，只重传那几片后重新 complete。
    private func completeOrRepair(
        fileURL: URL, uploadId: String, md5: String, chunkSize: Int64, totalSize: Int64
    ) async throws -> UploadResult {
        do {
            return try await client.post(
                UploadResult.self, path: "upload/complete",
                form: ["uploadId": uploadId, "md5": md5], timeout: 600
            )
        } catch let failure as ApiFailure where failure.statusCode == 400
            && (failure.message.contains("内容校验失败") || failure.message.contains("覆盖完整文件")) {
            try await repairInconsistentChunks(fileURL: fileURL, uploadId: uploadId, chunkSize: chunkSize, totalSize: totalSize)
            return try await client.post(
                UploadResult.self, path: "upload/complete",
                form: ["uploadId": uploadId, "md5": md5], timeout: 600
            )
        }
    }

    private func repairInconsistentChunks(fileURL: URL, uploadId: String, chunkSize: Int64, totalSize: Int64) async throws {
        let size = ChunkPlanner.clamp(chunkSize: chunkSize)
        var broken: [Int64] = []
        var seen = Set<Int64>()
        var start: Int64 = 0
        while start < totalSize {
            let end = min(start + size, totalSize)
            let same = try await rangeMatches(fileURL: fileURL, uploadId: uploadId, start: start, end: end)
            if !same {
                let offset = try await bisectInconsistent(
                    fileURL: fileURL, uploadId: uploadId, from: start, to: end, chunkSize: size, totalSize: totalSize
                )
                if seen.insert(offset).inserted {
                    broken.append(offset)
                }
            }
            start = end
            try Task.checkCancellation()
        }
        for offset in broken {
            let length = min(size, totalSize - offset)
            guard length > 0 else { continue }
            let bytes = try Self.readBytes(of: fileURL, range: ByteRange(start: offset, end: offset + length))
            _ = try await client.postBytes(
                path: "upload/chunk", query: ["uploadId": uploadId, "offset": "\(offset)"],
                bytes: bytes, timeout: 300
            )
            try Task.checkCancellation()
        }
    }

    /// 二分定位（与安卓端 BackupManager.bisect 同逻辑）：比较 [left, mid) 前半段，
    /// 不一致 → 该半段所在的整片就是坏片，直接返回片起点；一致 → 区间缩到后半段继续。
    private func bisectInconsistent(
        fileURL: URL, uploadId: String, from a: Int64, to b: Int64, chunkSize: Int64, totalSize: Int64
    ) async throws -> Int64 {
        var left = a
        var right = b
        while right - left >= chunkSize {
            let mid = (left + right) / 2
            let same = try await rangeMatches(fileURL: fileURL, uploadId: uploadId, start: left, end: mid)
            if !same {
                return left - (left % chunkSize)
            }
            left = mid
        }
        return min(max(left - (left % chunkSize), 0), max(0, totalSize - 1))
    }

    private func rangeMatches(fileURL: URL, uploadId: String, start: Int64, end: Int64) async throws -> Bool {
        let local = try Hashing.md5Hex(of: fileURL, start: start, end: end)
        let reply: RangeMd5Reply = try await client.get(
            RangeMd5Reply.self, path: "upload/range-md5",
            query: ["uploadId": uploadId, "start": "\(start)", "end": "\(end)"]
        )
        return local.caseInsensitiveCompare(reply.md5) == .orderedSame
    }

    // ------------------------------------------------------------ 下载 / 删除

    func download(photo: RemotePhoto, to destination: URL) async throws -> URL {
        try await client.download(to: destination, path: "photos/\(photo.id)/content")
    }

    func thumbURLString(for photo: RemotePhoto) -> String { photo.thumbUrl }

    func batchDelete(_ items: [PendingRemoteDelete]) async throws -> Int {
        guard !items.isEmpty else { return 0 }
        let result: BatchDeleteResult = try await client.post(
            BatchDeleteResult.self, path: "photos/batch-delete",
            form: ["ids": items.map { $0.batchItem }.joined(separator: ",")]
        )
        return result.deleted
    }

    /// 清掉云端墓碑：确认本机也没有了之后调用，避免 deleted 记录越积越多。
    func purgeDeleted(cloudIds: [String]) async throws -> Int {
        guard !cloudIds.isEmpty else { return 0 }
        let result: PurgeResult = try await client.post(
            PurgeResult.self, path: "photos/purge-deleted",
            form: ["ids": cloudIds.joined(separator: ",")]
        )
        return result.purged
    }

    // ------------------------------------------------------------ 工具

    static func readBytes(of url: URL, range: ByteRange) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.start))
        guard let data = try handle.read(upToCount: Int(range.length)) else { return Data() }
        if Int64(data.count) != range.length {
            throw ApiError.badResponse("读取文件区间失败：期望 \(range.length) 字节，实际 \(data.count)")
        }
        return data
    }

    static func multipart(
        boundary: String, fields: [String: String], fileField: String,
        fileName: String, fileMime: String, fileData: Data
    ) -> Data {
        var body = Data()
        let dash = "--\(boundary)\r\n"
        for key in fields.keys.sorted() {
            guard let value = fields[key] else { continue }
            body.append(dash.data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        body.append(dash.data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(fileMime)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        return body
    }
}
