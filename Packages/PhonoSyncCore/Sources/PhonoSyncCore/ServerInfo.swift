import Foundation

/// 局域网发现服务（`/discovery`）返回的服务器报文。
///
/// 字段与 discovery 服务端 `ServerInfoProvider.toJson` 保持一致：
/// `{"type":"server","version":1,"name":…,"ip":…,"port":8080,"scheme":"http",
///   "baseUrl":"http://ip:port","udpPort":8098,"services":[{"id","context","api","url"}],"timestamp":…}`
public struct ServerInfo: Codable, Equatable, Sendable {
    public let name: String
    public let ip: String
    public let port: Int
    public let scheme: String
    /// 服务器自报的基础地址；缺省时由 `scheme://ip:port` 组装。
    public let baseUrl: String
    public let udpPort: Int
    /// 该服务器上已登记的服务清单（可能为空，例如手工填写地址时）。
    public let services: [ServiceEndpoint]

    public init(
        name: String,
        ip: String,
        port: Int,
        scheme: String = "http",
        baseUrl: String? = nil,
        udpPort: Int = 8098,
        services: [ServiceEndpoint] = []
    ) {
        self.name = name
        self.ip = ip
        self.port = port
        self.scheme = scheme.isEmpty ? "http" : scheme
        self.baseUrl = (baseUrl?.isEmpty == false) ? baseUrl! : "\(scheme.isEmpty ? "http" : scheme)://\(ip):\(port)"
        self.udpPort = udpPort
        self.services = services
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let ip = try c.decodeIfPresent(String.self, forKey: .ip) ?? ""
        let port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 8080
        let scheme = try c.decodeIfPresent(String.self, forKey: .scheme) ?? "http"
        let reported = try c.decodeIfPresent(String.self, forKey: .baseUrl) ?? ""
        let udpPort = try c.decodeIfPresent(Int.self, forKey: .udpPort) ?? 8098
        let services = try c.decodeIfPresent([ServiceEndpoint].self, forKey: .services) ?? []
        self.init(
            name: name,
            ip: ip,
            port: port,
            scheme: scheme,
            baseUrl: reported,
            udpPort: udpPort,
            services: services
        )
    }

    /// 服务地址标签，用于列表展示（例如 `192.168.0.116:8080`）。
    public var addressLabel: String { "\(ip):\(port)" }

    private enum CodingKeys: String, CodingKey {
        case name, ip, port, scheme, baseUrl, udpPort, services
    }

    public func endpoint(id: String) -> ServiceEndpoint? {
        services.first { $0.id == id }
    }
}

/// 服务清单里的一项：只描述“服务在哪个上下文路径、API 前缀是什么”。
public struct ServiceEndpoint: Codable, Equatable, Sendable {
    public let id: String
    public let context: String
    public let api: String
    /// 服务器直接给出的完整地址（可能缺省）。
    public let url: String
}

/// 相册备份接口（photobackup）的地址推导。
///
/// 与 Android 客户端 `PhotoApi` 的行为一致：优先用服务清单里 `photobackup` 的 url，
/// 清单缺失（手动填写/缓存地址）时退化为 `baseUrl + /photobackup/api`。
public enum BackupEndpoints {
    public static let serviceId = "photobackup"
    public static let fallbackContext = "/photobackup"
    public static let fallbackApi = "/api"

    /// 返回以 `/api` 结尾的基础 URL，之后直接拼 `photos`、`upload` 等相对路径。
    public static func base(from server: ServerInfo) -> URL? {
        if let endpoint = server.endpoint(id: serviceId), !endpoint.url.isEmpty,
           let url = URL(string: endpoint.url), url.scheme != nil {
            return ensuringTrailingSlash(url)
        }
        let root = server.baseUrl.hasSuffix("/") ? String(server.baseUrl.dropLast()) : server.baseUrl
        return URL(string: root + fallbackContext + fallbackApi + "/")
    }

    /// 手工填写地址（`192.168.0.116:8080` / `http://192.168.0.116:8080/photobackup/api`）转成 ServerInfo。
    public static func manual(_ raw: String) -> ServerInfo? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard var components = URLComponents(string: withScheme), components.host != nil else { return nil }
        let host = components.host ?? ""
        guard !host.isEmpty else { return nil }
        let port = components.port ?? 8080
        components.scheme = (components.scheme ?? "http").lowercased()
        components.query = nil
        components.fragment = nil
        let path = components.path
        var services: [ServiceEndpoint] = []
        // 用户直接把 /photobackup/api 贴过来时，登记成服务项，后续 base(from:) 直接命中
        if path.hasPrefix(fallbackContext) {
            let apiPath = path.hasSuffix("/") ? String(path.dropLast()) : path
            components.path = apiPath
            if let url = components.url {
                services.append(ServiceEndpoint(id: serviceId, context: fallbackContext, api: fallbackApi, url: url.absoluteString))
            }
        }
        components.path = ""
        guard let root = components.url else { return nil }
        return ServerInfo(
            name: host,
            ip: host,
            port: port,
            scheme: components.scheme ?? "http",
            baseUrl: root.absoluteString.hasSuffix("/") ? String(root.absoluteString.dropLast()) : root.absoluteString,
            services: services
        )
    }

    private static func ensuringTrailingSlash(_ url: URL) -> URL {
        url.absoluteString.hasSuffix("/") ? url : URL(string: url.absoluteString + "/")!
    }
}
