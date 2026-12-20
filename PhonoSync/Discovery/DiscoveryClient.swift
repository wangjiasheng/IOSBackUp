import Foundation
import Darwin
import PhonoSyncCore

/// 服务器地址发现：先在各 Wi-Fi/以太网接口上发 UDP 广播问 `/discovery`，
/// 广播被系统/路由器拦截时退回扫描本机所在 /24 网段的 `http://<ip>:8080/discovery/api/info`。
///
/// UDP 报文与 Android 客户端一致：
/// 发送 `{"type":"discover","client":"…","udpPort":8098}`，
/// 收到 `ServerInfo` JSON（含 services 清单）。
final class DiscoveryClient {
    static let defaultPort = 8098
    static let defaultHttpPort = 8080
    private static let bufferSize = 4096

    private let client: String

    init(client: String = "ios") {
        self.client = client
    }

    private struct InterfaceTarget {
        let name: String
        let index: UInt32
        let broadcast: in_addr
        let address: in_addr
    }

    /// 枚举当前启用的 Wi-Fi / 以太网 IPv4 接口（en*），用地址与掩码算出子网广播地址。
    private func activeInterfaces() -> [InterfaceTarget] {
        var result: [InterfaceTarget] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            // 只选 Wi-Fi / 以太网接口，跳过蜂窝(pdp_ip*)、AWDL、utun 等
            guard name.hasPrefix("en") else { continue }
            guard let addrPtr = ptr.pointee.ifa_addr, addrPtr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard let maskPtr = ptr.pointee.ifa_netmask, maskPtr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let mask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let broadcast = in_addr(s_addr: ip.s_addr | ~mask.s_addr)
            guard ip.s_addr != 0, broadcast.s_addr != 0 else { continue }
            let index = if_nametoindex(name)
            guard index != 0 else { continue }
            result.append(InterfaceTarget(name: name, index: index, broadcast: broadcast, address: ip))
        }
        return result
    }

    /// 阻塞式广播收集，调用方放到后台队列执行。
    func discover(port: Int = DiscoveryClient.defaultPort, timeout: TimeInterval = 2.0) -> [ServerInfo] {
        var found: [ServerInfo] = []
        var seen = Set<String>()
        let targets = activeInterfaces()
        guard !targets.isEmpty else { return [] }

        let request = "{\"type\":\"discover\",\"client\":\"\(client)\",\"udpPort\":\(port)}"
        guard let payload = request.data(using: .utf8) else { return [] }

        var sockets: [Int32] = []
        for target in targets {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            if fd < 0 { continue }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            // iOS 广播必须绑定到具体网卡并绑定本地地址，否则可能 sendto 报 No route to host 或选错接口
            var ifIndex = target.index
            setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
            var local = sockaddr_in()
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = 0
            local.sin_addr = in_addr(s_addr: INADDR_ANY)
            withUnsafePointer(to: &local) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    _ = Darwin.bind(fd, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            // 先发子网定向广播（192.168.x.255），再补一条受限广播（255.255.255.255）
            let destinations = [target.broadcast, in_addr(s_addr: UInt32(0xFFFFFFFF).bigEndian)]
            for destination in destinations {
                var remote = sockaddr_in()
                remote.sin_family = sa_family_t(AF_INET)
                remote.sin_port = in_port_t(port).bigEndian
                remote.sin_addr = destination
                withUnsafePointer(to: &remote) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        payload.withUnsafeBytes { bytes in
                            _ = Darwin.sendto(fd, bytes.baseAddress, payload.count, 0, address,
                                              socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
            sockets.append(fd)
        }
        if sockets.isEmpty { return [] }
        defer { for fd in sockets { close(fd) } }

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: Self.bufferSize)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            var pollFds = sockets.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let waitMs = Int32(max(1, min(200, Int(remaining * 1000))))
            let ready = poll(&pollFds, nfds_t(pollFds.count), waitMs)
            if ready <= 0 { continue }
            for (index, descriptor) in pollFds.enumerated() where (descriptor.revents & Int16(POLLIN)) != 0 {
                var from = sockaddr_in()
                var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                let received = buffer.withUnsafeMutableBytes { raw -> Int in
                    withUnsafeMutablePointer(to: &from) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                            Darwin.recvfrom(sockets[index], raw.baseAddress, Self.bufferSize, 0, address, &fromLength)
                        }
                    }
                }
                if received <= 0 { continue }
                guard let payloadText = String(bytes: buffer[0..<received], encoding: .utf8),
                      let data = payloadText.data(using: .utf8),
                      let info = try? JSONDecoder().decode(ServerInfo.self, from: data) else {
                    continue
                }
                guard !info.ip.isEmpty else { continue }
                if seen.insert(info.addressLabel).inserted {
                    found.append(info)
                }
            }
        }
        return found
    }

    /// 兜底：UDP 广播被拦截时，扫描本机所在 /24 网段的发现接口（http://<ip>:8080/discovery/api/info）。
    func probeSubnet(httpPort: Int = DiscoveryClient.defaultHttpPort) async -> [ServerInfo] {
        var hosts: [String] = []
        var seenHosts = Set<String>()
        for target in activeInterfaces() {
            let hostOrder = UInt32(bigEndian: target.address.s_addr)
            let network = hostOrder & 0xFFFFFF00
            for offset in 1...254 {
                let value = network | UInt32(offset)
                if value == hostOrder { continue }
                let host = "\(value >> 24).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
                if seenHosts.insert(host).inserted {
                    hosts.append(host)
                }
            }
        }
        if hosts.isEmpty { return [] }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.8
        config.timeoutIntervalForResource = 1.2
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var results: [ServerInfo] = []
        var seen = Set<String>()
        let batchSize = 64
        for start in stride(from: 0, to: hosts.count, by: batchSize) {
            let batch = Array(hosts[start..<min(start + batchSize, hosts.count)])
            let infos = await withTaskGroup(of: ServerInfo?.self) { group -> [ServerInfo] in
                for host in batch {
                    group.addTask { await self.probeHost(host, port: httpPort, session: session) }
                }
                var batchResults: [ServerInfo] = []
                for await info in group {
                    if let info { batchResults.append(info) }
                }
                return batchResults
            }
            for info in infos where !info.ip.isEmpty {
                if seen.insert(info.addressLabel).inserted {
                    results.append(info)
                }
            }
            if !results.isEmpty { break }
        }
        return results
    }

    private func probeHost(_ host: String, port: Int, session: URLSession) async -> ServerInfo? {
        guard let url = URL(string: "http://\(host):\(port)/discovery/api/info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.8
        request.httpMethod = "GET"
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            return try? JSONDecoder().decode(ServerInfo.self, from: data)
        } catch {
            return nil
        }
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
}
