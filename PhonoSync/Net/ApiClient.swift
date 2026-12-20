import Foundation
import PhonoSyncCore

/// 接口层错误：把服务端的 `{"status":"error|deleted","message":"…"}` 原样带出来。
struct ApiFailure: LocalizedError {
    let statusCode: Int
    let status: String
    let message: String

    var errorDescription: String? {
        message.isEmpty ? "服务器返回错误（HTTP \(statusCode)）" : message
    }

    /// 409：该内容在云端已被删除，服务端禁止再次上传
    var isCloudDeleted: Bool { status == "deleted" || statusCode == 409 }
    /// 507：服务器磁盘不足
    var isOutOfStorage: Bool { statusCode == 507 }
}

enum ApiError: LocalizedError {
    case noServer
    case badResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noServer: return "还没有可用的服务器地址，请在设置里填写或点「发现服务器」"
        case .badResponse(let detail): return detail
        case .cancelled: return "已取消"
        }
    }
}

/// 极简 HTTP 层：只负责拼地址、带用户名、收发字节。
/// 用户名走 `X-User-Name` 请求头（服务端会做 URLDecoder 解码，所以这里要完整百分号编码）。
final class ApiClient {
    static let defaultTimeout: TimeInterval = 30

    private let session: URLSession
    private var base: URL?
    private var userName: String = ""

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = Self.defaultTimeout
            config.timeoutIntervalForResource = 3600
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    func configure(base: URL?, userName: String) {
        self.base = base
        self.userName = userName
    }

    var hasServer: Bool { base != nil && !userName.isEmpty }

    /// 服务端用 `java.net.URLDecoder.decode` 解析请求头，`+` 会被解成空格，因此除未保留字符外全部转义。
    static func encodeHeader(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    func url(_ path: String, query: [String: String] = [:]) -> URL? {
        guard let base else { return nil }
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            return nil
        }
        if !query.isEmpty {
            components.queryItems = query.keys.sorted().map {
                URLQueryItem(name: $0, value: query[$0])
            }
        }
        return components.url
    }

    private func makeRequest(
        method: String, url: URL, body: Data?, contentType: String?, timeout: TimeInterval?
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.encodeHeader(userName), forHTTPHeaderField: "X-User-Name")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        if let timeout {
            request.timeoutInterval = timeout
        }
        return request
    }

    @discardableResult
    func raw(
        method: String, path: String, query: [String: String] = [:], body: Data? = nil,
        contentType: String? = nil, timeout: TimeInterval? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard let target = url(path, query: query) else { throw ApiError.noServer }
        let request = makeRequest(method: method, url: target, body: body, contentType: contentType, timeout: timeout)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ApiError.badResponse("没有收到 HTTP 响应")
        }
        if !(200...299).contains(http.statusCode) {
            let reply = try? JSONDecoder().decode(ApiReply.self, from: data)
            throw ApiFailure(
                statusCode: http.statusCode,
                status: reply?.status ?? "",
                message: reply?.message ?? "HTTP \(http.statusCode)"
            )
        }
        return (data, http)
    }

    func get<T: Decodable>(_ type: T.Type, path: String, query: [String: String] = [:]) async throws -> T {
        let (data, _) = try await raw(method: "GET", path: path, query: query)
        return try decode(type, data)
    }

    /// POST 表单参数（服务端全部用 `req.getParameter` 读取，普通表单编码即可，multipart 除外）
    func post<T: Decodable>(
        _ type: T.Type, path: String, form: [String: String] = [:], timeout: TimeInterval? = nil
    ) async throws -> T {
        let (data, _) = try await postRaw(path: path, form: form, timeout: timeout)
        return try decode(type, data)
    }

    func postRaw(path: String, form: [String: String], timeout: TimeInterval? = nil) async throws -> (Data, HTTPURLResponse) {
        let body = Self.formEncoded(form).data(using: .utf8) ?? Data()
        return try await raw(
            method: "POST", path: path, body: body,
            contentType: "application/x-www-form-urlencoded;charset=UTF-8", timeout: timeout
        )
    }

    /// 发送原始字节（分片上传的一个分片）
    func postBytes(path: String, query: [String: String], bytes: Data, timeout: TimeInterval?) async throws -> (Data, HTTPURLResponse) {
        try await raw(method: "POST", path: path, query: query, body: bytes, contentType: "application/octet-stream", timeout: timeout)
    }

    func deleteVoid(path: String, query: [String: String] = [:]) async throws {
        _ = try await raw(method: "DELETE", path: path, query: query)
    }

    /// 下载到临时文件（原图/视频）
    func download(to destination: URL, path: String, query: [String: String] = [:]) async throws -> URL {
        guard let target = url(path, query: query) else { throw ApiError.noServer }
        var request = URLRequest(url: target)
        request.setValue(Self.encodeHeader(userName), forHTTPHeaderField: "X-User-Name")
        request.timeoutInterval = Self.defaultTimeout
        let (tmpURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ApiError.badResponse("下载失败：HTTP \(code)")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmpURL, to: destination)
        return destination
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let text = String(data: data.prefix(400), encoding: .utf8) ?? "<二进制>"
            throw ApiError.badResponse("无法解析服务器响应（\(String(describing: type))）：\(text)")
        }
    }

    static func formEncoded(_ params: [String: String]) -> String {
        params.keys.sorted().compactMap { key in
            guard let value = params[key] else { return nil }
            return "\(Self.encodeHeader(key))=\(Self.encodeHeader(value))"
        }.joined(separator: "&")
    }
}
