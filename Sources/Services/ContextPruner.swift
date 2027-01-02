import Foundation

struct ContextPruningResult {
    var messages: [ChatMessage]
    var didPrune: Bool
    var estimatedInputTokens: Int
    var systemAndToolsTokens: Int
    var toolSchemaTokens: Int
    var inputBudgetTokens: Int
    var fitsBudget: Bool
}

struct ContextEstimateBreakdown: Equatable {
    var totalTokens: Int
    var systemAndToolsTokens: Int
    var historyTokens: Int
    var draftTokens: Int
    var toolSchemaTokens: Int
    var inputBudgetTokens: Int
    var contextWindowTokens: Int
    var didPrune: Bool
    var fitsBudget: Bool
}

enum ContextPruner {
    static let contextNotice = "本次请求因上下文预算省略了较早消息或已完成的工具调用及结果；完整聊天记录仍保留在本地。"
    private static let consumedToolResultNotice = "[该工具结果已被后续回答处理；因上下文压力，仅保留首尾片段。]"
    private static let toolTruncationNotice = "[工具结果因上下文预算截短；完整结果仍保留在本地聊天记录中。]"
    private static let messageTruncationNotice = "[消息内容因上下文预算截短；完整内容仍保留在本地聊天记录中。]"
    private struct LargeTextTokenEntry {
        let source: String
        let tokens: Int
    }
    private static let messageTokenCacheLock = NSLock()
    private static var messageTokenCache: [String: Int] = [:]
    private static let largeTextTokenCacheLock = NSLock()
    private static var largeTextTokenCache: [String: LargeTextTokenEntry] = [:]

    private enum TextField {
        case content
        case attachmentText(Int)
    }

    private struct ToolCallGroup {
        var messageId: String
        var callIDs: Set<String>
    }

    static func effectiveContextLimit(for settings: OpenAISettings) -> Int {
        max(4_096, settings.contextWindowTokens)
    }

    static func outputReserveTokens(for contextWindowTokens: Int) -> Int {
        let limit = max(4_096, contextWindowTokens)
        return max(512, min(limit / 10, 8_192))
    }

    static func inputBudgetTokens(for contextWindowTokens: Int) -> Int {
        let limit = max(4_096, contextWindowTokens)
        return max(1, limit - outputReserveTokens(for: limit))
    }

