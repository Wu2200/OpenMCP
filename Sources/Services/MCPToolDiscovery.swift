import Foundation

struct PreparedMCPTool {
    let name: String
    let originalName: String
    let serverId: String
    let serverName: String
    let description: String
    let definition: [String: Any]
    let estimatedSchemaTokens: Int
}

enum MCPToolDiscovery {
    static let functionName = "openmcp_discover_mcp_tools"
    static let callToolName = "openmcp_call_mcp_tool"
    static let resourceReadName = "openmcp_read_mcp_resource"
    static let downloadFetchName = "openmcp_fetch_mcp_download"
    static let maximumSearchRounds = 8
    static let directToolsThreshold = 20
    static let directSchemaTokenBudget = 6_000
    static let maxNewToolsPerSearch = 8
    static let maxSelectedTools = 24

    static let callToolDefinition: [String: Any] = [
        "type": "function",
        "function": [
            "name": callToolName,
            "description": "统一调用已启用 MCP 服务工具的静态入口（不会改动顶层工具列表，完整保留前缀缓存）。先通过 openmcp_discover_mcp_tools 查到工具名与参数定义后，直接调用本工具传入 name 与 arguments 即可；多个独立只读调用可同一轮并行发起。",
            "parameters": [
                "type": "object",
                "properties": [
                    "name": [
                        "type": "string",
                        "description": "openmcp_discover_mcp_tools 返回或工具目录中列出的精确工具名称。"
                    ],
                    "arguments": [
                        "type": "object",
                        "description": "可选：传给目标 MCP 工具的参数对象，需符合工具的参数定义；无参数时可省略或传 {}。",
                        "additionalProperties": true
                    ]
                ],
                "required": ["name"]
            ]
        ]
    ]

    static let resourceReadDefinition: [String: Any] = [
        "type": "function",
        "function": [
            "name": resourceReadName,
            "description": "读取已启用 MCP 服务暴露的只读资源内容 (resources/read)。当系统提示词列出了相关 MCP 资源 URI 时调用此工具读取内容。",
            "parameters": [
                "type": "object",
                "properties": [
                    "server_name": [
                        "type": "string",
                        "description": "MCP 服务名称（与资源目录中一致）。"
                    ],
                    "uri": [
                        "type": "string",
                        "description": "要读取的资源 URI。"
                    ]
                ],
                "required": ["server_name", "uri"]
            ]
        ]
    ]

    static let downloadFetchDefinition: [String: Any] = [
        "type": "function",
        "function": [
            "name": downloadFetchName,
            "description": "按需拉取已启用 MCP 服务工具结果中返回的同源只读下载链接内容（例如圈X/本地 MCP 返回的 http://127.0.0.1:9979/download/...）。仅在确实需要查看响应体或附件内容时调用，不要对无关链接盲目下载；大文本会自动保存至当前对话工作区并支持按行读取。",
            "parameters": [
                "type": "object",
                "properties": [
                    "url": [
                        "type": "string",
                        "description": "MCP 工具结果中返回的下载链接（支持同源完整 http(s) URL 或相对路径）。"
                    ],
                    "server_name": [
                        "type": "string",
                        "description": "可选：来源 MCP 服务名称（传入相对路径或存在多个同源服务时建议填写）。"
                    ],
                    "save_to_workspace": [
                        "type": "boolean",
                        "description": "可选：是否强制保存为当前对话本地工作区文件（默认 false；超过自动阈值的文本与二进制文件始终会自动保存）。"
                    ]
                ],
                "required": ["url"]
            ]
        ]
    ]

    static func isProxyCall(name: String) -> Bool {
        name == callToolName
    }

