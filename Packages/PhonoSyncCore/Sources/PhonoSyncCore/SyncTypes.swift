import Foundation

/// 媒体类型（与服务端 `mediaType` 字段口径一致）。
public enum MediaKind: String, Codable, Equatable, Sendable {
    case photo
    case video

    public init(mimeType: String) {
        self = mimeType.lowercased().hasPrefix("video/") ? .video : .photo
    }
}

/// 手机相册里的一条资源（iOS 端来自 `PHAsset`）。
/// `localId` 在 iOS 上是 `PHAsset.localIdentifier`，同一台设备内稳定。
public struct LocalAsset: Codable, Equatable, Identifiable, Sendable {
    public let localId: String
    public let kind: MediaKind
    /// 原始资源文件名，例如 `IMG_0234.HEIC` / `IMG_0234.JPG`
    public let filename: String
    /// 字节数；扫描阶段未查过的先记 0，真正要上传时再补
    public var byteSize: Int64
    /// 拍摄时间（epoch 毫秒），无 EXIF 时为 0
    public let takenAtMillis: Int64
    public let width: Int
    public let height: Int
    public let durationMillis: Int64

    public var id: String { localId }

    public init(
        localId: String, kind: MediaKind, filename: String, byteSize: Int64,
        takenAtMillis: Int64 = 0, width: Int = 0, height: Int = 0, durationMillis: Int64 = 0
    ) {
        self.localId = localId
        self.kind = kind
        self.filename = filename
        self.byteSize = byteSize
        self.takenAtMillis = takenAtMillis
        self.width = width
        self.height = height
        self.durationMillis = durationMillis
    }

    /// 服务端按「文件名 + 大小」判重（`upload/init` 的行为），这里用同一口径做认领匹配。
    public var nameSizeKey: String { "\(filename)|\(byteSize)" }
}

/// 一条已同步记录：本机资源 ↔ 云端照片 的映射。
public struct JournalEntry: Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable {
        /// 本机上传到云端的
        case uploaded
        /// 从云端下载进相册的
        case downloaded
    }

    public let localId: String
    /// 云端照片 id（内容 sha256）
    public let cloudId: String
    public let md5: String
    /// 云端所属用户 id（批量删除要拼 `userId:photoId`）
    public let userId: String
    public let filename: String
    public let byteSize: Int64
    public let kind: MediaKind
    public let origin: Origin
    public let syncedAtMillis: Int64

    public init(
        localId: String, cloudId: String, md5: String, userId: String = "", filename: String,
        byteSize: Int64, kind: MediaKind, origin: JournalEntry.Origin, syncedAtMillis: Int64
    ) {
        self.localId = localId
        self.cloudId = cloudId
        self.md5 = md5
        self.userId = userId
        self.filename = filename
        self.byteSize = byteSize
        self.kind = kind
        self.origin = origin
        self.syncedAtMillis = syncedAtMillis
    }
}

/// 云端已有、本机也有，但映射表里没记录（例如重装 App 后）：只补映射，不重复上传/下载。
public struct MediaAdoption: Equatable, Sendable {
    public let local: LocalAsset
    public let remote: RemotePhoto

    public init(local: LocalAsset, remote: RemotePhoto) {
        self.local = local
        self.remote = remote
    }
}

/// 需要从云端删除的一项。
public struct PendingRemoteDelete: Equatable, Sendable, Hashable {
    public let cloudId: String
    public let userId: String

    public init(cloudId: String, userId: String) {
        self.cloudId = cloudId
        self.userId = userId
    }

    /// 服务端 `batch-delete` 的 `item` 参数格式
    public var batchItem: String { "\(userId):\(cloudId)" }
}

/// 一次同步的执行计划（纯计算结果，不含副作用）。
public struct SyncPlan: Equatable, Sendable {
    public var uploads: [LocalAsset] = []
    public var downloads: [RemotePhoto] = []
    public var remoteDeletes: [PendingRemoteDelete] = []
    /// 需要在本机删除的资源 id
    public var localDeleteIds: [String] = []
    /// 云端已删除、本机也确认后不再需要，调 `purge-deleted` 清掉墓碑
    public var purges: [String] = []
    public var adoptions: [MediaAdoption] = []
    /// 两端都在、映射完好的数量
    public var matchedCount: Int = 0
    /// 映射表里已经失效、本次会直接移除的条目数
    public var prunedMappings: Int = 0

    public var isEmpty: Bool {
        uploads.isEmpty && downloads.isEmpty && remoteDeletes.isEmpty
            && localDeleteIds.isEmpty && adoptions.isEmpty
    }

    public var totalOperations: Int {
        uploads.count + downloads.count + remoteDeletes.count + localDeleteIds.count + adoptions.count
    }

    public init() {}

    public var uploadBytes: Int64 { uploads.reduce(0) { $0 + $1.byteSize } }
    public var downloadBytes: Int64 { downloads.reduce(0) { $0 + $1.size } }
}

/// 展示用的汇总数据。
public struct SyncOverview: Equatable, Sendable {
    public var localCount: Int = 0
    public var localBytes: Int64 = 0
    public var remoteCount: Int = 0
    public var remoteBytes: Int64 = 0
    public var mappedCount: Int = 0
    public var toUpload: Int = 0
    public var toDownload: Int = 0
    public var toDeleteLocal: Int = 0
    public var toDeleteRemote: Int = 0
    public var serverOnline: Bool = false

    public init() {}
}
