import Foundation
import UIKit

struct MCPExtractedImage: Equatable, Sendable {
    let mimeType: String
    let base64Data: String
}

struct MCPToolCallOutput: Equatable, Sendable {
    let text: String
    let images: [MCPExtractedImage]
}

struct MCPDownloadResult: Sendable {
    let data: Data
    let contentType: String
    let mimeType: String
    let suggestedFileName: String
    let truncated: Bool
    let finalURL: URL
    let expectedTotalBytes: Int64?
}

private final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allowedOriginURL: URL

    init(allowedOriginURL: URL) {
        self.allowedOriginURL = allowedOriginURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              MCPService.isSameOrigin(nextURL, as: allowedOriginURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

actor MCPService {
    static let shared = MCPService()

    private struct Session {
        var protocolVersion: String
        var sessionId: String?
        var url: URL
        var token: String
        var customHeaders: [MCPHeaderItem]
    }

    nonisolated static let supportedProtocolVersions: [String] = [
        "2025-11-25",
        "2025-06-18",
        "2025-03-26",
        "2024-11-05"
    ]

    nonisolated static func isSupportedProtocolVersion(_ version: String) -> Bool {
        supportedProtocolVersions.contains(version.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var sessions: [String: Session] = [:]

    private static let loopbackSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    nonisolated static func isLoopbackURL(_ url: URL?) -> Bool {
        guard let rawHost = url?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return false
        }
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "0.0.0.0" {
            return true
        }
        return host.hasPrefix("127.")
    }

    nonisolated static func normalizedOrigin(of url: URL) -> (scheme: String, host: String, port: Int)? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return (scheme, host, port)
    }

    nonisolated static func isSameOrigin(_ candidate: URL, as reference: URL) -> Bool {
        guard let a = normalizedOrigin(of: candidate),
              let b = normalizedOrigin(of: reference),
              a.scheme == b.scheme,
              a.port == b.port else {
            return false
        }
        if a.host == b.host {
            return true
        }
        // 允许同机回环别名（如 localhost <-> 127.0.0.1 <-> [::1]）在同协议同端口下互通
        return isLoopbackURL(candidate) && isLoopbackURL(reference)
    }

    nonisolated static func matchServer(
        forRawURL rawURL: String,
        serverName: String,
        in enabledServers: [MCPServer]
    ) -> (server: MCPServer, resolvedURL: URL)? {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return nil }
        let trimmedServerName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)

        let preferredServers: [MCPServer]
        if !trimmedServerName.isEmpty {
            let exact = enabledServers.filter { $0.name.caseInsensitiveCompare(trimmedServerName) == .orderedSame }
            preferredServers = exact + enabledServers.filter { $0.name.caseInsensitiveCompare(trimmedServerName) != .orderedSame }
        } else {
            preferredServers = enabledServers
        }

        if let parsed = URL(string: trimmedURL),
           let scheme = parsed.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           parsed.host != nil {
            for server in preferredServers {
                guard let baseURL = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    continue
                }
                if isSameOrigin(parsed, as: baseURL) {
                    return (server, parsed)
                }
            }
            return nil
        }

        // 相对路径（禁止 //evil.com 等 scheme-relative 跨源地址）
        if trimmedURL.hasPrefix("//") {
            return nil
        }
        let relativeCandidates: [MCPServer]
        if !trimmedServerName.isEmpty {
            relativeCandidates = enabledServers.filter { $0.name.caseInsensitiveCompare(trimmedServerName) == .orderedSame }
        } else if enabledServers.count == 1 {
            relativeCandidates = enabledServers
        } else {
            return nil
        }
        for server in relativeCandidates {
            guard let baseURL = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let resolved = URL(string: trimmedURL, relativeTo: baseURL)?.absoluteURL,
                  isSameOrigin(resolved, as: baseURL) else {
                continue
            }
            return (server, resolved)
        }
        return nil
    }

    nonisolated static func decodeUTF8Safely(_ data: Data, truncated: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if truncated && data.count > 4 {
            for trim in 1...3 {
                if let text = String(data: data.dropLast(trim), encoding: .utf8) {
                    return text
                }
            }
        }
        return nil
    }

    nonisolated static func normalizedImageMimeType(_ mimeType: String) -> String? {
        let lower = mimeType.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch lower {
        case "image/png", "image/jpeg", "image/webp", "image/gif":
            return lower
        case "image/jpg":
            return "image/jpeg"
        default:
            return nil
        }
    }

    nonisolated static func isTextLikeDownload(mimeType: String, contentType: String, data: Data, truncated: Bool) -> Bool {
        let lower = "\(mimeType) \(contentType)".lowercased()
        if lower.contains("text/")
            || lower.contains("json")
            || lower.contains("xml")
            || lower.contains("javascript")
            || lower.contains("ecmascript")
            || lower.contains("x-www-form-urlencoded")
            || lower.contains("yaml")
            || lower.contains("csv")
            || lower.contains("svg") {
            return true
        }
        guard !data.isEmpty else { return true }
        guard !data.contains(0) else { return false }
        return decodeUTF8Safely(data, truncated: truncated) != nil
    }

    nonisolated static func inferDownloadFileName(
        url: URL,
        contentDisposition: String?,
        mimeType: String,
        data: Data,
        truncated: Bool
    ) -> String {
        var rawName: String? = nil
        if let cd = contentDisposition, !cd.isEmpty {
            if let utf8Range = cd.range(of: "filename*=", options: .caseInsensitive) {
                var value = String(cd[utf8Range.upperBound...])
                if let semi = value.firstIndex(of: ";") { value = String(value[..<semi]) }
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if let quoteRange = value.range(of: "''") {
                    value = String(value[quoteRange.upperBound...])
                }
                if let decoded = value.removingPercentEncoding, !decoded.isEmpty {
                    rawName = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                }
            }
            if rawName == nil, let nameRange = cd.range(of: "filename=", options: .caseInsensitive) {
                var value = String(cd[nameRange.upperBound...])
                if let semi = value.firstIndex(of: ";") { value = String(value[..<semi]) }
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !value.isEmpty {
                    rawName = value
                }
            }
        }

        if rawName == nil {
            let comps = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            let meaningful = (comps.first?.lowercased() == "download" && comps.count > 1) ? Array(comps.dropFirst()) : comps
            let joined = meaningful.suffix(3).joined(separator: "_")
            rawName = joined.isEmpty ? "mcp_download" : joined
        }

        let sanitized = String((rawName ?? "mcp_download").map { ch -> Character in
            if ch == "/" || ch == "\\" || ch == ":" || ch == "?" || ch == "#" || ch == "*" || ch == "\"" || ch == "<" || ch == ">" || ch == "|" {
                return "_"
            }
            if ch.isWhitespace {
                return "_"
            }
            return ch
        }).trimmingCharacters(in: CharacterSet(charactersIn: "._ "))

        var fileName = sanitized.isEmpty ? "mcp_download" : String(sanitized.prefix(96))
        if (fileName as NSString).pathExtension.isEmpty {
            let mime = mimeType.lowercased()
            let ext: String
            if mime.contains("json") {
                ext = "json"
            } else if mime.contains("html") {
                ext = "html"
            } else if mime.contains("svg") {
                ext = "svg"
            } else if mime.contains("xml") {
                ext = "xml"
            } else if mime.contains("javascript") || mime.contains("ecmascript") {
                ext = "js"
            } else if mime.contains("css") {
                ext = "css"
            } else if mime == "image/png" {
                ext = "png"
            } else if mime == "image/jpeg" || mime == "image/jpg" {
                ext = "jpg"
            } else if mime == "image/webp" {
                ext = "webp"
            } else if mime == "image/gif" {
                ext = "gif"
            } else if mime.hasPrefix("text/") {
                ext = "txt"
            } else if isTextLikeDownload(mimeType: mime, contentType: mime, data: data, truncated: truncated),
                      let head = decodeUTF8Safely(Data(data.prefix(256)), truncated: true)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if head.hasPrefix("{") || head.hasPrefix("[") {
                    ext = "json"
                } else if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") {
                    ext = "html"
                } else if head.hasPrefix("<svg") {
                    ext = "svg"
                } else {
                    ext = "txt"
                }
            } else {
                ext = "bin"
            }
            fileName += ".\(ext)"
        }
        return fileName
    }

    func fetchDownload(
        server: MCPServer,
        url: URL,
        maxBytes: Int = 4 * 1024 * 1024
    ) async throws -> MCPDownloadResult {
        guard let serverURL = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.isSameOrigin(url, as: serverURL) else {
            throw NSError(
                domain: "MCPService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "安全限制：仅允许拉取与已启用 MCP 服务同源（相同协议、主机与端口）的下载链接。"]
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("OpenMCP-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        for header in server.customHeaders {
            let key = header.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = header.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let lower = key.lowercased()
            if lower == "content-type" || lower == "mcp-protocol-version" || lower == "mcp-session-id" || lower == "host" || lower == "content-length" {
                continue
            }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let authHeader = Self.normalizeAuthorizationHeader(server.token) {
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }

        let activeSession = urlSession(for: url)
        let redirectDelegate = SameOriginRedirectDelegate(allowedOriginURL: serverURL)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await activeSession.bytes(for: request, delegate: redirectDelegate)
        } catch {
            throw Self.friendlyConnectionError(error, url: url)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if (300...399).contains(httpResponse.statusCode) {
            let location = httpResponse.value(forHTTPHeaderField: "Location") ?? "未知目标"
            throw NSError(
                domain: "MCPService",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "已阻止下载链接的跨域重定向（目标：\(location)）。"]
            )
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let status = httpResponse.statusCode
            var errData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                errData.append(byte)
                if errData.count >= 2048 { break }
            }
            let detail = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160) ?? ""
            let message: String
            if status == 401 || status == 403 {
                message = detail.isEmpty
                    ? "下载鉴权失败 (HTTP \(status))，请检查该 MCP 服务的认证令牌。"
                    : "下载鉴权失败 (HTTP \(status))：\(detail)"
            } else if status == 404 || status == 410 {
                message = "下载链接不存在或已过期 (HTTP \(status))，请重新调用对应 MCP 工具获取最新链接。"
            } else {
                message = detail.isEmpty ? "下载失败 (HTTP \(status))" : "下载失败 (HTTP \(status))：\(detail)"
            }
            throw NSError(domain: "MCPService", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }

        let effectiveMax = max(1024, maxBytes)
        let expectedLen = httpResponse.expectedContentLength > 0 ? httpResponse.expectedContentLength : nil
        var data = Data()
        if let expectedLen {
            data.reserveCapacity(min(effectiveMax, Int(min(expectedLen, Int64(effectiveMax)))))
        }
        var truncated = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= effectiveMax {
                truncated = true
                break
            }
            data.append(byte)
        }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? httpResponse.mimeType ?? "application/octet-stream")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mimeType = (httpResponse.mimeType ?? contentType.split(separator: ";").first.map(String.init) ?? "application/octet-stream")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let fileName = Self.inferDownloadFileName(
            url: httpResponse.url ?? url,
            contentDisposition: httpResponse.value(forHTTPHeaderField: "Content-Disposition"),
            mimeType: mimeType,
            data: data,
            truncated: truncated
        )
        return MCPDownloadResult(
            data: data,
            contentType: contentType,
            mimeType: mimeType,
            suggestedFileName: fileName,
            truncated: truncated,
            finalURL: httpResponse.url ?? url,
            expectedTotalBytes: expectedLen
        )
    }

    private func urlSession(for url: URL?) -> URLSession {
        Self.isLoopbackURL(url) ? Self.loopbackSession : URLSession.shared
    }

    nonisolated static func normalizeAuthorizationHeader(_ rawToken: String) -> String? {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("bearer ") {
            return trimmed
        }
        return "Bearer \(trimmed)"
    }

    nonisolated static func friendlyConnectionError(_ error: Error, url: URL) -> Error {
        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain, isLoopbackURL(url) else {
            return error
        }
        let host = url.host ?? "127.0.0.1"
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        switch nsErr.code {
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return NSError(
                domain: "MCPService",
                code: nsErr.code,
                userInfo: [NSLocalizedDescriptionKey: "无法连接本机 MCP 服务（\(host):\(port)），请确认目标 App 中的「MCP 服务器」开关已开启且状态为运行中，并核对地址与端口。"]
            )
        case NSURLErrorTimedOut:
            return NSError(
                domain: "MCPService",
                code: nsErr.code,
                userInfo: [NSLocalizedDescriptionKey: "连接本机 MCP 服务超时（\(host):\(port)），请确认服务在后台仍处于运行状态。"]
            )
        default:
            return error
        }
    }

    private func isFatalInitializeError(_ error: Error, isLoopback: Bool) -> Bool {
        if error is CancellationError || Task.isCancelled {
            return true
        }
        let nsErr = error as NSError
        if nsErr.domain == "MCPService" && (nsErr.code == 401 || nsErr.code == 403) {
            return true
        }
        if nsErr.domain == NSURLErrorDomain {
            if nsErr.code == NSURLErrorBadURL || nsErr.code == NSURLErrorUnsupportedURL {
                return true
            }
            if isLoopback && (
                nsErr.code == NSURLErrorCannotConnectToHost ||
                nsErr.code == NSURLErrorTimedOut ||
                nsErr.code == NSURLErrorNotConnectedToInternet
            ) {
                return true
            }
        }
        return false
    }

    private func session(for server: MCPServer, url: URL) async throws -> Session {
        let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = sessions[server.id],
           existing.url == url,
           existing.token == token,
           existing.customHeaders == server.customHeaders {
            return existing
        }
        sessions.removeValue(forKey: server.id)

        let isLoopback = Self.isLoopbackURL(url)
        let candidateVersions = Self.supportedProtocolVersions
        var lastInitError: Error? = nil

        for candidateVersion in candidateVersions {
            do {
                let requestId = UUID().uuidString
                let initBody: [String: Any] = [
                    "jsonrpc": "2.0",
                    "id": requestId,
                    "method": "initialize",
                    "params": [
                        "protocolVersion": candidateVersion,
                        "capabilities": [String: Any](),
                        "clientInfo": [
                            "name": "OpenMCP-iOS",
                            "version": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.4.3"
                        ]
                    ]
                ]
                let initRequest = try makeRequest(server: server, url: url, body: initBody, session: nil, timeout: 15)
                let (initData, initResponse) = try await send(initRequest, maxRetries: isLoopback ? 0 : 1)
                let parsedInit = try parseResponse(data: initData, expectedID: requestId).response
                guard let initObject = parsedInit as? [String: Any] else {
                    throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 初始化响应格式无效"])
                }
                if let error = initObject["error"] as? [String: Any], let message = error["message"] as? String {
                    throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
                }
                guard let result = initObject["result"] as? [String: Any] else {
                    throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 初始化响应缺少 result"])
                }

                let serverVersion = (result["protocolVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard Self.isSupportedProtocolVersion(serverVersion) else {
                    let displayVersion = serverVersion.isEmpty ? "缺失" : serverVersion
                    throw NSError(
                        domain: "MCPService",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "MCP 协议版本不兼容，客户端支持 \(Self.supportedProtocolVersions.joined(separator: " / "))，服务端返回 \(displayVersion)"]
                    )
                }

                let newSession = Session(
                    protocolVersion: serverVersion,
                    sessionId: initResponse.value(forHTTPHeaderField: "Mcp-Session-Id"),
                    url: url,
                    token: token,
                    customHeaders: server.customHeaders
                )
                let notification: [String: Any] = [
                    "jsonrpc": "2.0",
                    "method": "notifications/initialized"
                ]
                let notificationRequest = try makeRequest(server: server, url: url, body: notification, session: newSession, timeout: 10)
                _ = try await send(notificationRequest, serverId: server.id, maxRetries: isLoopback ? 0 : 1)
                sessions[server.id] = newSession
                return newSession
            } catch {
                let mappedError = Self.friendlyConnectionError(error, url: url)
                lastInitError = mappedError
                if isFatalInitializeError(error, isLoopback: isLoopback) {
                    throw mappedError
                }
            }
        }

        throw lastInitError ?? NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 初始化握手失败"])
    }

    private func makeRequest(
        server: MCPServer,
        url: URL,
        body: [String: Any],
        session: Session?,
        timeout: TimeInterval
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("OpenMCP-iOS/1.0", forHTTPHeaderField: "User-Agent")
        for header in server.customHeaders {
            let key = header.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = header.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let lower = key.lowercased()
            if lower == "content-type" || lower == "mcp-protocol-version" || lower == "mcp-session-id" {
                continue
            }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let authHeader = Self.normalizeAuthorizationHeader(server.token) {
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        if let session = session {
            request.setValue(session.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            if let sessionId = session.sessionId {
                request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = timeout
        return request
    }

    private func send(_ request: URLRequest, serverId: String? = nil, maxRetries: Int = 2) async throws -> (Data, HTTPURLResponse) {
        let isLoopback = Self.isLoopbackURL(request.url)
        let activeSession = urlSession(for: request.url)
        let effectiveMaxRetries = isLoopback ? 0 : maxRetries
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await activeSession.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if (200...299).contains(httpResponse.statusCode) {
                    return (data, httpResponse)
                }
                if httpResponse.statusCode == 404, let serverId = serverId {
                    sessions.removeValue(forKey: serverId)
                }
                if OpenAIService.isRetryableHTTPStatus(httpResponse.statusCode), attempt < effectiveMaxRetries {
                    attempt += 1
                    let retryAfterSec = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                    let delay = min(6.0, max(0.5, retryAfterSec ?? (pow(2.0, Double(attempt - 1)) * 0.8 + Double.random(in: 0.1...0.3))))
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                let responseText = String(data: data, encoding: .utf8) ?? ""
                let message: String
                if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                    let detail = responseText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)
                    message = detail.isEmpty
                        ? "鉴权失败 (HTTP \(httpResponse.statusCode))，请检查认证令牌 (Bearer Token) 是否正确"
                        : "鉴权失败 (HTTP \(httpResponse.statusCode))，请检查认证令牌：\(detail)"
                } else {
                    message = "MCP 请求失败 (HTTP \(httpResponse.statusCode)): \(responseText.prefix(200))"
                }
                throw NSError(
                    domain: "MCPService",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                if OpenAIService.isTransientNetworkError(error), attempt < effectiveMaxRetries {
                    attempt += 1
                    let waited = await OpenAIService.waitForNetworkIfOffline(maxWaitSeconds: 12)
                    try Task.checkCancellation()
                    if !waited {
                        let delay = min(4.0, pow(2.0, Double(attempt - 1)) * 0.8 + Double.random(in: 0.1...0.3))
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                    continue
                }
                if let url = request.url {
                    throw Self.friendlyConnectionError(error, url: url)
                }
                throw error
            }
        }
    }

    private func rpcRequest(
        server: MCPServer,
        url: URL,
        method: String,
        params: [String: Any],
        timeout: TimeInterval = 25
    ) async throws -> [String: Any] {
        var didResetSession = false
        while true {
            let activeSession = try await session(for: server, url: url)
            let requestId = UUID().uuidString
            let body: [String: Any] = [
                "jsonrpc": "2.0",
                "id": requestId,
                "method": method,
                "params": params
            ]
            let req = try makeRequest(server: server, url: url, body: body, session: activeSession, timeout: timeout)
            let data: Data
            do {
                (data, _) = try await send(req, serverId: server.id)
            } catch let nsErr as NSError where nsErr.domain == "MCPService" && nsErr.code == 404 && !didResetSession {
                didResetSession = true
                sessions.removeValue(forKey: server.id)
                continue
            }
            let parsedJSON = try parseResponse(data: data, expectedID: requestId).response
            guard let dict = parsedJSON as? [String: Any] else {
                throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 返回数据格式无效"])
            }
            if let error = dict["error"] as? [String: Any] {
                let code = (error["code"] as? Int) ?? (error["code"] as? NSNumber)?.intValue ?? -1
                let message = error["message"] as? String ?? "未知 JSON-RPC 错误"
                throw NSError(domain: "MCPService", code: code, userInfo: [NSLocalizedDescriptionKey: message])
            }
            guard let result = dict["result"] as? [String: Any] else {
                throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 响应缺少 result"])
            }
            return result
        }
    }

    private func fetchPaginatedItems(
        from server: MCPServer,
        method: String,
        arrayKey: String
    ) async throws -> [[String: Any]] {
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }
        var items: [[String: Any]] = []
        var cursor: String? = nil
        var seenCursors: Set<String> = []

        while true {
            var params: [String: Any] = [:]
            if let cursor {
                params["cursor"] = cursor
            }
            let result = try await rpcRequest(server: server, url: url, method: method, params: params, timeout: 25)
            guard let page = result[arrayKey] as? [[String: Any]] else {
                throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP \(method) 响应缺少 \(arrayKey)"])
            }
            items.append(contentsOf: page)

            guard let nextCursor = result["nextCursor"] as? String, !nextCursor.isEmpty else {
                break
            }
            guard seenCursors.insert(nextCursor).inserted else {
                throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP \(method) 返回了重复分页游标"])
            }
            cursor = nextCursor
        }
        return items
    }

    func fetchTools(from server: MCPServer) async throws -> [MCPTool] {
        let toolsArray = try await fetchPaginatedItems(from: server, method: "tools/list", arrayKey: "tools")

        let prefix = server.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" }
        var tools: [MCPTool] = []

        for raw in toolsArray {
            guard let rawName = raw["name"] as? String else { continue }
            let desc = (raw["description"] as? String) ?? rawName
            let sanitizedRaw = rawName.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            let toolKey = sanitizedRaw.hasPrefix("\(prefix)_") ? sanitizedRaw : "\(prefix)_\(sanitizedRaw)"

            var schemaStr = "{}"
            if let schema = raw["inputSchema"],
               let schemaData = try? JSONSerialization.data(withJSONObject: schema),
               let str = String(data: schemaData, encoding: .utf8) {
                schemaStr = str
            }

            tools.append(MCPTool(name: toolKey, rawName: rawName, description: desc, inputSchemaJSON: schemaStr, isEnabled: true))
        }

        return tools
    }

    func fetchResources(from server: MCPServer) async throws -> [MCPResource] {
        do {
            let items = try await fetchPaginatedItems(from: server, method: "resources/list", arrayKey: "resources")
            return items.compactMap { raw in
                guard let uri = raw["uri"] as? String, !uri.isEmpty else { return nil }
                let name = (raw["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? uri
                let description = raw["description"] as? String
                let mimeType = raw["mimeType"] as? String
                return MCPResource(uri: uri, name: name, description: description, mimeType: mimeType)
            }
        } catch let error as NSError where error.domain == "MCPService" && (error.code == -32601 || error.code == -32602 || error.code == 404 || error.code == 405) {
            return []
        }
    }

    func readResource(server: MCPServer, uri: String) async throws -> (text: String, mimeType: String?) {
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }
        let result = try await rpcRequest(server: server, url: url, method: "resources/read", params: ["uri": uri], timeout: 30)
        guard let contents = result["contents"] as? [[String: Any]], !contents.isEmpty else {
            throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP 资源内容为空"])
        }
        var chunks: [String] = []
        var detectedMime: String? = nil
        for item in contents {
            if detectedMime == nil, let mime = item["mimeType"] as? String, !mime.isEmpty {
                detectedMime = mime
            }
            if let text = item["text"] as? String {
                chunks.append(text)
            } else if let blob = item["blob"] as? String,
                      let data = Data(base64Encoded: blob),
                      let decoded = String(data: data, encoding: .utf8) {
                chunks.append(decoded)
            }
        }
        let joined = chunks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "该 MCP 资源不包含可读取的文本内容"])
        }
        return (joined, detectedMime)
    }

    func fetchPrompts(from server: MCPServer) async throws -> [MCPPrompt] {
        do {
            let items = try await fetchPaginatedItems(from: server, method: "prompts/list", arrayKey: "prompts")
            return items.compactMap { raw in
                guard let name = raw["name"] as? String, !name.isEmpty else { return nil }
                let description = raw["description"] as? String
                let rawArgs = raw["arguments"] as? [[String: Any]] ?? []
                let args: [MCPPromptArgument] = rawArgs.compactMap { arg in
                    guard let argName = arg["name"] as? String, !argName.isEmpty else { return nil }
                    return MCPPromptArgument(
                        name: argName,
                        description: arg["description"] as? String,
                        required: (arg["required"] as? Bool) ?? false
                    )
                }
                return MCPPrompt(name: name, description: description, arguments: args)
            }
        } catch let error as NSError where error.domain == "MCPService" && (error.code == -32601 || error.code == -32602 || error.code == 404 || error.code == 405) {
            return []
        }
    }

    func getPrompt(server: MCPServer, name: String, arguments: [String: String]) async throws -> String {
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }
        var params: [String: Any] = ["name": name]
        let filteredArgs = arguments.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !filteredArgs.isEmpty {
            params["arguments"] = filteredArgs
        }
        let result = try await rpcRequest(server: server, url: url, method: "prompts/get", params: params, timeout: 25)
        guard let messages = result["messages"] as? [[String: Any]], !messages.isEmpty else {
            if let desc = result["description"] as? String, !desc.isEmpty {
                return desc
            }
            throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP Prompt 模板未返回消息内容"])
        }

        var pieces: [String] = []
        for msg in messages {
            if let contentDict = msg["content"] as? [String: Any] {
                if let text = contentDict["text"] as? String, !text.isEmpty {
                    pieces.append(text)
                } else if let resource = contentDict["resource"] as? [String: Any],
                          let resText = resource["text"] as? String, !resText.isEmpty {
                    pieces.append(resText)
                }
            } else if let contentStr = msg["content"] as? String, !contentStr.isEmpty {
                pieces.append(contentStr)
            } else if let contentArray = msg["content"] as? [[String: Any]] {
                for item in contentArray {
                    if let text = item["text"] as? String, !text.isEmpty {
                        pieces.append(text)
                    }
                }
            }
        }
        let joined = pieces.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "MCP Prompt 模板内容为空"])
        }
        return joined
    }

    nonisolated static func mergeTools(existing: [MCPTool], fetched: [MCPTool]) -> [MCPTool] {
        var existingByRawName: [String: MCPTool] = [:]
        var existingByName: [String: MCPTool] = [:]
        for tool in existing {
            existingByRawName[tool.rawName] = tool
            existingByName[tool.name] = tool
        }
        return fetched.map { incoming in
            var merged = incoming
            if let prev = existingByRawName[incoming.rawName] ?? existingByName[incoming.name] {
                merged.isEnabled = prev.isEnabled
            }
            return merged
        }
    }

    func callTool(server: MCPServer, rawName: String, argumentsJSON: String) async throws -> String {
        try await callToolDetailed(server: server, rawName: rawName, argumentsJSON: argumentsJSON).text
    }

    func callToolDetailed(
        server: MCPServer,
        rawName: String,
        argumentsJSON: String,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> MCPToolCallOutput {
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }

        let serverId = server.id
        let hadExistingSession = (sessions[serverId] != nil)
        var parsedArgs: Any = [String: Any]()
        if let argsData = argumentsJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: argsData) {
            parsedArgs = obj
        }

        var didRetryPreConnect = false
        var didRetryExpiredSession = false
        let parsedResult: (response: Any, toolsListChanged: Bool)
        while true {
            try Task.checkCancellation()
            let activeSession = try await session(for: server, url: url)
            let requestId = UUID().uuidString
            let callPayload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": requestId,
                "method": "tools/call",
                "params": [
                    "name": rawName,
                    "arguments": parsedArgs,
                    "_meta": [
                        "progressToken": requestId
                    ]
                ]
            ]
            let request = try makeRequest(server: server, url: url, body: callPayload, session: activeSession, timeout: 90)
            do {
                parsedResult = try await sendToolCallStreaming(
                    request,
                    serverId: serverId,
                    expectedID: requestId,
                    onProgress: onProgress
                )
                break
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                // 仅在“会话过期 404”或“确认未发到服务端的建连/离线错误”时自动重试一次，避免副作用工具被重复执行
                let nsErr = error as NSError
                if nsErr.domain == "MCPService",
                   nsErr.code == 404,
                   !didRetryExpiredSession {
                    didRetryExpiredSession = true
                    sessions.removeValue(forKey: serverId)
                    onProgress?("会话过期，重新连接中…")
                    continue
                }
                if !Self.isLoopbackURL(url), OpenAIService.isPreConnectNetworkError(error), !didRetryPreConnect {
                    didRetryPreConnect = true
                    onProgress?("网络断开，等待恢复后重连…")
                    let waited = await OpenAIService.waitForNetworkIfOffline(maxWaitSeconds: 12)
                    try Task.checkCancellation()
                    if !waited {
                        try await Task.sleep(nanoseconds: 800_000_000)
                    }
                    continue
                }
                // 若因服务端重启/Session 过期导致 404，后台触发一次工具目录检查以便下一轮使用最新定义
                if sessions[serverId] == nil {
                    Task { @MainActor in
                        _ = await MCPToolSyncManager.shared.syncServer(id: serverId, force: true)
                    }
                }
                throw error
            }
        }

        if parsedResult.toolsListChanged {
            Task { @MainActor in
                _ = await MCPToolSyncManager.shared.syncServer(id: serverId, force: true)
            }
        } else if !hadExistingSession {
            Task { @MainActor in
                _ = await MCPToolSyncManager.shared.syncServer(id: serverId, force: false)
            }
        }

        let parsedJSON = parsedResult.response
        guard let dict = parsedJSON as? [String: Any] else {
            return MCPToolCallOutput(text: String(describing: parsedJSON), images: [])
        }

        if let error = dict["error"] as? [String: Any], let msg = error["message"] as? String {
            let errorCode = (error["code"] as? Int) ?? (error["code"] as? NSNumber)?.intValue
            if errorCode == -32601 || errorCode == -32602 {
                Task { @MainActor in
                    _ = await MCPToolSyncManager.shared.syncServer(id: serverId, force: true)
                }
            }
            throw NSError(domain: "MCPService", code: errorCode ?? -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        let resultObj = dict["result"] ?? dict
        return Self.extractToolOutput(from: resultObj)
    }

    private func sendToolCallStreaming(
        _ request: URLRequest,
        serverId: String,
        expectedID: String,
        onProgress: (@Sendable (String) -> Void)?
    ) async throws -> (response: Any, toolsListChanged: Bool) {
        let activeSession = urlSession(for: request.url)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await activeSession.bytes(for: request)
        } catch {
            if let url = request.url {
                throw Self.friendlyConnectionError(error, url: url)
            }
            throw error
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 404 {
                sessions.removeValue(forKey: serverId)
            }
            var errorData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                errorData.append(byte)
                if errorData.count > 8192 { break }
            }
            let responseText = String(data: errorData, encoding: .utf8) ?? ""
            let message: String
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                let detail = responseText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)
                message = detail.isEmpty
                    ? "鉴权失败 (HTTP \(httpResponse.statusCode))，请检查认证令牌 (Bearer Token) 是否正确"
                    : "鉴权失败 (HTTP \(httpResponse.statusCode))，请检查认证令牌：\(detail)"
            } else {
                message = "MCP 请求失败 (HTTP \(httpResponse.statusCode)): \(responseText.prefix(200))"
            }
            throw NSError(
                domain: "MCPService",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if !contentType.contains("event-stream") {
            var rawData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                rawData.append(byte)
            }
            return try parseResponse(data: rawData, expectedID: expectedID)
        }

        var toolsListChanged = false
        var dataLines: [String] = []
        var lineBuffer = Data()
        var matchedResponse: Any? = nil

        func handleSSEObject(_ object: Any) {
            if containsToolsListChangedNotification(object) {
                toolsListChanged = true
            }
            if let progressLabel = extractProgressLabel(from: object) {
                onProgress?(progressLabel)
            }
            if responseMatches(object, expectedID: expectedID) {
                matchedResponse = object
            }
        }

        func flushEvent() {
            guard !dataLines.isEmpty else { return }
            let payload = dataLines.joined(separator: "\n")
            dataLines.removeAll(keepingCapacity: true)
            guard payload != "[DONE]",
                  let payloadData = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: payloadData) else { return }
            handleSSEObject(object)
        }

        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if lineBuffer.last == 0x0D {
                    lineBuffer.removeLast()
                }
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                if line.isEmpty {
                    flushEvent()
                    if matchedResponse != nil { break }
                    continue
                }
                if line.hasPrefix(":") { continue }
                if line.hasPrefix("data:") {
                    var value = String(line.dropFirst(5))
                    if value.first == " " { value.removeFirst() }
                    dataLines.append(value)
                }
            } else {
                lineBuffer.append(byte)
            }
        }
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5))
                if value.first == " " { value.removeFirst() }
                dataLines.append(value)
            }
        }
        flushEvent()

        if let matchedResponse {
            return (matchedResponse, toolsListChanged)
        }
        throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到与请求 ID 匹配的 MCP 响应"])
    }

    private func extractProgressLabel(from object: Any) -> String? {
        guard let dict = object as? [String: Any],
              (dict["method"] as? String) == "notifications/progress",
              let params = dict["params"] as? [String: Any] else {
            return nil
        }
        let message = (params["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let progress = (params["progress"] as? Double) ?? (params["progress"] as? NSNumber)?.doubleValue
        let total = (params["total"] as? Double) ?? (params["total"] as? NSNumber)?.doubleValue

        if let progress, let total, total > 0 {
            let pct = Int(((progress / total) * 100.0).rounded())
            return message.isEmpty ? "进度 \(pct)%" : "\(message) (\(pct)%)"
        }
        if !message.isEmpty {
            return message
        }
        if let progress {
            return "进度 \(Int(progress.rounded()))"
        }
        return nil
    }

    private func parseResponse(
        data: Data,
        expectedID: String? = nil
    ) throws -> (response: Any, toolsListChanged: Bool) {
        var toolsListChanged = false
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if containsToolsListChangedNotification(json) {
                toolsListChanged = true
            }
            if responseMatches(json, expectedID: expectedID) {
                return (json, toolsListChanged)
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法解析 MCP 响应"])
        }

        var dataLines: [String] = []
        var matchedResponse: Any? = nil
        func flushEvent() {
            guard !dataLines.isEmpty else { return }
            let payload = dataLines.joined(separator: "\n")
            dataLines.removeAll(keepingCapacity: true)
            guard payload != "[DONE]",
                  let payloadData = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: payloadData) else { return }
            if containsToolsListChangedNotification(object) {
                toolsListChanged = true
            }
            if responseMatches(object, expectedID: expectedID) {
                matchedResponse = object
            }
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty {
                flushEvent()
                continue
            }
            if line.hasPrefix(":") { continue }
            if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5))
                if value.first == " " {
                    value.removeFirst()
                }
                dataLines.append(value)
            }
        }
        flushEvent()

        if let matchedResponse = matchedResponse {
            return (matchedResponse, toolsListChanged)
        }
        let description = expectedID == nil ? "无法解析 MCP 响应" : "未找到与请求 ID 匹配的 MCP 响应"
        throw NSError(domain: "MCPService", code: -1, userInfo: [NSLocalizedDescriptionKey: description])
    }

    private func containsToolsListChangedNotification(_ object: Any) -> Bool {
        if let dict = object as? [String: Any] {
            return (dict["method"] as? String) == "notifications/tools/list_changed"
        }
        if let arr = object as? [[String: Any]] {
            return arr.contains { ($0["method"] as? String) == "notifications/tools/list_changed" }
        }
        return false
    }

    private func responseMatches(_ object: Any, expectedID: String?) -> Bool {
        guard let expectedID = expectedID else { return true }
        guard let dictionary = object as? [String: Any], let rawID = dictionary["id"] else {
            return false
        }
        if let responseID = rawID as? String {
            return responseID == expectedID
        }
        if let numberID = rawID as? NSNumber {
            return numberID.stringValue == expectedID
        }
        return false
    }

    nonisolated static func extractToolOutput(from object: Any) -> MCPToolCallOutput {
        if let dict = object as? [String: Any] {
            if let contentArray = dict["content"] as? [[String: Any]] {
                var pieces: [String] = []
                var images: [MCPExtractedImage] = []
                for item in contentArray {
                    let itemType = (item["type"] as? String ?? "").lowercased()
                    if itemType == "image",
                       let data = item["data"] as? String,
                       !data.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let mime = (item["mimeType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        images.append(MCPExtractedImage(mimeType: (mime?.isEmpty == false) ? mime! : "image/png", base64Data: data))
                    } else if let text = item["text"] as? String {
                        pieces.append(text)
                    } else if let resource = item["resource"] as? [String: Any] {
                        if let resText = resource["text"] as? String {
                            pieces.append(resText)
                        } else if let blob = resource["blob"] as? String {
                            let resMime = (resource["mimeType"] as? String ?? "").lowercased()
                            if resMime.hasPrefix("image/") {
                                images.append(MCPExtractedImage(mimeType: resMime, base64Data: blob))
                            } else if let data = Data(base64Encoded: blob),
                                      let decoded = String(data: data, encoding: .utf8) {
                                pieces.append(decoded)
                            }
                        }
                    }
                }
                if !pieces.isEmpty || !images.isEmpty {
                    if pieces.isEmpty && !images.isEmpty {
                        pieces.append("（MCP 工具返回了 \(images.count) 张图片输出，已附加到工具上下文）")
                    }
                    return MCPToolCallOutput(text: pieces.joined(separator: "\n\n"), images: images)
                }
            }
            if let isError = dict["isError"] as? Bool, isError {
                if let msg = dict["message"] as? String {
                    return MCPToolCallOutput(text: "执行失败: \(msg)", images: [])
                }
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted),
               let str = String(data: data, encoding: .utf8) {
                return MCPToolCallOutput(text: str, images: [])
            }
        }
        if let str = object as? String {
            return MCPToolCallOutput(text: str, images: [])
        }
        return MCPToolCallOutput(text: String(describing: object), images: [])
    }

    private func extractContent(from object: Any) -> String {
        Self.extractToolOutput(from: object).text
    }
}