    static func prepare(
        settings: OpenAISettings,
        messages: [ChatMessage],
        tools: [[String: Any]]?,
        precomputedSchemaTokens: Int? = nil,
        extraSystemNotice: String? = nil
    ) -> ContextPruningResult {
        let schemaTokens = precomputedSchemaTokens ?? toolSchemaTokens(tools)
        let contextLimit = effectiveContextLimit(for: settings)
        let inputBudget = inputBudgetTokens(for: contextLimit)
        let extraNoticeTokens = (extraSystemNotice?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? estimatedTokenCount(extraSystemNotice ?? "") + 2
            : 0
        let baseInstructionTokens = estimatedTokenCount(settings.systemPrompt) + extraNoticeTokens + schemaTokens + 4
        var prepared = messages
        var didPrune = false

        // 仅在“已被后续编辑淘汰”或“完全同参数重复读取”时折叠本地读/搜结果，避免无谓改写旧消息打断 Prefix Cache；
        // 对外部大体积 MCP 工具输出做同参数覆盖去重与写后读失效，只保留最新一份大结果。
        foldStaleLocalWorkspaceResults(&prepared)
        foldSupersededExternalToolResults(&prepared)

        func totalTokens(_ items: [ChatMessage]) -> Int {
            baseInstructionTokens
                + estimatedMessageTokens(items)
                + (didPrune ? estimatedTokenCount(contextNotice) + 2 : 0)
        }
        if Double(totalTokens(prepared)) >= Double(inputBudget) * 0.8 {
            didPrune = maskConsumedToolResults(&prepared, inputBudget: inputBudget)
        }

        if totalTokens(prepared) > inputBudget {
            let groups = turnRanges(in: prepared).flatMap { turn in
                toolCallGroups(in: turn, messages: prepared)
            }
            for group in groups.dropLast() {
                guard totalTokens(prepared) > inputBudget else { break }
                let resultIDs = Set(prepared.compactMap { message in
                    message.role == .tool ? message.toolCallId : nil
                })
                guard group.callIDs.isSubset(of: resultIDs) else { continue }
                didPrune = true
                if let index = prepared.firstIndex(where: { $0.id == group.messageId }) {
                    if prepared[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        prepared.remove(at: index)
                    } else {
                        prepared[index].toolCalls = nil
                    }
                }
                prepared.removeAll { message in
                    message.role == .tool && group.callIDs.contains(message.toolCallId ?? "")
                }
            }
        }

        while totalTokens(prepared) > inputBudget {
            let turns = turnRanges(in: prepared)
            guard turns.count > 1, let oldestTurn = turns.first else { break }
            prepared.removeSubrange(oldestTurn)
            didPrune = true
        }

        if totalTokens(prepared) > inputBudget {
            for index in prepared.indices where prepared[index].role == .tool {
                guard totalTokens(prepared) > inputBudget else { break }
                let original = prepared[index].content
                guard !original.isEmpty else { continue }
                didPrune = true
                prepared[index].content = bestFittingText(
                    original,
                    notice: toolTruncationNotice,
                    messages: prepared,
                    messageIndex: index,
                    field: .content,
                    inputBudget: inputBudget,
                    totalTokens: totalTokens
                )
            }
        }

        if totalTokens(prepared) > inputBudget {
            let currentTurn = turnRanges(in: prepared).last ?? (0..<prepared.count)
            for index in currentTurn where prepared[index].role == .assistant {
                guard totalTokens(prepared) > inputBudget else { break }
                let original = prepared[index].content
                guard !original.isEmpty else { continue }
                didPrune = true
                prepared[index].content = bestFittingText(
                    original,
                    notice: messageTruncationNotice,
                    messages: prepared,
                    messageIndex: index,
                    field: .content,
                    inputBudget: inputBudget,
                    totalTokens: totalTokens
                )
            }

            for index in currentTurn where prepared[index].role == .user {
                guard totalTokens(prepared) > inputBudget else { break }
                let attachmentIndices = (prepared[index].attachments ?? []).indices
                for attachmentIndex in attachmentIndices {
                    guard totalTokens(prepared) > inputBudget else { break }
                    guard let original = prepared[index].attachments?[attachmentIndex].textContent,
                          !original.isEmpty else { continue }
                    didPrune = true
                    let replacement = bestFittingText(
                        original,
                        notice: messageTruncationNotice,
                        messages: prepared,
                        messageIndex: index,
                        field: .attachmentText(attachmentIndex),
                        inputBudget: inputBudget,
                        totalTokens: totalTokens
                    )
                    var attachments = prepared[index].attachments ?? []
                    attachments[attachmentIndex].textContent = replacement
                    prepared[index].attachments = attachments
                }

                guard totalTokens(prepared) > inputBudget else { continue }
                let original = prepared[index].content
                guard !original.isEmpty else { continue }
                didPrune = true
                prepared[index].content = bestFittingText(
                    original,
                    notice: messageTruncationNotice,
                    messages: prepared,
                    messageIndex: index,
                    field: .content,
                    inputBudget: inputBudget,
                    totalTokens: totalTokens
                )
            }
        }

        let estimatedTokens = totalTokens(prepared)
        let systemTokens = baseInstructionTokens + (didPrune ? estimatedTokenCount(contextNotice) + 2 : 0)
        return ContextPruningResult(
            messages: prepared,
            didPrune: didPrune,
            estimatedInputTokens: estimatedTokens,
            systemAndToolsTokens: systemTokens,
            toolSchemaTokens: schemaTokens,
            inputBudgetTokens: inputBudget,
            fitsBudget: estimatedTokens <= inputBudget
        )
    }

    private static func maskConsumedToolResults(_ messages: inout [ChatMessage], inputBudget: Int) -> Bool {
        var hasSubstantiveAssistantTextAfter = false
        var didMask = false
        // 保护近期活跃工具输出窗口（借鉴 OpenCode PRUNE_PROTECT 并按上下文预算缩放），优先压缩更早的历史输出以兼顾工作记忆与前缀缓存
        let protectedTailTokens = min(40_000, max(8_000, inputBudget / 12))
        var recentToolTokens = 0

        for index in messages.indices.reversed() {
            let message = messages[index]
            if message.role == .tool {
                let msgTokens = estimatedTokens(for: message)
                if recentToolTokens < protectedTailTokens {
                    recentToolTokens += msgTokens
                } else if hasSubstantiveAssistantTextAfter, message.content.count > 1_200 {
                    let compacted = String(message.content.prefix(220))
                        + "\n…\n"
                        + String(message.content.suffix(120))
                        + "\n"
                        + consumedToolResultNotice
                    if compacted.count < message.content.count {
                        messages[index].content = compacted
                        didMask = true
                    }
                }
            }

            if message.role == .assistant,
               !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasSubstantiveAssistantTextAfter = true
            }
        }

        return didMask
    }

    private static func foldStaleLocalWorkspaceResults(_ messages: inout [ChatMessage]) {
        guard !messages.isEmpty else { return }

        struct CallMeta {
            let name: String
            let path: String?
            let dedupKey: String?
        }

        func parsedArgs(_ raw: String) -> [String: Any] {
            guard let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return [:]
            }
            return obj
        }

        func normalizedPath(from args: [String: Any]) -> String? {
            guard let raw = args["path"] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return (try? LocalWorkspaceManager.normalizeRelativePath(trimmed)) ?? trimmed
        }

        func intArg(_ raw: Any?) -> Int? {
            if let v = raw as? Int { return v }
            if let n = raw as? NSNumber { return n.intValue }
            if let s = raw as? String, let v = Int(s) { return v }
            return nil
        }

