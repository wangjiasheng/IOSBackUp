import Foundation

/// 依据「本机资源快照 + 云端照片列表 + 本地映射表」推导同步计划。
///
/// 语义是内容级双向同步（服务端本身按内容去重：照片 id 就是 sha256，`upload/init`
/// 还会按「文件名 + 大小」直接判重）：
/// - 本机有、映射表没有、云端也没有 → 上传
/// - 云端有、映射表没有、本机也没有 → 下载（可关闭）
/// - 本机有、云端已被删除 → 删除本机，并清理云端墓碑记录（purge-deleted）
/// - 本机已删除、云端还在 → 删除云端（同一内容还有别的本机副本时不动云端）
/// - 两端都在、映射表缺失（例如重装 App）→ 按「文件名 + 大小」认领，只补映射
public enum SyncPlanner {

    public struct Options: Sendable {
        /// 是否把云端独有照片下载到本机
        public var downloadFromCloud: Bool
        /// 云端删除后是否同步删除本机
        public var deleteLocalWhenCloudGone: Bool
        /// 本机删除后是否同步删除云端
        public var deleteCloudWhenLocalGone: Bool

        public init(
            downloadFromCloud: Bool = true,
            deleteLocalWhenCloudGone: Bool = true,
            deleteCloudWhenLocalGone: Bool = true
        ) {
            self.downloadFromCloud = downloadFromCloud
            self.deleteLocalWhenCloudGone = deleteLocalWhenCloudGone
            self.deleteCloudWhenLocalGone = deleteCloudWhenLocalGone
        }
    }

    public static func plan(
        local: [LocalAsset],
        remote: [RemotePhoto],
        journal: [String: JournalEntry],
        options: Options = Options()
    ) -> SyncPlan {
        var plan = SyncPlan()

        let localById = Dictionary(uniqueKeysWithValues: local.map { ($0.localId, $0) })
        let remoteById = Dictionary(uniqueKeysWithValues: remote.filter { !$0.deleted }.map { ($0.id, $0) })
        let remoteTombstones = Set(remote.filter { $0.deleted }.map { $0.id })

        // 一个云端 id 可能对应多条本机记录（内容相同的两张照片被服务端去重成一份）
        var grouped: [String: [JournalEntry]] = [:]
        for entry in journal.values {
            grouped[entry.cloudId, default: []].append(entry)
        }

        var coveredLocal = Set<String>()

        for (cloudId, entries) in grouped.sorted(by: { $0.key < $1.key }) {
            let inCloud = remoteById[cloudId] != nil
            let inTombstone = remoteTombstones.contains(cloudId)
            let alive = entries.filter { localById[$0.localId] != nil }
            let gone = entries.filter { localById[$0.localId] == nil }

            alive.forEach { coveredLocal.insert($0.localId) }

            if inCloud {
                plan.matchedCount += alive.count
                plan.prunedMappings += gone.count
                // 本机全删了、云端还在 → 删云端（内容级：确认没有别的本机副本）
                if options.deleteCloudWhenLocalGone && alive.isEmpty && !gone.isEmpty {
                    let userId = (gone.first?.userId ?? "").isEmpty
                        ? (remoteById[cloudId]?.userId ?? "")
                        : (gone.first?.userId ?? "")
                    plan.remoteDeletes.append(PendingRemoteDelete(cloudId: cloudId, userId: userId))
                }
                continue
            }

            // 云端已无该照片：要么被删除（墓碑），要么被彻底清理过
            plan.prunedMappings += gone.count
            if options.deleteLocalWhenCloudGone && !alive.isEmpty {
                plan.localDeleteIds.append(contentsOf: alive.map { $0.localId }.sorted())
                // 确认本机也删掉了，墓碑记录留着没用
                if inTombstone {
                    plan.purges.append(cloudId)
                }
            }
        }

        // 未被映射覆盖的本机资源
        let nameSizeIndex = indexRemoteByNameSize(remote.filter { !$0.deleted })
        let mappedCloudIds = journalCloudIds(journal)
        var adoptedRemote = Set<String>()

        for asset in local.sorted(by: compareByTime) where !coveredLocal.contains(asset.localId) {
            // 大小未知（尚未向系统查询过）时不做认领，避免同名不同内容被误判
            if asset.byteSize > 0,
               let match = nameSizeIndex[asset.nameSizeKey]?.first(where: {
                   $0.size > 0 && !mappedCloudIds.contains($0.id) && !adoptedRemote.contains($0.id)
               }) {
                adoptedRemote.insert(match.id)
                plan.adoptions.append(MediaAdoption(local: asset, remote: match))
            } else {
                plan.uploads.append(asset)
            }
        }

        // 未被映射、也未被认领的云端照片 → 下载
        if options.downloadFromCloud {
            let remoteCovered = mappedCloudIds.union(adoptedRemote)
            for photo in remote where !photo.deleted && !remoteCovered.contains(photo.id) {
                plan.downloads.append(photo)
            }
        }

        plan.downloads.sort { byTime($0.takenAt, $0.id, $1.takenAt, $1.id) }
        return plan
    }

    private static func compareByTime(_ lhs: LocalAsset, _ rhs: LocalAsset) -> Bool {
        byTime(lhs.takenAtMillis, lhs.localId, rhs.takenAtMillis, rhs.localId)
    }

    private static func byTime(_ leftTime: Int64, _ leftKey: String, _ rightTime: Int64, _ rightKey: String) -> Bool {
        if leftTime != rightTime { return leftTime < rightTime }
        return leftKey < rightKey
    }

    private static func indexRemoteByNameSize(_ photos: [RemotePhoto]) -> [String: [RemotePhoto]] {
        var index: [String: [RemotePhoto]] = [:]
        for photo in photos {
            index["\(photo.name)|\(photo.size)", default: []].append(photo)
        }
        return index
    }

    private static func journalCloudIds(_ journal: [String: JournalEntry]) -> Set<String> {
        Set(journal.values.map { $0.cloudId })
    }
}