@MainActor
final class MCPToolSyncManager {
    static let shared = MCPToolSyncManager()

    private let staleInterval: TimeInterval = 15 * 60
    private let failureCooldown: TimeInterval = 2 * 60

    private var inFlightServerIds: Set<String> = []
    private var lastSyncCheckAt: [String: Date] = [:]
    private var lastFailedAt: [String: Date] = [:]
    private var foregroundObserver: NSObjectProtocol?

    private init() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleSyncStaleServers()
            }
        }
    }

    func scheduleSyncStaleServers() {
        Task { @MainActor in
            await syncStaleServersIfNeeded()
        }
    }

    func syncStaleServersIfNeeded(force: Bool = false) async {
        let targetIds = DataStorage.shared.servers
            .filter { force || $0.isEnabled }
            .map(\.id)
        guard !targetIds.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for serverId in targetIds {
                group.addTask { @MainActor in
                    _ = await MCPToolSyncManager.shared.syncServer(id: serverId, force: force)
                }
            }
        }
    }

    @discardableResult
    func syncServer(id: String, force: Bool = false) async -> Bool {
        guard !inFlightServerIds.contains(id) else { return false }
        guard let initial = DataStorage.shared.servers.first(where: { $0.id == id }) else {
            return false
        }

        let now = Date()
        if !force {
            guard initial.isEnabled else { return false }
            if let failedAt = lastFailedAt[id], now.timeIntervalSince(failedAt) < failureCooldown {
                return false
            }
            if let refDate = lastSyncCheckAt[id] ?? initial.lastChecked,
               now.timeIntervalSince(refDate) < staleInterval {
                return false
            }
        }

        inFlightServerIds.insert(id)
        defer { inFlightServerIds.remove(id) }

        do {
            let fetched = try await MCPService.shared.fetchTools(from: initial)
            let fetchedResources = (try? await MCPService.shared.fetchResources(from: initial)) ?? initial.resources
            let fetchedPrompts = (try? await MCPService.shared.fetchPrompts(from: initial)) ?? initial.prompts
            guard let latest = DataStorage.shared.servers.first(where: { $0.id == id }),
                  latest.url == initial.url,
                  latest.token == initial.token,
                  latest.name == initial.name,
                  latest.customHeaders == initial.customHeaders else {
                return false
            }

            let merged = MCPService.mergeTools(existing: latest.tools, fetched: fetched)
            lastSyncCheckAt[id] = Date()
            lastFailedAt.removeValue(forKey: id)

            let changed = (latest.tools != merged)
                || (latest.resources != fetchedResources)
                || (latest.prompts != fetchedPrompts)
            if changed || (force && (latest.statusMessage != "连接正常" || latest.lastChecked == nil)) {
                var updated = latest
                updated.tools = merged
                updated.resources = fetchedResources
                updated.prompts = fetchedPrompts
                updated.lastChecked = Date()
                updated.statusMessage = "连接正常"
                DataStorage.shared.addOrUpdateServer(updated)
            }
            return true
        } catch {
            lastFailedAt[id] = Date()
            return false
        }
    }
}