        func firstLineHeader(of content: String) -> String {
            let firstLine = content
                .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let range = firstLine.range(of: " — 后续还有") {
                return String(firstLine[..<range.lowerBound])
            }
            return firstLine
        }

        var callMetaById: [String: CallMeta] = [:]
        for message in messages where message.role == .assistant {
            for call in message.toolCalls ?? [] {
                let name = call.name
                guard name == LocalWorkspaceTools.readFileName
                    || name == LocalWorkspaceTools.searchFilesName
                    || name == LocalWorkspaceTools.editFileName
                    || name == LocalWorkspaceTools.writeFileName else {
                    continue
                }
                let args = parsedArgs(call.arguments)
                let path = normalizedPath(from: args)
                let dedupKey: String?
                if name == LocalWorkspaceTools.readFileName, let path {
                    let s = intArg(args["start_line"]).map(String.init) ?? "default"
                    let e = intArg(args["end_line"]).map(String.init) ?? "default"
                    dedupKey = "read::\(path)::\(s)::\(e)"
                } else if name == LocalWorkspaceTools.searchFilesName {
                    let q = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let p = path ?? "*"
                    dedupKey = "search::\(p)::\(q)"
                } else {
                    dedupKey = nil
                }
                callMetaById[call.id] = CallMeta(name: name, path: path, dedupKey: dedupKey)
            }
        }

        guard !callMetaById.isEmpty else { return }

        // 记录每个文件最后一次成功修改/覆写的消息位置，用于淘汰此前的旧读取结果
        var lastModifiedIndexByPath: [String: Int] = [:]
        for idx in messages.indices where messages[idx].role == .tool {
            guard let callId = messages[idx].toolCallId,
                  let meta = callMetaById[callId],
                  (meta.name == LocalWorkspaceTools.editFileName || meta.name == LocalWorkspaceTools.writeFileName),
                  let path = meta.path,
                  !messages[idx].content.hasPrefix("Error:") else {
                continue
            }
            lastModifiedIndexByPath[path] = idx
        }

        var latestIndexByDedupKey: [String: Int] = [:]
        var staleEditedIndices: Set<Int> = []
        let minLocalFoldChars = 1_200

        for idx in messages.indices where messages[idx].role == .tool {
            let content = messages[idx].content
            guard !Self.isToolErrorOutput(content),
                  let callId = messages[idx].toolCallId,
                  let meta = callMetaById[callId],
                  (meta.name == LocalWorkspaceTools.readFileName || meta.name == LocalWorkspaceTools.searchFilesName) else {
                continue
            }

            if let path = meta.path,
               let modIdx = lastModifiedIndexByPath[path],
               idx < modIdx {
                staleEditedIndices.insert(idx)
                continue
            }

            if let key = meta.dedupKey {
                latestIndexByDedupKey[key] = idx
            }
        }

