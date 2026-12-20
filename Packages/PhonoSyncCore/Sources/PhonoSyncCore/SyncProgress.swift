import Foundation

/// 同步所处的阶段，界面按它显示进度条标题。
public enum SyncPhase: String, Codable, Equatable, Sendable {
    case idle
    /// 读取本机相册
    case scanningLocal
    /// 连接服务器 / 分页拉取云端列表
    case contactingServer
    case planning
    case uploading
    case downloading
    /// 云端已删除 → 删本机
    case deletingLocal
    /// 本机已删除 → 删云端
    case deletingCloud
    /// 清理云端墓碑记录
    case purging
    case finished
    case failed
    case cancelled
}

/// 一次同步过程中的实时进度快照。
public struct SyncProgress: Equatable, Sendable {
    public var phase: SyncPhase = .idle
    public var running: Bool = false
    public var totalTasks: Int = 0
    public var finishedTasks: Int = 0

    /// 当前正在处理的文件名与它自身的字节进度（分片续传时用于单文件百分比）
    public var itemName: String = ""
    public var itemDoneBytes: Int64 = 0
    public var itemTotalBytes: Int64 = 0

    public var uploadedCount: Int = 0
    public var downloadedCount: Int = 0
    public var localDeletedCount: Int = 0
    public var cloudDeletedCount: Int = 0
    public var failedCount: Int = 0

    public var startedAtMillis: Int64 = 0
    public var lastMessage: String = ""

    public var itemFraction: Double {
        guard itemTotalBytes > 0 else { return 0 }
        return min(1, max(0, Double(itemDoneBytes) / Double(itemTotalBytes)))
    }

    public var taskFraction: Double {
        guard totalTasks > 0 else { return 0 }
        return min(1, max(0, Double(finishedTasks) / Double(totalTasks)))
    }

    /// 整体进度：已完成任务 + 当前任务的部分进度。
    public var overallFraction: Double {
        guard totalTasks > 0 else { return phase == .finished ? 1 : 0 }
        let partial = Double(finishedTasks) + itemFraction
        return min(1, partial / Double(totalTasks))
    }

    public var isBusy: Bool {
        running || [.scanningLocal, .contactingServer, .planning, .uploading, .downloading,
                    .deletingLocal, .deletingCloud, .purging].contains(phase)
    }

    public static let idle = SyncProgress()

    public init() {}
}

/// 一条失败/告警记录。
public struct SyncIssue: Equatable, Sendable {
    public enum Stage: String, Sendable {
        case upload, download, deleteLocal, deleteCloud, purge, list, ping, plan
    }

    public let stage: Stage
    public let target: String
    public let message: String
    public let atMillis: Int64

    public init(stage: SyncIssue.Stage, target: String, message: String, atMillis: Int64) {
        self.stage = stage
        self.target = target
        self.message = message
        self.atMillis = atMillis
    }
}

/// 一轮同步结束后的汇总。
public struct SyncReport: Equatable, Sendable {
    public var uploaded: Int = 0
    public var downloaded: Int = 0
    public var localDeleted: Int = 0
    public var cloudDeleted: Int = 0
    public var adopted: Int = 0
    public var purged: Int = 0
    public var failed: Int = 0
    public var issues: [SyncIssue] = []
    public var startedAtMillis: Int64 = 0
    public var finishedAtMillis: Int64 = 0
    public var cancelled: Bool = false
    public var fatalMessage: String?

    public init() {}

    public var isClean: Bool { failed == 0 && fatalMessage == nil }

    public var summaryText: String {
        "\(uploaded) 上传 · \(downloaded) 下载 · \(localDeleted) 本地删除 · \(cloudDeleted) 云端删除"
            + (adopted > 0 ? " · \(adopted) 认领" : "")
            + (failed > 0 ? " · \(failed) 失败" : "")
    }
}