    static func parseProxyCallArguments(_ argumentsJSON: String) -> (toolName: String, argumentsJSON: String) {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "{}")
        }
        let toolName = ((obj["name"] as? String) ?? (obj["tool_name"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let argsDict = obj["arguments"] as? [String: Any],
           let encoded = try? JSONSerialization.data(withJSONObject: argsDict, options: [.sortedKeys]),
           let json = String(data: encoded, encoding: .utf8) {
            return (toolName, json)
        }
        if let argsStr = obj["arguments"] as? String {
            let trimmed = argsStr.trimmingCharacters(in: .whitespacesAndNewlines)
            return (toolName, trimmed.isEmpty ? "{}" : trimmed)
        }
        return (toolName, "{}")
    }

    static func isResourceReadCall(name: String) -> Bool {
        name == resourceReadName
    }

    static func isDownloadFetchCall(name: String) -> Bool {
        name == downloadFetchName
    }

    static func parseDownloadFetchArguments(_ argumentsJSON: String) -> (url: String, serverName: String, saveToWorkspace: Bool) {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "", false)
        }
        let url = (obj["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let serverName = (obj["server_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let saveToWorkspace = (obj["save_to_workspace"] as? Bool) ?? false
        return (url, serverName, saveToWorkspace)
    }

    static func parseResourceReadArguments(_ argumentsJSON: String) -> (serverName: String, uri: String) {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "")
        }
        let serverName = (obj["server_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let uri = (obj["uri"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (serverName, uri)
    }

    static func resourceCatalogNotice(for servers: [MCPServer]) -> String? {
        let enabledWithResources = servers.filter { $0.isEnabled && !$0.resources.isEmpty }
        guard !enabledWithResources.isEmpty else { return nil }
        var lines: [String] = []
        for server in enabledWithResources {
            let preview = server.resources.prefix(12).map { res in
                let desc = (res.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return desc.isEmpty ? "`\(res.uri)` (\(res.name))" : "`\(res.uri)` (\(res.name): \(String(desc.prefix(40))))"
            }
            lines.append("- \(server.name): " + preview.joined(separator: ", "))
        }
        return """
        [可用 MCP 资源目录]
        可通过 `\(resourceReadName)(server_name=..., uri=...)` 读取以下只读资源：
        \(lines.joined(separator: "\n"))
        """
    }

    static let definition: [String: Any] = [
        "type": "function",
        "function": [
            "name": functionName,
            "description": "当用户请求需要访问或修改已启用 MCP 服务中的实时数据时，调用此工具搜索并加载相关工具的完整参数定义。普通知识问答、闲聊和纯文本处理不要调用。使用简短英文关键词或工具目录中的工具名，包含服务、动作和目标对象。",
            "parameters": [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "简短英文搜索词或工具目录中的工具名，例如 GitHub create issue 或 list_dns_records。"
                    ]
                ],
                "required": ["query"]
            ]
        ]
    ]

    static func shouldUseDiscovery(tools: [PreparedMCPTool], inputBudgetTokens: Int) -> Bool {
        guard !tools.isEmpty else { return false }
        if tools.count > directToolsThreshold {
            return true
        }
        let totalSchemaTokens = tools.reduce(0) { $0 + $1.estimatedSchemaTokens }
        let threshold = min(directSchemaTokenBudget, max(2_000, inputBudgetTokens / 4))
        return totalSchemaTokens > threshold
    }

    static func catalogNotice(for tools: [PreparedMCPTool]) -> String? {
        guard !tools.isEmpty else { return nil }
        var serverOrder: [String] = []
        var groupedNames: [String: [String]] = [:]

        for tool in tools {
            if groupedNames[tool.serverName] == nil {
                serverOrder.append(tool.serverName)
                groupedNames[tool.serverName] = []
            }
            groupedNames[tool.serverName]?.append(tool.name)
        }

        let lines = serverOrder.compactMap { serverName -> String? in
            guard let names = groupedNames[serverName], !names.isEmpty else { return nil }
            return "- \(serverName) (\(names.count)): \(names.joined(separator: ", "))"
        }

        return """
        [已启用 MCP 服务与工具目录]
        以下列出当前已连接的 MCP 服务及所有可用工具名（包含读取、查询、创建、修改、删除等操作），采用静态代理调用以保护前缀缓存：
        \(lines.joined(separator: "\n"))
        工具使用准则：
        1. 需要访问或操作外部系统/实时数据时，先调用 \(functionName) 传入简短英文关键词或工具名查看完整参数定义，然后通过 \(callToolName)(name=..., arguments={...}) 直接调用；
        2. 普通知识问答或闲聊不要调用 \(functionName)，直接回答；本地文件请直接使用 workspace_* 工具；
        3. 若目录中包含写入、修改或删除类工具，即表示你具备对应操作能力，请先检索参数定义再调用，切勿在未检索工具前回复“没有权限”。
        """
    }

    static func isDiscoveryCall(name: String) -> Bool {
        name == functionName
    }

    static func query(from arguments: String) -> String {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = object["query"] as? String else {
            return ""
        }
        return String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
    }

    static func selectTools(
        query: String,
        allTools: [PreparedMCPTool],
        existingTools: [[String: Any]]
    ) -> (selected: [[String: Any]], newlyLoaded: [PreparedMCPTool]) {
        let queryTerms = terms(in: query)
        guard !queryTerms.isEmpty, !allTools.isEmpty else {
            return (existingTools, [])
        }

        var selected: [[String: Any]] = []
        var selectedNames = Set<String>()
        for tool in existingTools {
            guard let name = (tool["function"] as? [String: Any])?["name"] as? String,
                  selectedNames.insert(name).inserted else { continue }
            selected.append(tool)
        }

        let rankedTools = allTools.enumerated().compactMap { index, tool -> (Int, Int, PreparedMCPTool)? in
            let score = relevanceScore(query: query, queryTerms: queryTerms, tool: tool)
            guard score > 0 else { return nil }
            return (score, index, tool)
        }.sorted {
            if $0.0 == $1.0 {
                return $0.1 < $1.1
            }
            return $0.0 > $1.0
        }

        var newlyLoaded: [PreparedMCPTool] = []
        for (_, _, tool) in rankedTools {
            if selected.count >= maxSelectedTools || newlyLoaded.count >= maxNewToolsPerSearch {
                break
            }
            guard selectedNames.insert(tool.name).inserted else { continue }
            selected.append(tool.definition)
            newlyLoaded.append(tool)
        }

        // 仅在超过上限且刚加载了新工具时才淘汰最早条目，避免频繁变动工具列表破坏 KV Cache
        if selected.count > maxSelectedTools {
            selected = Array(selected.suffix(maxSelectedTools))
        }

        return (selected, newlyLoaded)
    }

    static func schemaResult(
        query: String,
        newlyLoaded: [PreparedMCPTool],
        selectedTools: [[String: Any]],
        allTools: [PreparedMCPTool]
    ) -> String {
        if newlyLoaded.isEmpty {
            let loadedNames = selectedTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            if loadedNames.isEmpty {
                return "没有找到与「\(query)」匹配的已启用 MCP 工具。请参考系统提示词中的工具目录，使用更具体的英文工具名、服务名或动作词重新搜索；不要猜测或调用未提供的工具。"
            }
            return "未发现新的匹配工具。此前已检索过的工具可直接通过 \(callToolName) 调用：\(loadedNames.joined(separator: ", "))。如需其他工具，请参考系统提示词中的工具目录换用更具体的英文关键词再次搜索。"
        }

        var blocks: [String] = []
        for tool in newlyLoaded {
            let fn = (tool.definition["function"] as? [String: Any]) ?? [:]
            let desc = (fn["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let params = fn["parameters"] ?? ["type": "object", "properties": [String: Any]()]
            let schemaJSON: String
            if JSONSerialization.isValidJSONObject(params),
               let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                schemaJSON = text
            } else {
                schemaJSON = "{}"
            }
            blocks.append("""
            ### \(tool.name)（服务：\(tool.serverName)）
            说明：\(desc.isEmpty ? "无" : desc)
            参数 Schema：\(schemaJSON)
            """)
        }

        let loadedSet = Set(selectedTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        let matchedServerIds = Set(newlyLoaded.map(\.serverId))
        let siblingNames = allTools
            .filter { matchedServerIds.contains($0.serverId) && !loadedSet.contains($0.name) }
            .prefix(12)
            .map(\.name)

        var message = "已找到 \(newlyLoaded.count) 个匹配工具。请直接使用 `\(callToolName)(name=\"工具名\", arguments={...})` 调用（无需等待下一轮工具列表刷新）：\n\n"
            + blocks.joined(separator: "\n\n")
        if !siblingNames.isEmpty {
            message += "\n\n同服务其他未检索工具示例：\(siblingNames.joined(separator: ", "))。"
        }
        return message
    }

    static func result(
        query: String,
        newlyLoaded: [PreparedMCPTool],
        selectedTools: [[String: Any]],
        allTools: [PreparedMCPTool]
    ) -> String {
        if newlyLoaded.isEmpty {
            let loadedNames = selectedTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            if loadedNames.isEmpty {
                return "没有找到与「\(query)」匹配的已启用 MCP 工具。请参考系统提示词中的工具目录，使用更具体的英文工具名、服务名或动作词重新搜索；不要猜测或调用未提供的工具。"
            }
            return "未发现新的匹配工具。当前已加载工具可直接使用：\(loadedNames.joined(separator: ", "))。如需其他工具，请参考系统提示词中的工具目录换用更具体的英文关键词再次搜索。"
        }

        let newNames = newlyLoaded.map(\.name)
        let loadedSet = Set(selectedTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        let matchedServerIds = Set(newlyLoaded.map(\.serverId))
        let siblingNames = allTools
            .filter { matchedServerIds.contains($0.serverId) && !loadedSet.contains($0.name) }
            .prefix(12)
            .map(\.name)

        var message = "已加载 \(newNames.count) 个相关工具的完整参数定义（已直接出现在本轮可用工具列表中，可直接调用）：\(newNames.joined(separator: ", "))。"
        if !siblingNames.isEmpty {
            message += "\n同服务其他未加载工具示例：\(siblingNames.joined(separator: ", "))。若需其中工具（如修改/写入/删除操作），请再用精确工具名或关键词搜索。"
        }
        return message
    }

    private static func relevanceScore(query: String, queryTerms: Set<String>, tool: PreparedMCPTool) -> Int {
        let lowerQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = tool.name.lowercased()
        let lowerOriginal = tool.originalName.lowercased()
        let schema = (tool.definition["function"] as? [String: Any])?["parameters"] as? [String: Any] ?? [:]
        let schemaText: String
        if let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]) {
            schemaText = String(data: data, encoding: .utf8) ?? ""
        } else {
            schemaText = ""
        }

        let nameTerms = terms(in: "\(tool.serverName) \(tool.originalName) \(tool.name)")
        let descriptionTerms = terms(in: tool.description)
        let schemaTerms = terms(in: schemaText)

        let nameMatches = queryTerms.intersection(nameTerms).count
        let descriptionMatches = queryTerms.intersection(descriptionTerms).count
        let schemaMatches = queryTerms.intersection(schemaTerms).count
        var score = nameMatches * 8 + descriptionMatches * 4 + schemaMatches

        if !lowerQuery.isEmpty {
            if lowerName == lowerQuery || lowerOriginal == lowerQuery {
                score += 40
            } else if lowerName.contains(lowerQuery) || lowerOriginal.contains(lowerQuery) {
                score += 20
            }
            let normalizedQuery = queryTerms.sorted().joined(separator: " ")
            let normalizedName = lowerOriginal.replacingOccurrences(of: "_", with: " ")
            if !normalizedQuery.isEmpty && normalizedName.contains(normalizedQuery) {
                score += 12
            }
        }
        return score
    }

    private static let bilingualSynonyms: [(cn: String, en: [String])] = [
        ("搜索", ["search", "query", "find", "lookup"]),
        ("查询", ["query", "search", "get", "list", "fetch"]),
        ("检索", ["search", "query", "retrieve"]),
        ("读取", ["read", "get", "fetch", "cat", "view"]),
        ("查看", ["get", "view", "read", "show", "inspect"]),
        ("列表", ["list", "ls", "index"]),
        ("列出", ["list", "ls"]),
        ("创建", ["create", "new", "add", "insert", "post"]),
        ("新建", ["create", "new", "add"]),
        ("修改", ["update", "edit", "patch", "modify", "set"]),
        ("编辑", ["edit", "update", "patch", "modify"]),
        ("删除", ["delete", "remove", "drop", "unlink"]),
        ("移除", ["remove", "delete"]),
        ("文件", ["file", "path", "document", "dir", "folder"]),
        ("目录", ["dir", "directory", "folder", "tree", "list"]),
        ("网页", ["web", "page", "url", "http", "html", "browser", "navigate"]),
        ("浏览器", ["browser", "playwright", "page", "click", "navigate"]),
        ("截图", ["screenshot", "snapshot", "capture", "image"]),
        ("图片", ["image", "photo", "screenshot", "picture"]),
        ("数据库", ["database", "db", "sql", "sqlite", "postgres", "mysql", "table"]),
        ("邮件", ["mail", "email", "inbox", "message", "send"]),
        ("日历", ["calendar", "event", "schedule", "meeting"]),
        ("任务", ["task", "todo", "issue", "ticket", "job"]),
        ("问题", ["issue", "bug", "ticket", "question"]),
        ("提交", ["commit", "push", "submit", "pr", "pull"]),
        ("仓库", ["repo", "repository", "git", "branch"]),
        ("代码", ["code", "source", "diff", "symbol", "grep"]),
        ("天气", ["weather", "forecast"]),
        ("执行", ["run", "exec", "execute", "eval", "shell"]),
        ("下载", ["download", "fetch", "get"]),
        ("上传", ["upload", "put", "post"])
    ]

    private static func terms(in text: String) -> Set<String> {
        let ignored: Set<String> = [
            "a", "an", "the", "and", "or", "for", "with", "from", "into", "using", "use",
            "tool", "tools", "mcp", "please", "find", "search", "available", "related", "relevant",
            "that", "this", "which", "what", "when", "where", "how", "can", "could", "would"
        ]
        let separatedCamelCase = text
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([A-Z])([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
        let parts = separatedCamelCase.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        var collected = Set(parts.filter { $0.count > 1 && !ignored.contains($0) })

        let lowerRaw = text.lowercased()
        for pair in bilingualSynonyms where lowerRaw.contains(pair.cn) {
            for kw in pair.en {
                collected.insert(kw)
            }
        }
        return collected
    }
}
