import Foundation

// ---------------------------------------------------------------- 探活 / 统计

/// `GET api/ping`
public struct PingInfo: Codable, Equatable, Sendable {
    public let status: String
    public let service: String
    public let version: String
    /// 单次 multipart 上传的实际上限（字节），更大的文件要走分片上传。
    public let maxFileSize: Int64
    public let chunked: Bool
    public let chunkSize: Int64
    public let diskTotalBytes: Int64
    public let diskUsedBytes: Int64
    public let diskFreeBytes: Int64
    public let time: Int64
}

/// `GET api/stats`
public struct StatsInfo: Codable, Equatable, Sendable {
    public let status: String
    public let userId: String
    public let count: Int
    public let deletedCount: Int
    public let totalBytes: Int64
    public let lastUploadAt: Int64
    public let userCount: Int?
}

// ---------------------------------------------------------------- 照片

/// 服务端 `photos` 表的一行（`PhotoMeta.toJson` 的完整字段）。
/// 照片 id 是内容的 sha256（64 位十六进制），`md5` 用于同一用户内去重。
public struct RemotePhoto: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let md5: String
    public let userId: String
    public let userName: String
    public let name: String
    public let mimeType: String
    /// "photo" | "video"
    public let mediaType: String
    public let size: Int64
    public let album: String
    /// 拍摄时间（epoch 毫秒），未知时为 0。
    public let takenAt: Int64
    public let uploadedAt: Int64
    public let width: Int
    public let height: Int
    /// 视频时长（毫秒），照片为 0。
    public let duration: Int64
    public let deviceId: String
    public let deviceName: String
    public let deleted: Bool
    public let deletedAt: Int64
    /// 服务端返回的是相对路径（如 `/photobackup/api/photos/{id}/content`）。
    public let contentUrl: String
    public let thumbUrl: String

    public var isVideo: Bool { mediaType == "video" || mimeType.hasPrefix("video/") }

    private enum CodingKeys: String, CodingKey {
        case id, md5, userId, userName, name, mimeType, mediaType, size, album, takenAt,
             uploadedAt, width, height, duration, deviceId, deviceName, deleted, deletedAt,
             contentUrl, thumbUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { (try? c.decode(String.self, forKey: key)) ?? "" }
        func num(_ key: CodingKeys) -> Int64 { (try? c.decode(Int64.self, forKey: key)) ?? 0 }
        func small(_ key: CodingKeys) -> Int { (try? c.decode(Int.self, forKey: key)) ?? 0 }
        self.init(
            id: text(.id),
            md5: text(.md5),
            userId: text(.userId),
            userName: text(.userName),
            name: text(.name),
            mimeType: text(.mimeType),
            mediaType: text(.mediaType),
            size: num(.size),
            album: text(.album),
            takenAt: num(.takenAt),
            uploadedAt: num(.uploadedAt),
            width: small(.width),
            height: small(.height),
            duration: num(.duration),
            deviceId: text(.deviceId),
            deviceName: text(.deviceName),
            deleted: (try? c.decode(Bool.self, forKey: .deleted)) ?? false,
            deletedAt: num(.deletedAt),
            contentUrl: text(.contentUrl),
            thumbUrl: text(.thumbUrl)
        )
    }

    public init(
        id: String, md5: String = "", userId: String = "", userName: String = "", name: String = "",
        mimeType: String = "", mediaType: String = "photo", size: Int64 = 0, album: String = "",
        takenAt: Int64 = 0, uploadedAt: Int64 = 0, width: Int = 0, height: Int = 0,
        duration: Int64 = 0, deviceId: String = "", deviceName: String = "", deleted: Bool = false,
        deletedAt: Int64 = 0, contentUrl: String = "", thumbUrl: String = ""
    ) {
        self.id = id
        self.md5 = md5
        self.userId = userId
        self.userName = userName
        self.name = name
        self.mimeType = mimeType
        self.mediaType = mediaType
        self.size = size
        self.album = album
        self.takenAt = takenAt
        self.uploadedAt = uploadedAt
        self.width = width
        self.height = height
        self.duration = duration
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deleted = deleted
        self.deletedAt = deletedAt
        self.contentUrl = contentUrl
        self.thumbUrl = thumbUrl
    }
}

/// `GET api/photos?offset=&limit=&state=`（limit 上限 500）
public struct PhotoListPage: Codable, Equatable, Sendable {
    public let status: String
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let items: [RemotePhoto]
}

// ---------------------------------------------------------------- 上传

/// `POST api/upload` 与 `POST api/upload/complete` 的响应
public struct UploadResult: Codable, Equatable, Sendable {
    public let status: String
    /// true 表示服务端判定内容已存在，没有新写文件
    public let duplicate: Bool
    public let id: String
    public let md5: String
    public let verified: Bool
    public let userId: String
    public let name: String
    public let mimeType: String
    public let mediaType: String
    public let size: Int64
    public let takenAt: Int64
    public let width: Int
    public let height: Int
    public let duration: Int64
    public let contentUrl: String
    public let thumbUrl: String

    private enum CodingKeys: String, CodingKey {
        case status, duplicate, id, md5, verified, userId, name, mimeType, mediaType, size,
             takenAt, width, height, duration, contentUrl, thumbUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { (try? c.decode(String.self, forKey: key)) ?? "" }
        func num(_ key: CodingKeys) -> Int64 { (try? c.decode(Int64.self, forKey: key)) ?? 0 }
        func small(_ key: CodingKeys) -> Int { (try? c.decode(Int.self, forKey: key)) ?? 0 }
        status = text(.status)
        duplicate = (try? c.decode(Bool.self, forKey: .duplicate)) ?? false
        id = text(.id)
        md5 = text(.md5)
        verified = (try? c.decode(Bool.self, forKey: .verified)) ?? false
        userId = text(.userId)
        name = text(.name)
        mimeType = text(.mimeType)
        mediaType = text(.mediaType).isEmpty ? "photo" : text(.mediaType)
        size = num(.size)
        takenAt = num(.takenAt)
        width = small(.width)
        height = small(.height)
        duration = num(.duration)
        contentUrl = text(.contentUrl)
        thumbUrl = text(.thumbUrl)
    }
}

