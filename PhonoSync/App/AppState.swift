import Foundation
import SwiftUI
import UIKit
import PhonoSyncCore

/// 应用状态与动作入口（主线程隔离），界面只和它打交道。
@MainActor
final class AppState: ObservableObject {
    let settings = AppSettings()

    @Published var progress = SyncProgress()
    @Published var lastReport: SyncReport?
    @Published var issues: [SyncIssue] = []
    @Published var access: LibraryAccess = .notDetermined
    @Published var serverStatus: String = "未连接"
    @Published var serverOnline = false
    @Published var discovered: [ServerInfo] = []
    @Published var discovering = false
    @Published var journalCount = 0
    @Published var journalBytes: Int64 = 0
    @Published var toast: String?

    private let library = PhotoLibraryService()
    private let client = ApiClient()
    private var api: BackupApi
    private let journalStore: JournalStore
    private let appDirectory: URL
    private let tempDirectory: URL
    private var syncTask: Task<Void, Never>?
    private var didAutoSync = false

    init() {
        let fm = FileManager.default
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory).appendingPathComponent("PhonoSync", isDirectory: true)
        appDirectory = support
        tempDirectory = fm.temporaryDirectory.appendingPathComponent("phono-sync", isDirectory: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        try? fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        journalStore = JournalStore(directory: support)
        api = BackupApi(client: client, deviceId: settings.deviceId, deviceName: settings.deviceName)
        applyServerSettings()
    }

    // ------------------------------------------------------------ 生命周期

    var isReady: Bool { settings.isReady }

    /// 首次进入：申请相册权限、读映射表、按设置决定是否自动开跑。
    func onAppear() async {
        access = await library.requestAccess()
        await refreshJournalStats()
        if settings.autoSyncOnOpen, !didAutoSync, isReady, access.canSync {
            didAutoSync = true
            syncNow()
        }
    }

    func refreshJournalStats() async {
        let journal = await journalStore.current()
        journalCount = journal.count
        journalBytes = journal.mappedBytes
    }

    // ------------------------------------------------------------ 服务器

    /// 把设置里的地址/用户名同步到网络层。
    func applyServerSettings() {
        let base = BackupEndpoints.manual(settings.serverAddress).flatMap { BackupEndpoints.base(from: $0) }
        client.configure(base: base, userName: settings.userName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func saveSettings() {
        applyServerSettings()
        Task { await verifyServer() }
    }

    func verifyServer() async {
        applyServerSettings()
        guard client.hasServer else {
            serverStatus = "未连接"
            serverOnline = false
            return
        }
        do {
            let info = try await api.ping()
            serverOnline = true
            serverStatus = "已连接 · v\(info.version) · 分片 \(ByteCountFormatter.string(fromByteCount: info.chunkSize, countStyle: .file))"
        } catch {
            serverOnline = false
            serverStatus = "连接失败：\(error.localizedDescription)"
        }
    }

    func discoverServers() {
        guard !discovering else { return }
        discovering = true
        Task.detached(priority: .userInitiated) {
            let discovery = DiscoveryClient()
            var found = discovery.discover()
            if found.isEmpty {
                // UDP 广播被系统/路由器拦截时，退回扫描本网段的发现接口
                found = await discovery.probeSubnet()
            }
            await MainActor.run {
                self.discovered = found
                self.discovering = false
                if found.isEmpty {
                    self.toast = "没有发现到服务器，请确认手机和服务器在同一个局域网，并在系统设置里允许本 App 访问「本地网络」"
                }
            }
        }
    }

    func useServer(_ info: ServerInfo) {
        settings.serverAddress = info.addressLabel
        applyServerSettings()
        serverStatus = "已选择 \(info.addressLabel)，正在探测…"
        Task { await verifyServer() }
    }

    func probeTypedAddress() async {
        let raw = settings.serverAddress
        guard !raw.isEmpty else { return }
        applyServerSettings()
        serverStatus = "正在探测 \(raw)…"
        do {
            let info = try await DiscoveryClient().probe(address: raw)
            serverOnline = true
            serverStatus = "已连接 · \(info.name.isEmpty ? info.addressLabel : info.name)"
        } catch {
            // 发现接口不可用就退回直接探活 photobackup
            await verifyServer()
        }
    }

    // ------------------------------------------------------------ 同步

    func syncNow() {
        guard syncTask == nil else { return }
        guard client.hasServer else {
            toast = "请先在设置里填写用户名和服务器地址"
            return
        }
        guard access.canSync else {
            toast = "相册权限不足：请在系统设置里允许访问「所有照片」"
            return
        }
        applyServerSettings()
        progress = SyncProgress()
        issues = []
        toast = nil
        // 大视频上传要几分钟，期间自动锁屏会让 App 被挂起、连接被系统掐断（服务端看到 Connection reset）。
        // 同步期间让屏幕保持常亮，结束后恢复系统设置。
        UIApplication.shared.isIdleTimerDisabled = true

        syncTask = Task { [weak self] in
            guard let self else { return }
            let engine = SyncEngine(
                api: self.api,
                library: self.library,
                store: self.journalStore,
                settings: self.settings,
                tempDirectory: self.tempDirectory
            ) { snapshot in
                Task { @MainActor [weak self] in
                    self?.progress = snapshot
                }
            }
            let report = await engine.run()
            await MainActor.run { [weak self] in
                UIApplication.shared.isIdleTimerDisabled = false
                guard let self else { return }
                self.lastReport = report
                self.issues = report.issues
                self.progress = SyncProgress()
                self.progress.phase = report.cancelled ? .cancelled : (report.fatalMessage == nil ? .finished : .failed)
                self.progress.lastMessage = report.fatalMessage ?? report.summaryText
                self.syncTask = nil
                if let fatal = report.fatalMessage {
                    self.toast = fatal
                }
            }
            await self.refreshJournalStats()
        }
    }

    func cancelSync() {
        syncTask?.cancel()
    }

    var syncing: Bool { syncTask != nil }

    /// 手动删除一条映射（只影响本机记录，不动照片）
    func forgetMapping(localId: String) {
        Task {
            var journal = await journalStore.current()
            journal.remove(localId: localId)
            await journalStore.replace(journal)
            await refreshJournalStats()
        }
    }
}