        for idx in messages.indices where messages[idx].role == .tool {
            let content = messages[idx].content
            guard content.count >= minLocalFoldChars,
                  !Self.isToolErrorOutput(content),
                  let callId = messages[idx].toolCallId,
                  let meta = callMetaById[callId],
                  (meta.name == LocalWorkspaceTools.readFileName || meta.name == LocalWorkspaceTools.searchFilesName) else {
                continue
            }

            let isStaleAfterEdit = staleEditedIndices.contains(idx)
            let isDuplicate = meta.dedupKey.flatMap { latestIndexByDedupKey[$0] != idx } ?? false
            // 仅折叠“文件随后已被修改”或“后续被完全相同参数重新读取”的较大旧结果；
            // 未修改且未重复读取的内容保持原样，避免跨轮次改写历史打断 Prefix Cache 及引发模型反复重读循环。
            guard isStaleAfterEdit || isDuplicate else {
                continue
            }

            let header = firstLineHeader(of: content)
            let label = header.isEmpty ? (meta.path ?? meta.name) : header
            if isStaleAfterEdit {
                messages[idx].content = "[已折叠过时读取：\(label)（原 \(content.count) 字）— 该文件随后已被修改，如需最新内容请重新按需读取。]"
            } else {
                messages[idx].content = "[已折叠重复本地读取：\(label)（原 \(content.count) 字）— 已被后续相同调用的最新结果覆盖，仅保留最新一份。]"
            }
        }
    }

    private static func isToolErrorOutput(_ content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("Error:")
            || trimmed.hasPrefix("MCP 请求失败")
            || trimmed.hasPrefix("Encountered error")
    }

    /// 对外部大体积 MCP 工具输出（≥ 4,000 字）执行同参数重复覆盖去重与远端文件写后读失效：
    /// 小体积输出保持不动以保护服务端 Prefix Cache；大体积重复读取/已过时读取只保留最新单份。
    private static func foldSupersededExternalToolResults(_ messages: inout [ChatMessage]) {
        guard !messages.isEmpty else { return }

        let minExternalFoldChars = 4_000
        let builtInNames: Set<String> = [
            LocalWorkspaceTools.listFilesName,
            LocalWorkspaceTools.readFileName,
            LocalWorkspaceTools.searchFilesName,
            LocalWorkspaceTools.writeFileName,
            LocalWorkspaceTools.editFileName,
            LocalWorkspaceTools.deleteFileName,
            MCPToolDiscovery.functionName,
            MCPToolDiscovery.resourceReadName,
            SubtaskDelegationTools.delegateName,
            UserPromptTools.askUserName
        ]

        struct RemoteResourceRef {
            let baseKey: String
            let ref: String
        }

        struct ExternalCallMeta {
            let name: String
            let dedupKey: String
            let readResource: RemoteResourceRef?
            let readDisplayPath: String?
            let writeResources: [RemoteResourceRef]
        }

        func canonicalArgsJSON(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  JSONSerialization.isValidJSONObject(obj),
                  let sortedData = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let canonical = String(data: sortedData, encoding: .utf8) else {
                return trimmed
            }
            return canonical
        }

        func cleanRemotePath(_ raw: String?) -> String? {
            guard var p = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else {
                return nil
            }
            while p.hasPrefix("/") && p.count > 1 {
                p.removeFirst()
            }
            return p.isEmpty ? nil : p
        }

        func makeResourceRef(toolName: String, args: [String: Any], path: String) -> RemoteResourceRef {
            let owner = (args["owner"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let repo = (args["repo"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ref = ((args["branch"] as? String) ?? (args["ref"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !owner.isEmpty && !repo.isEmpty {
                return RemoteResourceRef(baseKey: "repo::\(owner)/\(repo)::\(path)", ref: ref)
            }
            let prefix = toolName.split(separator: "_", maxSplits: 1).first.map(String.init) ?? toolName
            return RemoteResourceRef(baseKey: "srv::\(prefix.lowercased())::\(path)", ref: ref)
        }

        func isRemoteReadTool(_ lowerName: String) -> Bool {
            lowerName.hasSuffix("get_file_contents")
                || lowerName.hasSuffix("read_file_lines")
                || lowerName.hasSuffix("read_file")
        }

        func isRemoteWriteTool(_ lowerName: String) -> Bool {
            lowerName.hasSuffix("edit_file")
                || lowerName.hasSuffix("create_or_update_file")
                || lowerName.hasSuffix("write_file")
                || lowerName.hasSuffix("delete_file")
                || lowerName.hasSuffix("push_files")
        }

        var metaByCallId: [String: ExternalCallMeta] = [:]
        for message in messages where message.role == .assistant {
            for call in message.toolCalls ?? [] {
                let name = call.name
                if builtInNames.contains(name) || TaskPlanTools.isTaskPlanTool(name) {
                    continue
                }
                let lower = name.lowercased()
                let canonical = canonicalArgsJSON(call.arguments)
                let dedupKey = "\(name)::\(canonical)"

                var parsedObj: [String: Any] = [:]
                if let data = call.arguments.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    parsedObj = dict
                }

                var readRef: RemoteResourceRef? = nil
                var readPath: String? = nil
                var writeRefs: [RemoteResourceRef] = []

                if isRemoteReadTool(lower), let path = cleanRemotePath(parsedObj["path"] as? String) {
                    readPath = path
                    readRef = makeResourceRef(toolName: name, args: parsedObj, path: path)
                } else if isRemoteWriteTool(lower) {
                    if let path = cleanRemotePath(parsedObj["path"] as? String) {
                        writeRefs.append(makeResourceRef(toolName: name, args: parsedObj, path: path))
                    }
                    if let files = parsedObj["files"] as? [[String: Any]] {
                        for file in files {
                            if let fPath = cleanRemotePath(file["path"] as? String) {
                                writeRefs.append(makeResourceRef(toolName: name, args: parsedObj, path: fPath))
                            }
                        }
                    }
                }

                metaByCallId[call.id] = ExternalCallMeta(
                    name: name,
                    dedupKey: dedupKey,
                    readResource: readRef,
                    readDisplayPath: readPath,
                    writeResources: writeRefs
                )
            }
        }

        guard !metaByCallId.isEmpty else { return }

        var latestSuccessIndexByDedupKey: [String: Int] = [:]
        var writeEventsByBaseKey: [String: [(index: Int, ref: String)]] = [:]

        for idx in messages.indices where messages[idx].role == .tool {
            let content = messages[idx].content
            guard !Self.isToolErrorOutput(content),
                  let callId = messages[idx].toolCallId,
                  let meta = metaByCallId[callId] else {
                continue
            }
            latestSuccessIndexByDedupKey[meta.dedupKey] = idx
            for wRef in meta.writeResources {
                writeEventsByBaseKey[wRef.baseKey, default: []].append((index: idx, ref: wRef.ref))
            }
        }

        for idx in messages.indices where messages[idx].role == .tool {
            let content = messages[idx].content
            guard content.count >= minExternalFoldChars,
                  !Self.isToolErrorOutput(content),
                  let callId = messages[idx].toolCallId,
                  let meta = metaByCallId[callId] else {
                continue
            }

            let isStaleAfterRemoteWrite: Bool = {
                guard let rRef = meta.readResource,
                      let writes = writeEventsByBaseKey[rRef.baseKey] else {
                    return false
                }
                return writes.contains { w in
                    idx < w.index && (rRef.ref.isEmpty || w.ref.isEmpty || rRef.ref == w.ref)
                }
            }()

            let isSupersededDuplicate: Bool = {
                guard let latestIdx = latestSuccessIndexByDedupKey[meta.dedupKey] else {
                    return false
                }
                return idx < latestIdx
            }()

            guard isStaleAfterRemoteWrite || isSupersededDuplicate else {
                continue
            }

            if isStaleAfterRemoteWrite {
                let label = meta.readDisplayPath ?? meta.name
                messages[idx].content = "[已折叠过时远端文件读取：\(label)（原 \(content.count) 字）— 该文件随后已被修改，如需最新内容请重新读取。]"
            } else {
                messages[idx].content = "[已折叠重复工具输出：\(meta.name)（原 \(content.count) 字）— 已被后续相同参数调用的最新结果覆盖，仅保留最新一份。]"
            }
        }
    }

    private static func toolCallGroups(in range: Range<Int>, messages: [ChatMessage]) -> [ToolCallGroup] {
        range.compactMap { index in
            let message = messages[index]
            guard message.role == .assistant,
                  let calls = message.toolCalls,
                  !calls.isEmpty else { return nil }
            return ToolCallGroup(messageId: message.id, callIDs: Set(calls.map(\.id)))
        }
    }

    static func estimateContext(
        settings: OpenAISettings,
        messages: [ChatMessage],
        draftText: String = "",
        draftAttachments: [ChatAttachment] = [],
        precomputedSchemaTokens: Int = 0,
        extraSystemNotice: String? = nil
    ) -> ContextEstimateBreakdown {
        let contextLimit = effectiveContextLimit(for: settings)
        let trimmedDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedDraft.isEmpty || !draftAttachments.isEmpty

        var allMessages = messages
        if hasDraft {
            allMessages.append(
                ChatMessage(
                    id: "__openmcp_draft__",
                    role: .user,
                    content: trimmedDraft,
                    attachments: draftAttachments.isEmpty ? nil : draftAttachments
                )
            )
        }

        let plan = prepare(
            settings: settings,
            messages: allMessages,
            tools: nil,
            precomputedSchemaTokens: precomputedSchemaTokens,
            extraSystemNotice: extraSystemNotice
        )

        let extraNoticeTokens = (extraSystemNotice?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? estimatedTokenCount(extraSystemNotice ?? "") + 2
            : 0
        let pruneNoticeTokens = plan.didPrune ? estimatedTokenCount(contextNotice) + 2 : 0
        let systemAndToolsTokens = estimatedTokenCount(settings.systemPrompt)
            + extraNoticeTokens
            + precomputedSchemaTokens
            + pruneNoticeTokens
            + 4
        let draftTokens: Int
        if hasDraft, let draftInPlan = plan.messages.last(where: { $0.id == "__openmcp_draft__" }) {
            draftTokens = estimatedTokens(for: draftInPlan)
        } else {
            draftTokens = 0
        }
        let historyTokens = max(0, plan.estimatedInputTokens - systemAndToolsTokens - draftTokens)

        return ContextEstimateBreakdown(
            totalTokens: plan.estimatedInputTokens,
            systemAndToolsTokens: systemAndToolsTokens,
            historyTokens: historyTokens,
            draftTokens: draftTokens,
            toolSchemaTokens: precomputedSchemaTokens,
            inputBudgetTokens: plan.inputBudgetTokens,
            contextWindowTokens: contextLimit,
            didPrune: plan.didPrune,
            fitsBudget: plan.fitsBudget
        )
    }

    static func toolSchemaTokens(_ tools: [[String: Any]]?) -> Int {
        guard let tools, !tools.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys]),
              let serialized = String(data: data, encoding: .utf8) else { return 0 }
        return estimatedTokenCount(serialized)
    }

    static func estimatedTokens(for message: ChatMessage) -> Int {
        let key = messageTokenCacheKey(for: message)
        messageTokenCacheLock.lock()
        if let cached = messageTokenCache[key] {
            messageTokenCacheLock.unlock()
            return cached
        }
        messageTokenCacheLock.unlock()

        var messageTokens = estimatedTokenCount(serializedText(for: message)) + 4
        messageTokens += estimatedTokenCount(message.toolCallId ?? "")
        if message.role == .user {
            messageTokens += (message.attachments ?? []).reduce(0) { count, attachment in
                count + (attachment.hasImagePayload ? 1_536 : 0)
            }
        }
        for call in message.toolCalls ?? [] {
            messageTokens += 8 + estimatedTokenCount(call.name) + estimatedTokenCount(call.arguments)
        }

        messageTokenCacheLock.lock()
        if messageTokenCache.count > 4_000 {
            messageTokenCache.removeAll(keepingCapacity: true)
        }
        messageTokenCache[key] = messageTokens
        messageTokenCacheLock.unlock()
        return messageTokens
    }

    private static func messageTokenCacheKey(for message: ChatMessage) -> String {
        var hasher = Hasher()
        hasher.combine(message.id)
        hasher.combine(message.role)
        hasher.combine(message.content.utf8.count)
        hasher.combine(message.content)
        hasher.combine(message.toolCallId)
        if let attachments = message.attachments {
            hasher.combine(attachments.count)
            for att in attachments {
                hasher.combine(att.id)
                hasher.combine(att.kind)
                hasher.combine(att.fileName)
                hasher.combine(att.workspacePath)
                if att.workspacePath != nil {
                    hasher.combine(att.metadataSummary)
                }
                hasher.combine(att.textContent?.utf8.count ?? 0)
                hasher.combine(att.textContent)
                hasher.combine(att.hasImagePayload)
                hasher.combine(att.localMediaFileName)
            }
        }
        if let calls = message.toolCalls {
            hasher.combine(calls.count)
            for call in calls {
                hasher.combine(call.id)
                hasher.combine(call.name)
                hasher.combine(call.arguments.utf8.count)
                hasher.combine(call.arguments)
            }
        }
        return "\(message.id)_\(hasher.finalize())"
    }

    static func estimatedMessageTokens(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) { total, message in
            total + estimatedTokens(for: message)
        }
    }

    private static func serializedText(for message: ChatMessage) -> String {
        var combinedText = message.content
        for attachment in message.attachments ?? [] {
            switch attachment.kind {
            case .longText:
                if let text = attachment.textContent, !text.isEmpty {
                    combinedText = combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? text
                        : combinedText + "\n\n" + text
                }
            case .file:
                if let wp = attachment.workspacePath, !wp.isEmpty {
                    let block = ChatAttachment.workspaceReferencePrompt(path: wp, summary: attachment.metadataSummary)
                    combinedText = combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? block
                        : combinedText + "\n\n" + block
                } else if let text = attachment.textContent, !text.isEmpty {
                    let block = "--- 文件: \(attachment.fileName) ---\n\(text)\n--- 文件结束 ---"
                    combinedText = combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? block
                        : combinedText + "\n\n" + block
                }
            case .image:
                break
            }
        }
        return combinedText
    }

    static func estimatedTokenCount(_ text: String) -> Int {
        let byteCount = text.utf8.count
        let cacheKey: String?
        if byteCount >= 256 {
            let key = "\(byteCount)_\(text.hashValue)"
            largeTextTokenCacheLock.lock()
            if let cached = largeTextTokenCache[key], cached.source == text {
                largeTextTokenCacheLock.unlock()
                return cached.tokens
            }
            largeTextTokenCacheLock.unlock()
            cacheKey = key
        } else {
            cacheKey = nil
        }

        var tokens = 0
        var asciiWordRun = 0
        var punctRun = 0
        var nonASCIIRun = 0
        var indentRun = 0

        func flushWord() {
            if asciiWordRun > 0 {
                tokens += (asciiWordRun + 3) / 4
                asciiWordRun = 0
            }
        }

        func flushPunct() {
            if punctRun > 0 {
                tokens += (punctRun + 1) / 2
                punctRun = 0
            }
        }

        func flushNonASCII() {
            if nonASCIIRun > 0 {
                tokens += (nonASCIIRun * 4 + 4) / 5
                nonASCIIRun = 0
            }
        }

        func flushIndent() {
            if indentRun >= 4 {
                tokens += indentRun / 4
            }
            indentRun = 0
        }

        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value < 128 {
                flushNonASCII()
                let isWordCharacter = (value >= 48 && value <= 57)
                    || (value >= 65 && value <= 90)
                    || (value >= 97 && value <= 122)
                    || value == 95
                if isWordCharacter {
                    flushPunct()
                    flushIndent()
                    asciiWordRun += 1
                } else if value == 32 || value == 9 || value == 10 || value == 13 || value == 11 || value == 12 {
                    flushWord()
                    if value == 10 || value == 13 {
                        flushPunct()
                        flushIndent()
                    } else {
                        indentRun += 1
                    }
                } else {
                    flushWord()
                    flushIndent()
                    punctRun += 1
                }
            } else {
                flushWord()
                flushPunct()
                flushIndent()
                nonASCIIRun += 1
            }
        }

        flushWord()
        flushPunct()
        flushNonASCII()
        flushIndent()
        if let cacheKey {
            largeTextTokenCacheLock.lock()
            if largeTextTokenCache.count >= 32 {
                largeTextTokenCache.removeAll(keepingCapacity: true)
            }
            largeTextTokenCache[cacheKey] = LargeTextTokenEntry(source: text, tokens: tokens)
            largeTextTokenCacheLock.unlock()
        }
        return tokens
    }

    static func turnRanges(in messages: [ChatMessage]) -> [Range<Int>] {
        guard !messages.isEmpty else { return [] }
        var starts = messages.indices.filter { messages[$0].role == .user }
        if starts.isEmpty {
            return [0..<messages.count]
        }
        if starts[0] > 0 {
            starts.insert(0, at: 0)
        }
        return starts.indices.map { offset in
            let start = starts[offset]
            let end = offset + 1 < starts.count ? starts[offset + 1] : messages.count
            return start..<end
        }
    }

    struct CompactionPlan {
        let existingCheckpoint: CompactionCheckpoint?
        let newlyCompactedMessages: [ChatMessage]
        let compactedThroughMessageId: String
        let totalCompactedMessageCount: Int
        let keptTailCount: Int
    }

    static func effectiveMessages(
        from messages: [ChatMessage],
        checkpoint: CompactionCheckpoint?
    ) -> [ChatMessage] {
        guard let checkpoint,
              let cpIdx = messages.firstIndex(where: { $0.id == checkpoint.compactedThroughMessageId }) else {
            return messages
        }
        let summaryUser = ChatMessage(
            id: "compact_ctx_user_\(checkpoint.id)",
            role: .user,
            content: "【历史上下文压缩摘要（涵盖前 \(checkpoint.compactedMessageCount) 条原始消息）】请基于以下结构化交接摘要继续后续对话。"
        )
        let summaryAssistant = ChatMessage(
            id: "compact_ctx_asst_\(checkpoint.id)",
            role: .assistant,
            content: checkpoint.summaryContent
        )
        let tailStart = cpIdx + 1
        let tail = tailStart < messages.count ? Array(messages[tailStart...]) : []
        return [summaryUser, summaryAssistant] + tail
    }

    static func makeCompactionPlan(
        messages: [ChatMessage],
        checkpoint: CompactionCheckpoint?,
        inputBudgetTokens: Int
    ) -> CompactionPlan? {
        guard !messages.isEmpty else { return nil }
        let activeCheckpoint: CompactionCheckpoint?
        let activeStartIndex: Int
        if let cp = checkpoint,
           let cpIdx = messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }) {
            activeCheckpoint = cp
            activeStartIndex = cpIdx + 1
        } else {
            activeCheckpoint = nil
            activeStartIndex = 0
        }

        guard activeStartIndex < messages.count else { return nil }
        let deltaSlice = Array(messages[activeStartIndex...])
        let deltaTurns = turnRanges(in: deltaSlice)
        guard !deltaTurns.isEmpty else { return nil }

        let tailBudget = min(20_000, max(3_000, inputBudgetTokens / 5))
        let maxSingleTailBudget = max(4_000, inputBudgetTokens / 2)
        var splitOffsetInDelta = deltaSlice.count

        if deltaTurns.count >= 2 {
            var keptTokens = 0
            var keptTurnCount = 0
            for turnIdx in stride(from: deltaTurns.count - 1, through: 1, by: -1) {
                let range = deltaTurns[turnIdx]
                let sliceTokens = estimatedMessageTokens(Array(deltaSlice[range]))
                if keptTurnCount == 0 {
                    if sliceTokens <= maxSingleTailBudget {
                        keptTokens += sliceTokens
                        keptTurnCount += 1
                        splitOffsetInDelta = range.lowerBound
                    } else {
                        break
                    }
                } else if keptTurnCount < 3 && (keptTokens + sliceTokens) <= tailBudget {
                    keptTokens += sliceTokens
                    keptTurnCount += 1
                    splitOffsetInDelta = range.lowerBound
                } else {
                    break
                }
            }
        } else if activeCheckpoint == nil {
            // Single turn conversation without prior checkpoint: nothing safe to compact yet
            return nil
        }

        guard splitOffsetInDelta > 0 else { return nil }
        let newlyCompacted = Array(deltaSlice[0..<splitOffsetInDelta])
        let compactedEndGlobalIndex = activeStartIndex + splitOffsetInDelta - 1
        guard compactedEndGlobalIndex >= 0, compactedEndGlobalIndex < messages.count else { return nil }

        return CompactionPlan(
            existingCheckpoint: activeCheckpoint,
            newlyCompactedMessages: newlyCompacted,
            compactedThroughMessageId: messages[compactedEndGlobalIndex].id,
            totalCompactedMessageCount: compactedEndGlobalIndex + 1,
            keptTailCount: messages.count - (compactedEndGlobalIndex + 1)
        )
    }

    static func compactionTranscriptChunks(
        for messages: [ChatMessage],
        inputBudgetTokens: Int
    ) -> [String] {
        var toolNameByCallId: [String: String] = [:]
        for msg in messages {
            for call in msg.toolCalls ?? [] {
                toolNameByCallId[call.id] = call.name
            }
        }

        let safeChunkTokens = max(2_000, inputBudgetTokens - 2_400)
        let perMessageMaxTokens = max(1_000, safeChunkTokens / 2)
        let perToolCharLimit = max(1_200, min(6_000, safeChunkTokens / 3))
        var blocks: [String] = []
        blocks.reserveCapacity(messages.count)

        for msg in messages {
            var blockText = ""
            switch msg.role {
            case .user:
                var body = serializedText(for: msg).trimmingCharacters(in: .whitespacesAndNewlines)
                let imageNames = (msg.attachments ?? [])
                    .filter { $0.kind == .image }
                    .map(\.fileName)
                if !imageNames.isEmpty {
                    let imageLine = "[图片附件: \(imageNames.joined(separator: ", "))]"
                    body = body.isEmpty ? imageLine : "\(body)\n\(imageLine)"
                }
                if !body.isEmpty {
                    blockText = "[用户]\n\(body)"
                }

            case .assistant:
                var parts: [String] = []
                let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    parts.append(trimmed)
                }
                if let calls = msg.toolCalls, !calls.isEmpty {
                    let callLines = calls.map { call -> String in
                        let args = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                        let compactArgs = args.count > 400 ? String(args.prefix(400)) + "…" : args
                        return "- 调用工具 \(call.name): \(compactArgs)"
                    }
                    parts.append(callLines.joined(separator: "\n"))
                }
                if !parts.isEmpty {
                    blockText = "[助手]\n\(parts.joined(separator: "\n"))"
                }

            case .tool:
                let raw = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                let toolLabel = msg.toolCallId.flatMap { toolNameByCallId[$0] } ?? "tool"
                let condensed: String
                if raw.count > perToolCharLimit {
                    let head = perToolCharLimit * 2 / 3
                    let tail = perToolCharLimit - head
                    condensed = String(raw.prefix(head)) + "\n…[中间输出已省略]…\n" + String(raw.suffix(tail))
                } else {
                    condensed = raw
                }
                blockText = "[工具结果: \(toolLabel)]\n\(condensed)"

            case .system:
                let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    blockText = "[系统]\n\(trimmed)"
                }
            }

            guard !blockText.isEmpty else { continue }
            if estimatedTokenCount(blockText) > perMessageMaxTokens {
                let approxCharBudget = max(400, perMessageMaxTokens * 2)
                blockText = boundedText(blockText, retainedCharacters: approxCharBudget, notice: "[该单条内容过长，摘要时已保留首尾片段]")
            }
            blocks.append(blockText)
        }

        guard !blocks.isEmpty else { return [] }
        var chunks: [String] = []
        var currentBlocks: [String] = []
        var currentTokens = 0

        for block in blocks {
            let blockTokens = estimatedTokenCount(block) + 4
            if !currentBlocks.isEmpty && (currentTokens + blockTokens) > safeChunkTokens {
                chunks.append(currentBlocks.joined(separator: "\n\n"))
                currentBlocks = [block]
                currentTokens = blockTokens
            } else {
                currentBlocks.append(block)
                currentTokens += blockTokens
            }
        }
        if !currentBlocks.isEmpty {
            chunks.append(currentBlocks.joined(separator: "\n\n"))
        }
        return chunks
    }

    private static func bestFittingText(
        _ original: String,
        notice: String,
        messages: [ChatMessage],
        messageIndex: Int,
        field: TextField,
        inputBudget: Int,
        totalTokens: ([ChatMessage]) -> Int
    ) -> String {
        var low = 0
        var high = original.count
        var best = ""

        while low <= high {
            let retainedCharacters = (low + high) / 2
            let candidate = boundedText(original, retainedCharacters: retainedCharacters, notice: notice)
            let candidateMessages = replacingText(candidate, in: messages, messageIndex: messageIndex, field: field)
            if totalTokens(candidateMessages) <= inputBudget {
                best = candidate
                low = retainedCharacters + 1
            } else {
                high = retainedCharacters - 1
            }
        }

        return best
    }

    private static func boundedText(_ text: String, retainedCharacters: Int, notice: String) -> String {
        guard retainedCharacters < text.count else { return text }
        guard retainedCharacters > 0 else { return notice }
        let headCount = retainedCharacters * 2 / 3
        let tailCount = retainedCharacters - headCount
        return String(text.prefix(headCount))
            + "\n…\n"
            + String(text.suffix(tailCount))
            + "\n\n"
            + notice
    }

    private static func replacingText(
        _ text: String,
        in messages: [ChatMessage],
        messageIndex: Int,
        field: TextField
    ) -> [ChatMessage] {
        var replacement = messages
        switch field {
        case .content:
            replacement[messageIndex].content = text
        case .attachmentText(let attachmentIndex):
            guard var attachments = replacement[messageIndex].attachments,
                  attachments.indices.contains(attachmentIndex) else { return replacement }
            attachments[attachmentIndex].textContent = text
            replacement[messageIndex].attachments = attachments
        }
        return replacement
    }
}
