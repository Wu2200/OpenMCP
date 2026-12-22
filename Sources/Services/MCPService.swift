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

    private func session(for server: MCPServer, url: URL) async throws -> Session {
        let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = sessions[server.id],
           existing.url == url,
           existing.token == token,
           existing.customHeaders == server.customHeaders {
            return existing
        }
        sessions.removeValue(forKey: server.id)

        let candidateVersions = ["2025-03-26", "2024-11-05"]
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
                            "version": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.4.2"
                        ]
                    ]
                ]
                let initRequest = try makeRequest(server: server, url: url, body: initBody, session: nil, timeout: 15)
                let (initData, initResponse) = try await send(initRequest)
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
                _ = try await send(notificationRequest, serverId: server.id)
                sessions[server.id] = newSession
                return newSession
            } catch {
                lastInitError = error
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
        let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue(token.hasPrefix("Bearer ") ? token : "Bearer \(token)", forHTTPHeaderField: "Authorization")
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
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if (200...299).contains(httpResponse.statusCode) {
                    return (data, httpResponse)
                }
                if httpResponse.statusCode == 404, let serverId = serverId {
                    sessions.removeValue(forKey: serverId)
                }
                if OpenAIService.isRetryableHTTPStatus(httpResponse.statusCode), attempt < maxRetries {
                    attempt += 1
                    let retryAfterSec = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                    let delay = min(6.0, max(0.5, retryAfterSec ?? (pow(2.0, Double(attempt - 1)) * 0.8 + Double.random(in: 0.1...0.3))))
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                let responseText = String(data: data, encoding: .utf8) ?? ""
                throw NSError(
                    domain: "MCPService",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "MCP 请求失败 (HTTP \(httpResponse.statusCode)): \(responseText.prefix(200))"]
                )
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                if OpenAIService.isTransientNetworkError(error), attempt < maxRetries {
                    attempt += 1
                    let waited = await OpenAIService.waitForNetworkIfOffline(maxWaitSeconds: 12)
                    try Task.checkCancellation()
                    if !waited {
                        let delay = min(4.0, pow(2.0, Double(attempt - 1)) * 0.8 + Double.random(in: 0.1...0.3))
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                    continue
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
                if OpenAIService.isPreConnectNetworkError(error), !didRetryPreConnect {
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
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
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
            throw NSError(
                domain: "MCPService",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "MCP 请求失败 (HTTP \(httpResponse.statusCode)): \(responseText.prefix(200))"]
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
        guard let dictionary = object as? [String: Any],
              let responseID = dictionary["id"] as? String else { return false }
        return responseID == expectedID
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
