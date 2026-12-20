import XCTest
@testable import PhonoSyncCore

final class SyncPlannerTests: XCTestCase {

    private func asset(_ id: String, name: String, size: Int64, taken: Int64 = 1000, kind: MediaKind = .photo) -> LocalAsset {
        LocalAsset(localId: id, kind: kind, filename: name, byteSize: size, takenAtMillis: taken)
    }

    private func photo(_ id: String, name: String, size: Int64, taken: Int64 = 1000, deleted: Bool = false) -> RemotePhoto {
        RemotePhoto(id: id, md5: "md5-\(id)", name: name, size: size, takenAt: taken, deleted: deleted)
    }

    private func map(_ localId: String, cloudId: String, name: String, size: Int64, userId: String = "u1") -> JournalEntry {
        JournalEntry(
            localId: localId, cloudId: cloudId, md5: "md5-\(cloudId)", userId: userId,
            filename: name, byteSize: size, kind: .photo, origin: .uploaded, syncedAtMillis: 0
        )
    }

    func test_首次同步_全部上传() {
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100), asset("B", name: "IMG_2.HEIC", size: 200)],
            remote: [],
            journal: [:]
        )
        XCTAssertEqual(plan.uploads.map { $0.localId }, ["A", "B"])
        XCTAssertTrue(plan.downloads.isEmpty)
        XCTAssertTrue(plan.remoteDeletes.isEmpty)
    }

    func test_两端都在且已映射_无事可做() {
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100)],
            remote: [photo("c1", name: "IMG_1.HEIC", size: 100)],
            journal: ["A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100)]
        )
        XCTAssertEqual(plan.matchedCount, 1)
        XCTAssertTrue(plan.isEmpty)
    }

    func test_本机删除_同步删除云端() {
        let plan = SyncPlanner.plan(
            local: [],
            remote: [photo("c1", name: "IMG_1.HEIC", size: 100)],
            journal: ["A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100, userId: "u9")]
        )
        XCTAssertEqual(plan.remoteDeletes, [PendingRemoteDelete(cloudId: "c1", userId: "u9")])
        XCTAssertEqual(plan.remoteDeletes.first?.batchItem, "u9:c1")
        XCTAssertTrue(plan.localDeleteIds.isEmpty)
    }

    func test_云端删除_同步删除本机并清理墓碑() {
        // 云端列表里带 deleted=true 的墓碑（state=deleted 查询得到）
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100)],
            remote: [photo("c1", name: "IMG_1.HEIC", size: 100, deleted: true)],
            journal: ["A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100)]
        )
        XCTAssertEqual(plan.localDeleteIds, ["A"])
        XCTAssertEqual(plan.purges, ["c1"])
        XCTAssertTrue(plan.downloads.isEmpty)
    }

    func test_云端记录被彻底清掉_仍然删除本机() {
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100)],
            remote: [],
            journal: ["A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100)]
        )
        XCTAssertEqual(plan.localDeleteIds, ["A"])
        // 没有墓碑可清
        XCTAssertTrue(plan.purges.isEmpty)
    }

    func test_重装App后按文件名和大小认领_不重复上传() {
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100)],
            remote: [photo("c1", name: "IMG_1.HEIC", size: 100)],
            journal: [:]
        )
        XCTAssertTrue(plan.uploads.isEmpty)
        XCTAssertEqual(plan.adoptions.count, 1)
        XCTAssertEqual(plan.adoptions.first?.remote.id, "c1")
    }

    func test_云端独有_下载() {
        let plan = SyncPlanner.plan(
            local: [],
            remote: [photo("c1", name: "IMG_9.HEIC", size: 900)],
            journal: [:]
        )
        XCTAssertEqual(plan.downloads.map { $0.id }, ["c1"])

        let off = SyncPlanner.plan(
            local: [],
            remote: [photo("c1", name: "IMG_9.HEIC", size: 900)],
            journal: [:],
            options: SyncPlanner.Options(downloadFromCloud: false)
        )
        XCTAssertTrue(off.downloads.isEmpty)
    }

    func test_相同内容两份本机副本_删掉一份不动云端() {
        // 服务端按内容去重，A、B 都映射到同一个 c1
        let plan = SyncPlanner.plan(
            local: [asset("B", name: "IMG_1.HEIC", size: 100)],
            remote: [photo("c1", name: "IMG_1.HEIC", size: 100)],
            journal: [
                "A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100),
                "B": map("B", cloudId: "c1", name: "IMG_1.HEIC", size: 100),
            ]
        )
        XCTAssertTrue(plan.remoteDeletes.isEmpty)
        XCTAssertTrue(plan.localDeleteIds.isEmpty)
        XCTAssertEqual(plan.matchedCount, 1)
    }

    func test_上传顺序按拍摄时间稳定() {
        let plan = SyncPlanner.plan(
            local: [
                asset("late", name: "B.JPG", size: 1, taken: 5000),
                asset("early", name: "A.JPG", size: 1, taken: 1000),
            ],
            remote: [],
            journal: [:]
        )
        XCTAssertEqual(plan.uploads.map { $0.localId }, ["early", "late"])
    }

    func test_关闭双向删除开关() {
        let options = SyncPlanner.Options(deleteLocalWhenCloudGone: false, deleteCloudWhenLocalGone: false)
        let plan = SyncPlanner.plan(
            local: [asset("A", name: "IMG_1.HEIC", size: 100)],
            remote: [],
            journal: ["A": map("A", cloudId: "c1", name: "IMG_1.HEIC", size: 100)],
            options: options
        )
        XCTAssertTrue(plan.localDeleteIds.isEmpty)
    }
}
