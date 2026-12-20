import XCTest
@testable import PhonoSyncCore

final class SyncJournalTests: XCTestCase {

    private func entry(_ localId: String, _ cloudId: String, size: Int64 = 100) -> JournalEntry {
        JournalEntry(
            localId: localId, cloudId: cloudId, md5: "md5-\(cloudId)", userId: "u1",
            filename: "\(localId).HEIC", byteSize: size, kind: .photo, origin: .uploaded,
            syncedAtMillis: 1766000000000
        )
    }

    func test_序列化往返() throws {
        var journal = SyncJournal()
        journal.record(entry("A", "c1"))
        journal.record(entry("B", "c2", size: 4096))

        let data = try journal.encoded()
        let restored = SyncJournal.decode(data)
        XCTAssertEqual(restored, journal)
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored.mappedBytes, 4196)
    }

    func test_坏数据回退为空表() {
        XCTAssertEqual(SyncJournal.decode("not json".data(using: .utf8)!).count, 0)
        let wrongVersion = #"{"version":99,"entries":{}}"#.data(using: .utf8)!
        XCTAssertEqual(SyncJournal.decode(wrongVersion).version, SyncJournal.currentVersion)
    }

    func test_按云端ID删除映射() {
        var journal = SyncJournal()
        // 同一云端内容对应两条本机记录
        journal.record(entry("A", "c1"))
        journal.record(entry("B", "c1"))
        journal.record(entry("C", "c2"))
        XCTAssertEqual(journal.entries(cloudId: "c1").count, 2)
        journal.remove(cloudId: "c1")
        XCTAssertEqual(journal.localIds, ["C"])
        journal.remove(localId: "C")
        XCTAssertEqual(journal.count, 0)
    }

    func test_只保留两端都还在的映射() {
        var journal = SyncJournal()
        journal.record(entry("A", "c1"))
        journal.record(entry("B", "c2"))
        journal.record(entry("C", "c3"))
        let pruned = journal.retain(localIds: ["A", "B"], cloudIds: ["c1", "c9"])
        XCTAssertEqual(pruned, 2)
        XCTAssertEqual(journal.localIds, ["A"])
    }

    func test_键名与服务端字段对齐() throws {
        // 映射表 JSON 里出现的是自己的字段名，不受服务端命名影响
        let data = try SyncJournal(entries: ["A": entry("A", "c1")]).encoded()
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual((object?["version"] as? Int), SyncJournal.currentVersion)
        let entries = object?["entries"] as? [String: [String: Any]]
        XCTAssertEqual(entries?["A"]?["cloudId"] as? String, "c1")
        XCTAssertEqual(entries?["A"]?["origin"] as? String, "uploaded")
    }
}
