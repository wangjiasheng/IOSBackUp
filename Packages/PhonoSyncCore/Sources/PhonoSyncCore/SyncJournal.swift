import Foundation

/// 本机资源 ↔ 云端照片的映射表。持久化为一份 JSON（文件读写由平台侧完成）。
///
/// 它是双向删除能够成立的前提：只有知道「这张本机照片对应云端哪个 id」，
/// 才能把本机删除动作反馈到云端；反过来云端记录消失时也才知道该删本机哪一张。
public struct SyncJournal: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let fileName = "sync-journal-v1.json"

    public var version: Int
    /// key = localId
    public var entries: [String: JournalEntry]

    public init(version: Int = SyncJournal.currentVersion, entries: [String: JournalEntry] = [:]) {
        self.version = version
        self.entries = entries
    }

    public var count: Int { entries.count }
    public var localIds: Set<String> { Set(entries.keys) }
    public var cloudIds: Set<String> { Set(entries.values.map { $0.cloudId }) }
    public var mappedBytes: Int64 { entries.values.reduce(Int64(0)) { $0 + $1.byteSize } }

    public func entry(localId: String) -> JournalEntry? { entries[localId] }

    public func entries(cloudId: String) -> [JournalEntry] {
        entries.values.filter { $0.cloudId == cloudId }
    }

    @discardableResult
    public mutating func record(_ entry: JournalEntry) -> JournalEntry {
        entries[entry.localId] = entry
        return entry
    }

    @discardableResult
    public mutating func record(
        local: LocalAsset, remoteId: String, md5: String, userId: String,
        origin: JournalEntry.Origin, nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> JournalEntry {
        record(
            JournalEntry(
                localId: local.localId,
                cloudId: remoteId,
                md5: md5,
                userId: userId,
                filename: local.filename,
                byteSize: local.byteSize,
                kind: local.kind,
                origin: origin,
                syncedAtMillis: nowMillis
            )
        )
    }

    public mutating func remove(localId: String) {
        entries[localId] = nil
    }

    /// 云端照片已不存在时，连同指向它的映射一起清掉。
    public mutating func remove(cloudId: String) {
        entries = entries.filter { $0.value.cloudId != cloudId }
    }

    /// 只保留仍然存在于两端的映射，返回被清理的条数。
    @discardableResult
    public mutating func retain(localIds: Set<String>, cloudIds: Set<String>) -> Int {
        let before = entries.count
        entries = entries.filter { localIds.contains($0.value.localId) && cloudIds.contains($0.value.cloudId) }
        return before - entries.count
    }

    /// 合并另一份映射（按 localId 覆盖），用于把服务端新返回的 id 落表。
    public mutating func merge(_ other: [JournalEntry]) {
        for entry in other {
            entries[entry.localId] = entry
        }
    }

    // ------------------------------------------------------------ 序列化

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// 读不到或版本不符时返回空表，宁可重新对一遍也不要崩。
    public static func decode(_ data: Data) -> SyncJournal {
        guard let journal = try? JSONDecoder().decode(SyncJournal.self, from: data),
              journal.version == currentVersion else {
            return SyncJournal()
        }
        return journal
    }
}
