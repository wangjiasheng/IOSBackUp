import XCTest
@testable import PhonoSyncCore

final class ChunkPlannerTests: XCTestCase {
    /// 服务端允许的最小分片（256 KB）。比它小的值会被 CLI 钳制掉，所以用例也用这个粒度。
    private let unit: Int64 = ChunkPlanner.minChunkSize

    func test_空会话_切出全部分片() {
        let chunks = ChunkPlanner.pendingChunks(total: 10 * unit, done: [], chunkSize: 4 * unit)
        XCTAssertEqual(chunks, [
            ByteRange(start: 0, end: 4 * unit),
            ByteRange(start: 4 * unit, end: 8 * unit),
            ByteRange(start: 8 * unit, end: 10 * unit),
        ])
    }

    func test_已传一半_只补剩下的() {
        let chunks = ChunkPlanner.pendingChunks(total: 10 * unit, done: [[0, 6 * unit]], chunkSize: 4 * unit)
        XCTAssertEqual(chunks, [ByteRange(start: 6 * unit, end: 10 * unit)])
    }

    func test_中间有空洞_按空洞切片() {
        // 已收到 [0,2u) 和 [5u,10u)，缺 [2u,5u)
        let chunks = ChunkPlanner.pendingChunks(
            total: 10 * unit, done: [[5 * unit, 10 * unit], [0, 2 * unit]], chunkSize: 2 * unit
        )
        XCTAssertEqual(chunks, [
            ByteRange(start: 2 * unit, end: 4 * unit),
            ByteRange(start: 4 * unit, end: 5 * unit),
        ])
    }

    func test_合并相邻与重叠区间() {
        let merged = ChunkPlanner.normalize(
            [ByteRange(start: 4, end: 8), ByteRange(start: 0, end: 5), ByteRange(start: 8, end: 10)],
            total: 10
        )
        XCTAssertEqual(merged, [ByteRange(start: 0, end: 10)])
        XCTAssertTrue(ChunkPlanner.isComplete(total: 10, done: [[0, 5], [5, 10]]))
        XCTAssertFalse(ChunkPlanner.isComplete(total: 10, done: [[0, 5], [6, 10]]))
    }

    func test_越界区间被裁剪_负长度忽略() {
        XCTAssertEqual(ChunkPlanner.normalize([[0, 99]], total: 10), [ByteRange(start: 0, end: 10)])
        XCTAssertEqual(ChunkPlanner.doneBytes([[3, 1], [5, 7]], total: 10), 2)
        XCTAssertEqual(ChunkPlanner.normalize([[5, 5]], total: 10), [])
    }

    func test_分片大小钳制在服务端允许范围() {
        XCTAssertEqual(ChunkPlanner.clamp(chunkSize: 0), ChunkPlanner.serverDefaultChunkSize)
        XCTAssertEqual(ChunkPlanner.clamp(chunkSize: 1024), ChunkPlanner.minChunkSize)
        XCTAssertEqual(ChunkPlanner.clamp(chunkSize: 1 << 30), ChunkPlanner.maxChunkSize)
        XCTAssertEqual(ChunkPlanner.clamp(chunkSize: 8 * 1024 * 1024), 8 * 1024 * 1024)
    }

    func test_零字节文件不产生分片() {
        XCTAssertTrue(ChunkPlanner.pendingChunks(total: 0, done: [], chunkSize: 4 * unit).isEmpty)
    }
}
