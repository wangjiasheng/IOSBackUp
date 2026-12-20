import Foundation
import Darwin
import PhonoSyncCore

/// 服务器地址发现：先用 UDP 广播问 `/discovery`，不通再按用户填的地址直接探 HTTP。
///
/// 报文与 Android 客户端一致：
/// 发送 `{"type":"discover","client":"…","udpPort":8098}`，
/// 收到 `ServerInfo` JSON（含 services 清单）。
final class DiscoveryClient {
    static let defaultPort = 8098
    private static let bufferSize = 4096

    private let client: String

    init(client: String = "ios") {
        self.client = client
    }

    /// 阻塞式广播收集，调用方放到后台队列执行。
    func discover(port: Int = DiscoveryClient.defaultPort, timeout: TimeInterval = 2.0) -> [ServerInfo] {
        var found: [ServerInfo] = []
        var seen = Set<String>()
        guard let fd = openSocket() else { return [] }
        defer { close(fd) }

        let request = "{\"type\":\"discover\",\"client\":\"\(client)\",\"udpPort\":\(port)}"
        send(request: request, fd: fd, port: port)

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: Self.bufferSize)
        let capacity = buffer.count
        while Date() < deadline {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = buffer.withUnsafeMutableBytes { raw -> Int in
                withUnsafeMutablePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        Darwin.recvfrom(fd, raw.baseAddress, capacity, 0, address, &fromLength)
                    }
                }
            }
            if received <= 0 {
                // SO_RCVTIMEO 到点：没有更多应答
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                break
            }
            guard let payload = String(bytes: buffer[0..<received], encoding: .utf8),
                  let data = payload.data(using: .utf8),
                  let info = try? JSONDecoder().decode(ServerInfo.self, from: data) else {
                continue
            }
            guard !info.ip.isEmpty else { continue }
            if seen.insert(info.addressLabel).inserted {
                found.append(info)
            }
        }
        return found
    }

    /// 直接访问 `http://host:port/discovery/api/info`，用于手工填写地址时的校验。
    func probe(address: String) async throws -> ServerInfo {
        guard let manual = BackupEndpoints.manual(address) else {
            throw ApiError.badResponse("地址格式不正确")
        }
        let root = manual.baseUrl
        guard let target = URL(string: root + "/discovery/api/info") else {
            throw ApiError.badResponse("地址格式不正确")
        }
        var request = URLRequest(url: target)
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ApiError.badResponse("服务器无响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ApiFailure(statusCode: http.statusCode, status: "", message: "发现接口不可用：HTTP \(http.statusCode)")
        }
        guard let info = try? JSONDecoder().decode(ServerInfo.self, from: data) else {
            throw ApiError.badResponse("返回的不是服务器信息报文")
        }
        return info
    }

    // ------------------------------------------------------------ 底层 socket

    private func openSocket() -> Int32? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        if fd < 0 { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        // 单次 receive 最多等 1 秒，醒来后由外层循环判断总超时
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    private func send(request: String, fd: Int32, port: Int) {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0xFFFFFFFF).bigEndian)   // 255.255.255.255
        guard let data = request.data(using: .utf8) else { return }
        withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                data.withUnsafeBytes { bytes in
                    _ = Darwin.sendto(
                        fd, bytes.baseAddress, data.count, 0, sockaddrPointer,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
    }
}
