import Foundation
import UIKit
import PhonoSyncCore

/// 用户可改的设置，落在 UserDefaults。
/// 用户名是服务端的身份标识（服务端按「中文名 UTF-8 的 MD5」隔离照片），必须非空才能调接口。
final class AppSettings: ObservableObject {
    private enum Key {
        static let userName = "sync.userName"
        static let serverAddress = "sync.serverAddress"
        static let deviceId = "sync.deviceId"
        static let deviceName = "sync.deviceName"
        static let downloadFromCloud = "sync.downloadFromCloud"
        static let deleteLocalWhenCloudGone = "sync.deleteLocalWhenCloudGone"
        static let deleteCloudWhenLocalGone = "sync.deleteCloudWhenLocalGone"
        static let chunkSize = "sync.chunkSize"
        static let autoSyncOnOpen = "sync.autoSyncOnOpen"
    }

    private let defaults: UserDefaults

    @Published var userName: String { didSet { defaults.set(userName, forKey: Key.userName) } }
    /// 用户填写或发现得到的服务器地址，例如 `192.168.0.116:8080`
    @Published var serverAddress: String { didSet { defaults.set(serverAddress, forKey: Key.serverAddress) } }
    @Published var downloadFromCloud: Bool { didSet { defaults.set(downloadFromCloud, forKey: Key.downloadFromCloud) } }
    @Published var deleteLocalWhenCloudGone: Bool { didSet { defaults.set(deleteLocalWhenCloudGone, forKey: Key.deleteLocalWhenCloudGone) } }
    @Published var deleteCloudWhenLocalGone: Bool { didSet { defaults.set(deleteCloudWhenLocalGone, forKey: Key.deleteCloudWhenLocalGone) } }
    @Published var autoSyncOnOpen: Bool { didSet { defaults.set(autoSyncOnOpen, forKey: Key.autoSyncOnOpen) } }
    /// 分片大小（字节），0 表示跟随服务端默认值
    @Published var chunkSize: Int { didSet { defaults.set(chunkSize, forKey: Key.chunkSize) } }

    let deviceId: String
    let deviceName: String

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        userName = defaults.string(forKey: Key.userName) ?? ""
        serverAddress = defaults.string(forKey: Key.serverAddress) ?? ""
        downloadFromCloud = (defaults.object(forKey: Key.downloadFromCloud) as? Bool) ?? true
        deleteLocalWhenCloudGone = (defaults.object(forKey: Key.deleteLocalWhenCloudGone) as? Bool) ?? true
        deleteCloudWhenLocalGone = (defaults.object(forKey: Key.deleteCloudWhenLocalGone) as? Bool) ?? true
        autoSyncOnOpen = (defaults.object(forKey: Key.autoSyncOnOpen) as? Bool) ?? true
        chunkSize = (defaults.object(forKey: Key.chunkSize) as? Int) ?? 0

        if let existing = defaults.string(forKey: Key.deviceId), !existing.isEmpty {
            deviceId = existing
        } else {
            let created = "ios-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            defaults.set(created, forKey: Key.deviceId)
            deviceId = created
        }
        if let existing = defaults.string(forKey: Key.deviceName), !existing.isEmpty {
            deviceName = existing
        } else {
            let name = UIDevice.current.name
            defaults.set(name, forKey: Key.deviceName)
            deviceName = name
        }
    }

    var isReady: Bool { !userName.trimmed.isEmpty && !serverAddress.trimmed.isEmpty }

    var plannerOptions: SyncPlanner.Options {
        SyncPlanner.Options(
            downloadFromCloud: downloadFromCloud,
            deleteLocalWhenCloudGone: deleteLocalWhenCloudGone,
            deleteCloudWhenLocalGone: deleteCloudWhenLocalGone
        )
    }

    var effectiveChunkSize: Int64 {
        chunkSize > 0 ? Int64(chunkSize) : ChunkPlanner.serverDefaultChunkSize
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
