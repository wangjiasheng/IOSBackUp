import Foundation
import CryptoKit

/// 流式算摘要：整文件读进内存的话 A13 上容易被系统回收，这里按 1 MB 分块喂给哈希器。
enum Hashing {
    static let blockBytes = 1024 * 1024

    /// 服务端用它做同一用户内的去重（32 位小写十六进制）
    static func md5Hex(of url: URL) throws -> String {
        var hasher = Insecure.MD5()
        try forEachChunk(of: url) { hasher.update(data: $0) }
        return hex(Data(hasher.finalize()))
    }

    /// 服务端照片 id 就是内容的 sha256
    static func sha256Hex(of url: URL) throws -> String {
        var hasher = SHA256()
        try forEachChunk(of: url) { hasher.update(data: $0) }
        return hex(Data(hasher.finalize()))
    }

    static func md5Hex(of data: Data) -> String {
        var hasher = Insecure.MD5()
        hasher.update(data: data)
        return hex(Data(hasher.finalize()))
    }

    /// 流式算文件 `[start, end)` 区间的 MD5：整体校验不一致时逐区间比对 / 二分定位用。
    static func md5Hex(of url: URL, start: Int64, end: Int64) throws -> String {
        var hasher = Insecure.MD5()
        guard end > start else { return hex(Data(hasher.finalize())) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            let want = Int(min(Int64(blockBytes), remaining))
            let chunk = try handle.read(upToCount: want) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            remaining -= Int64(chunk.count)
        }
        return hex(Data(hasher.finalize()))
    }

    private static func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func forEachChunk(of url: URL, _ body: (Data) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while true {
            let chunk = try handle.read(upToCount: blockBytes) ?? Data()
            if chunk.isEmpty { break }
            body(chunk)
        }
    }
}
