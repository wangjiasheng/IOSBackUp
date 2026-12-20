import Foundation
import SwiftUI
import UIKit
import PhonoSyncCore

/// 应用状态与动作入口（主线程隔离），界面只和它打交道。
/// 服务端 /appupdate/api/ipas/update 返回的升级信息
struct UpdateCheckResponse: Decodable {
    let hasUpdate: Bool?
    let ready: Bool?
    let shortVersion: String?
    let buildVersion: String?
    let downloadUrl: String?
}

/// `GET /photobackup/api/contacts` 的响应：服务器上最近一次通讯录备份的概况
struct CloudContactsReply: Decodable {
    let status: String?
    let exists: Bool?
    let deviceName: String?
    let savedAt: Int64?
    let contactCount: Int?
    let phoneCount: Int?
}

/// 服务器上已备份的通讯录概况（界面展示用）
struct CloudContactsSummary: Equatable {
    let contactCount: Int
    let phoneCount: Int
    let deviceName: String
    let savedAtMillis: Int64
}

/// App 内升级提示（弹窗）
struct UpdatePrompt: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let downloadPage: URL
}

@MainActor
final class AppState: ObservableObject {
    let settings = AppSettings()

    @Published var progress = SyncProgress()
    @Published var contactsBusy = false
    @Published var contactsStatus: String = ""
    /// 本机通讯录权限与统计（首页 / 设置页展示「本机电话簿」信息）
    @Published var contactsAuth: ContactsAuthorization = .notDetermined
    @Published var localContactsSummary: ContactsBackup.LocalSummary?
    /// 服务器上已备份的通讯录概况（GET /photobackup/api/contacts）
    @Published var cloudContacts: CloudContactsSummary?
    @Published var cloudContactsLoaded = false
    @Published var cloudContactsError: String = ""
    @Published var updatePrompt: UpdatePrompt?
    @Published var updateStatus: String = ""
    /// 本地相册里已映射（已备份/已同步）的资源 id，用于相册页角标
    @Published var mappedLocalIds: Set<String> = []
    /// 云端相册列表
    @Published var remotePhotos: [RemotePhoto] = []
    @Published var remoteLoading = false
    @Published var remoteError: String = ""
    /// 备份 / 同步状态文案（设置页分别显示在对应卡片里）
    @Published var autoBackupStatus: String = "备份已开启"
    @Published var syncStatusText: String = "同步已关闭"
    @Published var runningMode: RunMode = .none
    @Published var diskPing: PingInfo?