/// 分片上传的会话状态：`upload/init`、`upload/chunk`、`upload/status` 都返回它。
/// `ranges` 是服务端已收到的偏移区间列表，元素为 `[start, end)`（左闭右开）。
public struct UploadSession: Codable, Equatable, Sendable {
    public let status: String
    public let uploadId: String
    /// pending / uploading / completed …（以服务端 `upload_sessions.status` 为准）
    public let state: String
    public let totalSize: Int64
    public let chunkSize: Int64
    public let chunkCount: Int
    public let ranges: [[Int64]]
    public let doneBytes: Int64
    public let photoId: String
    public let md5: String
    public let sha256: String
    public let size: Int64
}

/// `POST api/upload/init` 的两种返回：
/// 1. 同名同大小已存在 → `{"status":"ok","duplicate":true,"id","name","md5","size"}`
/// 2. 新建会话 → 分片会话状态（与 `upload/status` 同结构）
/// 3. 该内容在云端已被删除 → HTTP 409 `{"status":"deleted","message":"…","id":"…"}`
public struct UploadInitReply: Codable, Equatable, Sendable {
    public let status: String
    public let duplicate: Bool
    public let id: String
    public let name: String
    public let md5: String
    public let size: Int64
    public let uploadId: String
    public let state: String
    public let totalSize: Int64
    public let chunkSize: Int64
    public let chunkCount: Int
    public let ranges: [[Int64]]
    public let doneBytes: Int64
    public let photoId: String
    public let sha256: String

    private enum CodingKeys: String, CodingKey {
        case status, duplicate, id, name, md5, size, uploadId, state, totalSize, chunkSize,
             chunkCount, ranges, doneBytes, photoId, sha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { (try? c.decode(String.self, forKey: key)) ?? "" }
        func num(_ key: CodingKeys) -> Int64 { (try? c.decode(Int64.self, forKey: key)) ?? 0 }
        status = text(.status)
        duplicate = (try? c.decode(Bool.self, forKey: .duplicate)) ?? false
        id = text(.id)
        name = text(.name)
        md5 = text(.md5)
        size = num(.size)
        uploadId = text(.uploadId)
        state = text(.state)
        totalSize = num(.totalSize)
        chunkSize = num(.chunkSize)
        chunkCount = (try? c.decode(Int.self, forKey: .chunkCount)) ?? 0
        ranges = (try? c.decode([[Int64]].self, forKey: .ranges)) ?? []
        doneBytes = num(.doneBytes)
        photoId = text(.photoId)
        sha256 = text(.sha256)
    }

    /// 命中服务端判重时，无需再传任何字节。
    public var isDuplicate: Bool { status == "ok" && duplicate && !id.isEmpty }

    public var session: UploadSession? {
        guard !uploadId.isEmpty else { return nil }
        return UploadSession(
            status: status, uploadId: uploadId, state: state, totalSize: totalSize,
            chunkSize: chunkSize, chunkCount: chunkCount, ranges: ranges, doneBytes: doneBytes,
            photoId: photoId, md5: md5, sha256: sha256, size: size
        )
    }
}

/// `GET api/upload/range-md5` 的响应：目标文件 `[start, end)` 区间的 MD5（逐区间比对 / 二分定位用）
public struct RangeMd5Reply: Codable, Equatable, Sendable {
    public let status: String
    public let start: Int64
    public let end: Int64
    public let md5: String
}

/// `POST api/photos/query` 的响应
public struct Md5QueryResult: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let md5: String
        /// active | deleted
        public let state: String
        public let id: String
    }

    public let status: String
    public let total: Int
    public let found: Int
    public let items: [Item]
    /// 服务端完全没有记录的 md5（既不是 active 也不是 deleted）
    public let missing: [String]
}

/// `POST api/photos/batch-delete`（参数 `item=userId:photoId`）
public struct BatchDeleteResult: Codable, Equatable, Sendable {
    public let status: String
    public let deleted: Int
    public let skipped: Int
    public let ids: [String]
}

/// `POST api/photos/purge-deleted`（清掉云端已删除的墓碑记录）
public struct PurgeResult: Codable, Equatable, Sendable {
    public let status: String
    public let purged: Int
    public let total: Int
}

/// 统一错误响应：`{"status":"error","message":"…"}`；409 时为 `{"status":"deleted","message":"…","id":"…"}`
public struct ApiReply: Codable, Equatable, Sendable {
    public let status: String
    public let message: String
    public let id: String

    private enum CodingKeys: String, CodingKey { case status, message, id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        message = (try? c.decode(String.self, forKey: .message)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
    }
}

/// 列表分页参数：服务端 `limit` 上限 500、默认 60。
public enum PagedQuery {
    public static let maxLimit = 500
    public static let recommendedLimit = 300

    public static func offset(nextOffset: Int, total: Int, fetched: Int, limit: Int) -> Int? {
        let next = nextOffset + limit
        return (fetched > 0 && next < total) ? next : nil
    }

    /// 逐页推进：返回下一页 offset，nil 表示结束。
    public static func nextOffset(offset: Int, pageItemCount: Int, total: Int, limit: Int) -> Int? {
        guard pageItemCount > 0 else { return nil }
        let next = offset + limit
        return next < total ? next : nil
    }
}
