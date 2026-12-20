import Foundation

/// 左闭右开的字节区间 `[start, end)`，与服务端 `upload/status` 返回的 `ranges` 同口径。
public struct ByteRange: Codable, Equatable, Sendable {
    public let start: Int64
    public let end: Int64

    public init(start: Int64, end: Int64) {
        self.start = start
        self.end = end
    }

    public var length: Int64 { max(0, end - start) }
}

/// 断点续传的区间计算：把服务端已收到的区间合并、裁剪，再切成本次要发的分片。
public enum ChunkPlanner {
    /// 服务端默认分片大小（`ChunkedUploads.DEFAULT_CHUNK_SIZE`）
    public static let serverDefaultChunkSize: Int64 = 4 * 1024 * 1024
    public static let minChunkSize: Int64 = 256 * 1024
    public static let maxChunkSize: Int64 = 32 * 1024 * 1024

    public static func clamp(chunkSize: Int64) -> Int64 {
        if chunkSize <= 0 { return serverDefaultChunkSize }
        return min(max(chunkSize, minChunkSize), maxChunkSize)
    }

    /// 合并重叠/相邻区间，并按 `[0, total)` 裁剪，结果有序且互不相邻。
    public static func normalize(_ ranges: [ByteRange], total: Int64) -> [ByteRange] {
        let clipped = ranges
            .map { ByteRange(start: max(0, min($0.start, total)), end: max(0, min($0.end, total))) }
            .filter { $0.length > 0 }
            .sorted { $0.start < $1.start }
        var merged: [ByteRange] = []
        for range in clipped {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1] = ByteRange(start: last.start, end: max(last.end, range.end))
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    public static func normalize(_ raw: [[Int64]], total: Int64) -> [ByteRange] {
        normalize(raw.compactMap { $0.count >= 2 ? ByteRange(start: $0[0], end: $0[1]) : nil }, total: total)
    }

    public static func doneBytes(_ raw: [[Int64]], total: Int64) -> Int64 {
        normalize(raw, total: total).reduce(Int64(0)) { $0 + $1.length }
    }

    public static func isComplete(total: Int64, done raw: [[Int64]]) -> Bool {
        guard total > 0 else { return false }
        let merged = normalize(raw, total: total)
        return merged.count == 1 && merged[0].start == 0 && merged[0].end == total
    }

    /// 还缺哪些字节：`total` 减去服务端已完成区间，再按 `chunkSize` 切片。
    public static func pendingChunks(total: Int64, done raw: [[Int64]], chunkSize: Int64) -> [ByteRange] {
        guard total > 0 else { return [] }
        let size = clamp(chunkSize: chunkSize)
        let covered = normalize(raw, total: total)
        var gaps: [ByteRange] = []
        var cursor: Int64 = 0
        for range in covered {
            if range.start > cursor {
                gaps.append(ByteRange(start: cursor, end: range.start))
            }
            cursor = max(cursor, range.end)
        }
        if cursor < total {
            gaps.append(ByteRange(start: cursor, end: total))
        }
        return gaps.flatMap { split($0, chunkSize: size) }
    }

    public static func split(_ range: ByteRange, chunkSize: Int64) -> [ByteRange] {
        guard range.length > 0 else { return [] }
        let size = clamp(chunkSize: chunkSize)
        var result: [ByteRange] = []
        var start = range.start
        while start < range.end {
            let end = min(start + size, range.end)
            result.append(ByteRange(start: start, end: end))
            start = end
        }
        return result
    }
}