    enum RunMode { case none, backup, sync }
    private var updateCheckInFlight = false
    private var promptedUpdateBuild: String?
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
        // 更新检查独立于相册权限弹窗，启动即并行发起
        Task { await self.checkForUpdate() }
        Task { await self.refreshContactsInfo() }
        access = await library.requestAccess()
        await refreshJournalStats()
        if settings.syncEnabled {
            syncEnabledNow()
        } else if settings.autoBackupEnabled, !didAutoSync, isReady, access.canSync {
            // 备份模式默认打开：打开 App 时只把手机独有新照片上传到服务器
            didAutoSync = true
            backupNow()
        } else if settings.autoSyncOnOpen, !didAutoSync, isReady, access.canSync {
            didAutoSync = true
            syncNow()
        }
    }

    /// 当前安装包的版本号，例如 "1.0.2 (6)"
    var appVersionText: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(short) (\(build))"
    }

    // ------------------------------------------------------------ 通讯录 / 升级

    /// 读取手机里的所有联系人及电话号码并备份到服务器（POST /photobackup/api/contacts）。
    func backupContacts() {
        guard !contactsBusy else { return }
        applyServerSettings()
        guard client.hasServer else {
            contactsStatus = "请先在设置里填写用户名和服务器地址"
            return
        }
        contactsBusy = true
        contactsStatus = "正在读取手机通讯录…"
        let api = self.client
        let deviceName = settings.deviceName
        Task.detached(priority: .userInitiated) {
            do {
                let granted = await ContactsBackup.requestAccess()
                guard granted else {
                    await MainActor.run {
                        self.contactsBusy = false
                        self.contactsAuth = .denied
                        self.localContactsSummary = nil
                        self.contactsStatus = "没有通讯录权限：请到 设置 → 隐私与安全性 → 通讯录 里允许「相册同步」"
                    }
                    return
                }
                let payload = try ContactsBackup.collect(deviceName: deviceName)
                let data = try JSONEncoder().encode(payload)
                _ = try await api.raw(method: "POST", path: "contacts", body: data,
                                       contentType: "application/json; charset=UTF-8", timeout: 60)
                await MainActor.run {
                    self.contactsBusy = false
                    self.contactsStatus = "已备份 \(payload.contactCount) 位联系人、\(payload.phoneCount) 个电话号码"
                    self.contactsAuth = .authorized
                    self.localContactsSummary = ContactsBackup.LocalSummary(
                        contactCount: payload.contactCount, phoneCount: payload.phoneCount
                    )
                    self.cloudContacts = CloudContactsSummary(
                        contactCount: payload.contactCount, phoneCount: payload.phoneCount,
                        deviceName: payload.deviceName, savedAtMillis: payload.savedAt
                    )
                    self.cloudContactsLoaded = true
                    self.cloudContactsError = ""
                }
            } catch {
                await MainActor.run {
                    self.contactsBusy = false
                    self.contactsStatus = "备份通讯录失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 刷新界面上的通讯录备份信息：本机通讯录统计（已授权才读，不主动弹授权框）+ 服务器上最近一次备份（GET /contacts）。
    func refreshContactsInfo() async {
        applyServerSettings()
        contactsAuth = ContactsBackup.authorization
        if contactsAuth == .authorized {
            let summary = await Task.detached(priority: .utility) {
                try? ContactsBackup.localSummary()
            }.value
            localContactsSummary = summary
        } else {
            localContactsSummary = nil
        }
        guard client.hasServer else {
            cloudContacts = nil
            cloudContactsLoaded = true
            cloudContactsError = "请先在设置里填写用户名和服务器地址"
            return
        }
        do {
            let (data, _) = try await client.raw(method: "GET", path: "contacts", timeout: 20)
            let reply = try JSONDecoder().decode(CloudContactsReply.self, from: data)
            if reply.exists == true {
                cloudContacts = CloudContactsSummary(
                    contactCount: reply.contactCount ?? 0, phoneCount: reply.phoneCount ?? 0,
                    deviceName: reply.deviceName ?? "", savedAtMillis: reply.savedAt ?? 0
                )
            } else {
                cloudContacts = nil
            }
            cloudContactsError = ""
        } catch {
            cloudContacts = nil
            cloudContactsError = error.localizedDescription
        }
        cloudContactsLoaded = true
    }

    /// 设置页 / 首页「本机通讯录」一行
    var localContactsLine: String {
        switch contactsAuth {
        case .authorized:
            if let s = localContactsSummary {
                return "本机：\(s.contactCount) 位联系人 · \(s.phoneCount) 个电话号码"
            }
            return "本机：正在统计通讯录…"
        case .notDetermined:
            return "本机：还没读取过通讯录（点「备份」时会申请通讯录权限）"
        case .denied:
            return "本机：没有通讯录权限，请到 系统设置 → 隐私与安全性 → 通讯录 里允许「相册同步」"
        }
    }

    /// 设置页 / 首页「服务器已备份」一行
    var cloudContactsLine: String {
        if !cloudContactsLoaded { return "服务器：正在查询已备份的通讯录…" }
        if let c = cloudContacts {
            let device = c.deviceName.isEmpty ? "" : "（\(c.deviceName)）"
            return "服务器：已备份 \(c.contactCount) 位联系人 · \(c.phoneCount) 个电话号码 · \(Self.formatMillis(c.savedAtMillis))\(device)"
        }
        if !cloudContactsError.isEmpty { return "服务器：查询失败（\(cloudContactsError)）" }
        return "服务器：还没有备份过通讯录"
    }

    private static func formatMillis(_ millis: Int64) -> String {
        guard millis > 0 else { return "时间未知" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }

    /// 检查服务器上是否有新版本（GET /appupdate/api/ipas/update），有则弹窗提示。
    /// 没填服务器地址时先自动发现服务器；showResult=true 时会把结果写进 updateStatus 供设置页显示。
    func checkForUpdate(showResult: Bool = false) async {
        if updateCheckInFlight { return }
        updateCheckInFlight = true
        defer { updateCheckInFlight = false }

        applyServerSettings()
        var server = BackupEndpoints.manual(settings.serverAddress)
        if server == nil {
            let discovery = DiscoveryClient()
            var found = await Task.detached(priority: .utility) { discovery.discover() }.value
            if found.isEmpty {
                found = await discovery.probeSubnet()
            }
            if let first = found.first {
                settings.serverAddress = first.addressLabel
                applyServerSettings()
                server = BackupEndpoints.manual(settings.serverAddress)
            }
        }
        guard let server, !server.baseUrl.isEmpty else {
            if showResult { updateStatus = "还没有填写服务器地址，也没有发现到服务器，无法检查更新" }
            return
        }
        let currentBuild = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
        var components = URLComponents(string: server.baseUrl + "/appupdate/api/ipas/update")
        components?.queryItems = [
            URLQueryItem(name: "bundleId", value: "com.phonobackup.sync"),
            URLQueryItem(name: "currentBuild", value: currentBuild)
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                if showResult { updateStatus = "检查更新失败：HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)" }
                return
            }
            let info = try JSONDecoder().decode(UpdateCheckResponse.self, from: data)
            guard info.hasUpdate == true else {
                if showResult { updateStatus = "当前已是最新版本 \(appVersionText)" }
                return
            }
            let newVersion = "\(info.shortVersion ?? "?") (\(info.buildVersion ?? "?"))"
            guard let page = URL(string: server.baseUrl + "/appupdate/download.html") else { return }
            let ready = info.ready ?? false
            let message = ready
                ? "服务器上已有新版本 \(newVersion)，是否去下载页更新？"
                : "服务器上已有新版本 \(newVersion)，正在准备签名，可稍后到下载页更新。"
            if showResult { updateStatus = "发现新版本 \(newVersion)" }
            let key = newVersion
            if !showResult && promptedUpdateBuild == key { return }
            promptedUpdateBuild = key
            updatePrompt = UpdatePrompt(title: "发现新版本 \(newVersion)", message: message, downloadPage: page)
        } catch {
            if showResult { updateStatus = "检查更新失败：\(error.localizedDescription)" }
            // 自动检查失败不打扰用户
        }
    }

    func refreshJournalStats() async {
        let journal = await journalStore.current()
        journalCount = journal.count
        journalBytes = journal.mappedBytes
        var ids = Set<String>()
        for key in journal.entries.keys { ids.insert(key) }
        mappedLocalIds = ids
    }

    /// 拉取云端相册列表（云端页用）。
    func loadRemote() async {
        guard !remoteLoading else { return }
        applyServerSettings()
        guard client.hasServer else {
            remoteError = "请先在设置里填写用户名和服务器地址"
            return
        }
        remoteLoading = true
        remoteError = ""
        do {
            remotePhotos = try await api.snapshot(includeTombstones: false).photos
        } catch {
            remoteError = "加载云端照片失败：\(error.localizedDescription)"
        }
        remoteLoading = false
    }

    /// 云端缩略图地址（AsyncImage 不能带自定义请求头，用户名放到 user 查询参数里）。
    func remoteThumbURL(for photo: RemotePhoto) -> URL? {
        let raw = photo.thumbUrl.isEmpty ? photo.contentUrl : photo.thumbUrl
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        guard let server = BackupEndpoints.manual(settings.serverAddress) else { return nil }
        // 服务端返回的 thumbUrl 已带上下文前缀（如 /photobackup/api/photos/{id}/thumb），直接拼服务器根地址
        let root = server.baseUrl.hasSuffix("/") ? String(server.baseUrl.dropLast()) : server.baseUrl
        var text = raw.hasPrefix("/") ? root + raw : root + "/" + raw
        let user = settings.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty, let encoded = user.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            text += (text.contains("?") ? "&" : "?") + "user=" + encoded
        }
        return URL(string: text)
    }

    /// 云端原图/原视频地址（查看大图用，同样把用户名放在 user 查询参数里）。
    func remoteContentURL(for photo: RemotePhoto) -> URL? {
        let raw = photo.contentUrl.isEmpty ? photo.thumbUrl : photo.contentUrl
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        guard let server = BackupEndpoints.manual(settings.serverAddress) else { return nil }
        let root = server.baseUrl.hasSuffix("/") ? String(server.baseUrl.dropLast()) : server.baseUrl
        var text = raw.hasPrefix("/") ? root + raw : root + "/" + raw
        let user = settings.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty, let encoded = user.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            text += (text.contains("?") ? "&" : "?") + "user=" + encoded
        }
        return URL(string: text)
    }

    /// 从云端删除选中的照片（仅云端）。
    func deleteRemote(_ photos: [RemotePhoto]) async {
        applyServerSettings()
        guard client.hasServer, !photos.isEmpty else { return }
        let items = photos.map { PendingRemoteDelete(cloudId: $0.id, userId: $0.userId) }
        do {
            _ = try await api.batchDelete(items)
            let removed = Set(photos.map { $0.id })
            remotePhotos = remotePhotos.filter { !removed.contains($0.id) }
        } catch {
            remoteError = "云端删除失败：\(error.localizedDescription)"
        }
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
        Task { await refreshContactsInfo() }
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
            diskPing = info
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

    /// 备份模式（只上传手机独有新照片到服务器）。
    func backupNow() {
        runEngine(backup: true)
    }

    /// 同步模式（开关打开时执行：双向同步 + 通讯录合并）。
    func syncEnabledNow() {
        runEngine(backup: false)
    }

    /// 手动「开始同步」按钮：完整双向同步。
    func syncNow() {
        runEngine(backup: false)
    }

    private func runEngine(backup: Bool) {
        guard syncTask == nil else { return }
        guard client.hasServer else {
            toast = "请先在设置里填写用户名和服务器地址"
            return
        }
        guard access.canSync else {
            toast = "相册权限不足：请在系统设置里允许访问「所有照片」"
            if backup { autoBackupStatus = "备份失败：没有相册权限" } else { syncStatusText = "同步失败：没有相册权限" }
            return
        }
        applyServerSettings()
        settings.backupOnlyRun = backup
        runningMode = backup ? .backup : .sync
        if backup { autoBackupStatus = "正在备份（只上传新照片）…" } else { syncStatusText = "正在同步…" }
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
            var contactLine = ""
            if !backup {
                contactLine = await ContactsBackup.mergeWithServer(api: self.client, deviceName: self.settings.deviceName)
            }
            await MainActor.run { [weak self] in
                UIApplication.shared.isIdleTimerDisabled = false
                guard let self else { return }
                self.settings.backupOnlyRun = false
                self.runningMode = .none
                self.lastReport = report
                self.issues = report.issues
                self.progress = SyncProgress()
                self.progress.phase = report.cancelled ? .cancelled : (report.fatalMessage == nil ? .finished : .failed)
                self.progress.lastMessage = report.fatalMessage ?? report.summaryText
                self.syncTask = nil
                let detail = report.summaryText + (contactLine.isEmpty ? "" : "；" + contactLine)
                if backup {
                    if report.cancelled {
                        self.autoBackupStatus = "备份已取消"
                    } else if let fatal = report.fatalMessage {
                        self.autoBackupStatus = "备份失败：\(fatal)"
                    } else {
                        self.autoBackupStatus = "备份完成：\(report.summaryText)"
                    }
                } else {
                    if report.cancelled {
                        self.syncStatusText = "同步已取消"
                    } else if let fatal = report.fatalMessage {
                        self.syncStatusText = "同步失败：\(fatal)"
                    } else {
                        self.syncStatusText = "同步完成：\(detail)"
                    }
                }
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
