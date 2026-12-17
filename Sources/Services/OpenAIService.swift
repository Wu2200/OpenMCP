import Foundation

enum WebSearchStreamEvent: Equatable {
    case searching(query: String?)
    case completed(query: String?, sourceCount: Int)
}

class OpenAIService {
    static let shared = OpenAIService()

    private static let unsupportedSchemaKeywords: Set<String> = [
        "$schema", "$id", "$anchor", "$comment", "$defs", "definitions", "$ref",
        "$vocabulary", "$dynamicRef", "$dynamicAnchor",
        "additionalProperties", "patternProperties", "unevaluatedProperties", "propertyNames",
        "dependentSchemas", "dependentRequired", "dependencies",
        "if", "then", "else", "not",
        "examples", "default", "title", "readOnly", "writeOnly", "deprecated",
        "contentMediaType", "contentEncoding",
        "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
        "minContains", "maxContains", "contains", "uniqueItems", "pattern"
    ]

    func fetchModels(settings: OpenAISettings) async throws -> [String] {
        var base = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/") {
            base = String(base.dropLast())
        }
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        } else if base.hasSuffix("/responses") {
            base = String(base.dropLast("/responses".count))
        }
        let fullEndpoint = "\(base)/models"
        guard let url = URL(string: fullEndpoint) else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            req.setValue(key.hasPrefix("Bearer ") ? key : "Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let httpRes = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        guard (200...299).contains(httpRes.statusCode) else {
            let errString = String(data: data, encoding: .utf8) ?? ""
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                throw NSError(domain: "OpenAIService", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            throw NSError(domain: "OpenAIService", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: "获取模型失败 (\(httpRes.statusCode)): \(errString.prefix(200))"])
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "OpenAIService", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法解析模型列表数据"])
        }

        var modelIds: [String] = []
        if let dataArray = json["data"] as? [[String: Any]] {
            for item in dataArray {
                if let id = item["id"] as? String {
                    modelIds.append(id)
                }
            }
        } else if let modelsArray = json["models"] as? [[String: Any]] {
            for item in modelsArray {
                if let id = item["id"] as? String ?? item["name"] as? String {
                    modelIds.append(id)
                }
            }
        }

        return modelIds.sorted()
    }

    func streamChatCompletion(
        settings: OpenAISettings,
        messages: [ChatMessage],
        tools: [[String: Any]]? = nil,
        extraSystemNotice: String? = nil,
        conversationId: String? = nil,
        conversationTitle: String? = nil,
        turnId: String? = nil,
        turnPrompt: String? = nil,
        stepIndex: Int? = nil,
        onPartialUpdate: (@MainActor (String) -> Void)? = nil,
        onReasoningUpdate: (@MainActor (String) -> Void)? = nil,
        onContextTokenEvent: (@MainActor (ContextTokenEvent) -> Void)? = nil,
        onWebSearchEvent: (@MainActor (WebSearchStreamEvent) -> Void)? = nil
    ) async throws -> (content: String?, reasoning: String?, toolCalls: [ToolCallItem]?) {
        let startTime = CFAbsoluteTimeGetCurrent()
        var base = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/") {
            base = String(base.dropLast())
        }
        let webSearchConfig = settings.resolvedWebSearchConfig()
        let useResponsesAPI = base.hasSuffix("/responses") || (webSearchConfig?.mode == .responsesWebSearch)
        let fullEndpoint: String = {
            if useResponsesAPI {
                if base.hasSuffix("/responses") {
                    return base
                }
                if base.hasSuffix("/chat/completions") {
                    return String(base.dropLast("/chat/completions".count)) + "/responses"
                }
                return "\(base)/responses"
            } else {
                return base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
            }
        }()
        guard let url = URL(string: fullEndpoint) else {
            throw URLError(.badURL)
        }

        let contextPlan = ContextPruner.prepare(
            settings: settings,
            messages: messages,
            tools: tools,
            extraSystemNotice: extraSystemNotice
        )
        guard contextPlan.fitsBudget else {
            throw NSError(
                domain: "OpenAIService",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "当前请求的估算输入上下文为 \(contextPlan.estimatedInputTokens) tokens，超过预算 \(contextPlan.inputBudgetTokens) tokens。请减少启用工具、缩短系统提示词或调高上下文上限。"]
            )
        }
        await onContextTokenEvent?(
            .requestPrepared(
                estimatedInputTokens: contextPlan.estimatedInputTokens,
                systemAndToolsTokens: contextPlan.systemAndToolsTokens,
                toolSchemaTokens: contextPlan.toolSchemaTokens,
                inputBudgetTokens: contextPlan.inputBudgetTokens,
                contextWindowTokens: ContextPruner.effectiveContextLimit(for: settings),
                didPrune: contextPlan.didPrune
            )
        )
        let contextNoticeText = contextPlan.didPrune ? ContextPruner.contextNotice : nil
        let openAIMessages = buildOpenAIMessages(
            settings: settings,
            messages: contextPlan.messages,
            extraSystemNotice: extraSystemNotice,
            contextNotice: contextNoticeText
        )

        var payload: [String: Any]
        let webSearchSummary: String?
        if useResponsesAPI {
            let built = buildResponsesPayload(
                settings: settings,
                messages: contextPlan.messages,
                tools: tools,
                extraSystemNotice: extraSystemNotice,
                contextNotice: contextNoticeText,
                webSearchConfig: webSearchConfig
            )
            payload = built.payload
            webSearchSummary = built.webSearchSummary
        } else {
            payload = [
                "model": settings.modelName,
                "temperature": settings.temperature,
                "messages": openAIMessages,
                "stream": true
            ]
            if let tools = tools, !tools.isEmpty {
                payload["tools"] = tools
            }
            payload["stream_options"] = ["include_usage": true]
            webSearchSummary = applyWebSearchInjection(to: &payload, settings: settings)
        }

        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        let profileName = settings.activeProfile?.name ?? "默认配置"
        let toolCount = (payload["tools"] as? [[String: Any]])?.count ?? (tools?.count ?? 0)
        let effectiveModel = (payload["model"] as? String) ?? settings.modelName
        let stepPrefix = stepIndex.map { "第 \($0) 步 · " } ?? ""
        let webSearchLogLine = webSearchSummary.map { "\nWeb Search: \($0)" } ?? ""
        let requestHeaderDetails = "Endpoint: \(fullEndpoint)\nProfile: \(profileName)\nModel: \(effectiveModel)\nTemperature: \(settings.temperature)\nMessages Count: \(openAIMessages.count)\nTools Enabled: \(toolCount)\nEstimated Input Tokens: \(contextPlan.estimatedInputTokens) / \(contextPlan.inputBudgetTokens)\nEstimated Tool Schema Tokens: \(contextPlan.toolSchemaTokens)\nContext Pruned: \(contextPlan.didPrune ? "Yes" : "No")\(webSearchLogLine)\nPayload Bytes: \(payloadData.count)"

        let requestLogId = await MainActor.run {
            AppLogManager.shared.log(
                category: .aiRequest,
                level: .info,
                title: "\(stepPrefix)发起 AI 请求 [\(settings.modelName)]",
                summary: "配置: \(profileName) · 消息数: \(openAIMessages.count) · 工具数: \(toolCount) · 请求体: \(payloadData.count) B",
                details: requestHeaderDetails,
                conversationId: conversationId,
                conversationTitle: conversationTitle,
                turnId: turnId,
                turnPrompt: turnPrompt,
                stepIndex: stepIndex
            )
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            req.setValue(key.hasPrefix("Bearer ") ? key : "Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = payloadData
        req.timeoutInterval = 300

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: req)
        } catch {
            let nsErr = error as NSError
            await MainActor.run {
                AppLogManager.shared.updateLog(
                    id: requestLogId,
                    category: .error,
                    level: .error,
                    title: "\(stepPrefix)AI 请求连接失败 [\(settings.modelName)]",
                    summary: "\(nsErr.localizedDescription) (Code: \(nsErr.code))",
                    details: "\(requestHeaderDetails)\n\nError Domain: \(nsErr.domain)\nCode: \(nsErr.code)\nDescription: \(nsErr.localizedDescription)"
                )
            }
            throw error
        }

        try Task.checkCancellation()

        guard let httpRes = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        let contentType = (httpRes.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()

        guard (200...299).contains(httpRes.statusCode) else {
            var errorData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                errorData.append(byte)
                if errorData.count > 8192 { break }
            }
            let errString = String(data: errorData, encoding: .utf8) ?? ""
            await MainActor.run {
                AppLogManager.shared.updateLog(
                    id: requestLogId,
                    category: .error,
                    level: .error,
                    title: "\(stepPrefix)上游返回 HTTP \(httpRes.statusCode) [\(settings.modelName)]",
                    summary: "状态码: \(httpRes.statusCode) · 响应前 200 字符: \(errString.prefix(200))",
                    details: "\(requestHeaderDetails)\n\nHTTP Status: \(httpRes.statusCode)\nContent-Type: \(contentType)\nBody:\n\(errString)"
                )
            }
            if let json = try? JSONSerialization.jsonObject(with: errorData) as? [String: Any],
               let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                throw NSError(domain: "OpenAIService", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            throw NSError(domain: "OpenAIService", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: "API 响应错误 (\(httpRes.statusCode)): \(errString.prefix(200))"])
        }

        var collectedSearchURLs = Set<String>()
        var activeWebSearchItemIds = Set<String>()

        func emitWebSearchSignal(_ json: [String: Any]) async {
            guard let signal = extractWebSearchSignal(from: json) else { return }
            if !signal.urls.isEmpty {
                collectedSearchURLs.formUnion(signal.urls)
            }
            let firstQuery = signal.queries.first
            if signal.isInProgress || !activeWebSearchItemIds.isEmpty {
                await onWebSearchEvent?(.searching(query: firstQuery))
            } else {
                await onWebSearchEvent?(.completed(query: firstQuery, sourceCount: collectedSearchURLs.count))
            }
        }

        if !contentType.contains("event-stream") && contentType.contains("application/json") {
            var rawData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                rawData.append(byte)
            }
            if let json = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
                let parsed = try parseNonStreamingJSON(json)
                await emitWebSearchSignal(json)
                if let usage = json["usage"] as? [String: Any],
                   let count = contextInputTokenCount(from: usage) {
                    let completionCount = completionTokenCount(from: usage)
                    await onContextTokenEvent?(
                        .usageReceived(
                            promptTokens: count,
                            sentEstimatedInputTokens: contextPlan.estimatedInputTokens,
                            outputContent: parsed.content ?? "",
                            outputReasoning: parsed.reasoning,
                            outputToolCalls: parsed.toolCalls,
                            serverCompletionTokens: completionCount,
                            allowCalibration: true
                        )
                    )
                }
                let finishReason = ((json["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String) ?? "non_stream_json"
                if let r = parsed.reasoning, !r.isEmpty {
                    await onReasoningUpdate?(r)
                }
                if let text = parsed.content, !text.isEmpty {
                    await onPartialUpdate?(text)
                }
                let elapsed = String(format: "%.2fs", CFAbsoluteTimeGetCurrent() - startTime)
                let isTruncatedNonStream = (finishReason == "length" || finishReason == "max_tokens" || finishReason.contains("incomplete") || ((parsed.content ?? "").isEmpty && (parsed.toolCalls ?? []).isEmpty))
                await MainActor.run {
                    AppLogManager.shared.updateLog(
                        id: requestLogId,
                        category: isTruncatedNonStream ? .aiTruncated : .aiStop,
                        level: isTruncatedNonStream ? .warning : .info,
                        title: isTruncatedNonStream ? "\(stepPrefix)非流式响应截断 [\(settings.modelName)]" : "\(stepPrefix)非流式响应完成 [\(settings.modelName)]",
                        summary: "耗时: \(elapsed) · finish_reason: \(finishReason) · 正文: \(parsed.content?.count ?? 0) 字 · 工具调用: \(parsed.toolCalls?.count ?? 0)",
                        details: "\(requestHeaderDetails)\n\nHTTP Status: \(httpRes.statusCode)\nContent-Type: \(contentType)\nFinish Reason: \(finishReason)\nRaw Bytes: \(rawData.count)"
                    )
                }
                return parsed
            }
        }

        var accumulatedContent = ""
        var accumulatedReasoning = ""
        var pendingTagBuffer = ""
        var insideThinkTag: String? = nil
        struct PartialToolCall {
            var id: String = ""
            var name: String = ""
            var arguments: String = ""
            var extraContent: [String: Any]? = nil
            var thoughtSignature: String? = nil
        }
        var toolCallsByIndex: [Int: PartialToolCall] = [:]
        var nonSSELines: [String] = []
        var receivedSSEEvent = false
        var receivedDoneMarker = false
        var sseChunkCount = 0
        var lastFinishReason: String? = nil
        var usageSummary: String = ""
        var lastUsagePromptTokens: Int? = nil
        var lastUsageCompletionTokens: Int? = nil
        var lastRawDataLine: String = ""
        var lastYieldTime = CFAbsoluteTimeGetCurrent()
        var lastReasoningYieldTime = CFAbsoluteTimeGetCurrent()
        var lastFlushedLength = 0
        var lastFlushedReasoningLength = 0
        var lineBuffer = Data()

        func splitThinkTags(_ incoming: String, flushIncomplete: Bool) -> (content: String, reasoning: String) {
            pendingTagBuffer += incoming
            var outContent = ""
            var outReasoning = ""

            let openTags = ["<think>", "<thought>"]
            let closeTags = ["</think>", "</thought>"]

            while !pendingTagBuffer.isEmpty {
                if let activeClose = insideThinkTag {
                    if let range = pendingTagBuffer.range(of: activeClose) {
                        outReasoning += String(pendingTagBuffer[..<range.lowerBound])
                        pendingTagBuffer.removeSubrange(..<range.upperBound)
                        insideThinkTag = nil
                        continue
                    }
                    if !flushIncomplete, let lastAngle = pendingTagBuffer.lastIndex(of: "<") {
                        let tail = String(pendingTagBuffer[lastAngle...])
                        if activeClose.hasPrefix(tail) {
                            outReasoning += String(pendingTagBuffer[..<lastAngle])
                            pendingTagBuffer = tail
                            break
                        }
                    }
                    outReasoning += pendingTagBuffer
                    pendingTagBuffer = ""
                    break
                } else {
                    var earliestRange: Range<String.Index>? = nil
                    var matchedClose: String? = nil
                    for (idx, openTag) in openTags.enumerated() {
                        if let r = pendingTagBuffer.range(of: openTag) {
                            if earliestRange == nil || r.lowerBound < earliestRange!.lowerBound {
                                earliestRange = r
                                matchedClose = closeTags[idx]
                            }
                        }
                    }
                    if let r = earliestRange, let closeTag = matchedClose {
                        outContent += String(pendingTagBuffer[..<r.lowerBound])
                        pendingTagBuffer.removeSubrange(..<r.upperBound)
                        insideThinkTag = closeTag
                        continue
                    }
                    if !flushIncomplete, let lastAngle = pendingTagBuffer.lastIndex(of: "<") {
                        let tail = String(pendingTagBuffer[lastAngle...])
                        if openTags.contains(where: { $0.hasPrefix(tail) }) {
                            outContent += String(pendingTagBuffer[..<lastAngle])
                            pendingTagBuffer = tail
                            break
                        }
                    }
                    outContent += pendingTagBuffer
                    pendingTagBuffer = ""
                    break
                }
            }
            return (outContent, outReasoning)
        }

        func processLine(_ rawLine: String) async throws -> Bool {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { return false }
            if line.hasPrefix(":") || line.hasPrefix("event:") || line.hasPrefix("id:") || line.hasPrefix("retry:") {
                return false
            }

            if !line.hasPrefix("data:") {
                if !receivedSSEEvent {
                    nonSSELines.append(rawLine)
                }
                return false
            }

            receivedSSEEvent = true
            let dataStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if dataStr == "[DONE]" {
                receivedDoneMarker = true
                return true
            }
            lastRawDataLine = String(dataStr.prefix(500))
            sseChunkCount += 1

            guard let data = dataStr.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return false
            }

            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                await MainActor.run {
                    AppLogManager.shared.updateLog(
                        id: requestLogId,
                        category: .error,
                        level: .error,
                        title: "\(stepPrefix)SSE 流内返回错误 [\(settings.modelName)]",
                        summary: msg,
                        details: "\(requestHeaderDetails)\n\nSSE Frame #\(sseChunkCount)\nRaw Data: \(dataStr)"
                    )
                }
                throw NSError(domain: "OpenAIService", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
            }

            let usageObject = (json["usage"] as? [String: Any]) ?? ((json["response"] as? [String: Any])?["usage"] as? [String: Any])
            if let usage = usageObject {
                if let count = contextInputTokenCount(from: usage) {
                    lastUsagePromptTokens = count
                    lastUsageCompletionTokens = completionTokenCount(from: usage)
                    await onContextTokenEvent?(
                        .usageReceived(
                            promptTokens: count,
                            sentEstimatedInputTokens: contextPlan.estimatedInputTokens,
                            outputContent: accumulatedContent,
                            outputReasoning: accumulatedReasoning.isEmpty ? nil : accumulatedReasoning,
                            outputToolCalls: nil,
                            serverCompletionTokens: lastUsageCompletionTokens,
                            allowCalibration: false
                        )
                    )
                }
                let p = usage["prompt_tokens"] ?? usage["input_tokens"] ?? 0
                let c = usage["completion_tokens"] ?? usage["output_tokens"] ?? 0
                let t = usage["total_tokens"] ?? 0
                usageSummary = "prompt: \(p), completion: \(c), total: \(t)"
            }

            let eventType = json["type"] as? String ?? ""
            if !eventType.hasPrefix("response.") {
                await emitWebSearchSignal(json)
            }
            var contentPiece: String? = nil
            var reasoningPiece: String? = nil

            if let choices = json["choices"] as? [[String: Any]],
               let firstChoice = choices.first {
                if let fr = firstChoice["finish_reason"] as? String, !fr.isEmpty {
                    lastFinishReason = fr
                }
                if let stopReason = firstChoice["stop_reason"] as? String, !stopReason.isEmpty, lastFinishReason == nil {
                    lastFinishReason = stopReason
                }
                if let delta = firstChoice["delta"] as? [String: Any] {
                    let extracted = extractTextAndReasoning(from: delta)
                    if let c = extracted.content, !c.isEmpty {
                        contentPiece = c
                    }
                    if let r = extracted.reasoning, !r.isEmpty {
                        reasoningPiece = r
                    }

                    if let rawToolCalls = delta["tool_calls"] as? [[String: Any]] {
                        for (idx, tc) in rawToolCalls.enumerated() {
                            let tcIndex = (tc["index"] as? Int) ?? idx
                            var entry = toolCallsByIndex[tcIndex] ?? PartialToolCall()
                            if let id = tc["id"] as? String, !id.isEmpty {
                                entry.id = id
                            }
                            if let fn = tc["function"] as? [String: Any] {
                                if let namePiece = fn["name"] as? String, !namePiece.isEmpty {
                                    entry.name += namePiece
                                }
                                if let argPiece = fn["arguments"] as? String, !argPiece.isEmpty {
                                    entry.arguments += argPiece
                                }
                            }
                            if let extra = tc["extra_content"] as? [String: Any] {
                                entry.extraContent = mergeJSONDictionaries(entry.extraContent, extra)
                            } else if tcIndex == 0, entry.extraContent == nil, let deltaExtra = delta["extra_content"] as? [String: Any] {
                                entry.extraContent = mergeJSONDictionaries(entry.extraContent, deltaExtra)
                            }
                            if let sig = tc["thought_signature"] as? String, !sig.isEmpty {
                                entry.thoughtSignature = sig
                            }
                            toolCallsByIndex[tcIndex] = entry
                        }
                    }
                } else if let messageObj = firstChoice["message"] as? [String: Any] {
                    let extracted = extractTextAndReasoning(from: messageObj)
                    if let r = extracted.reasoning, !r.isEmpty {
                        accumulatedReasoning = r
                        lastFlushedReasoningLength = accumulatedReasoning.count
                        await onReasoningUpdate?(accumulatedReasoning)
                    }
                    if let fullText = extracted.content, !fullText.isEmpty {
                        let split = splitContentAndThinkTags(fullText)
                        if !split.reasoning.isEmpty {
                            accumulatedReasoning = split.reasoning
                            lastFlushedReasoningLength = accumulatedReasoning.count
                            await onReasoningUpdate?(accumulatedReasoning)
                        }
                        if !split.content.isEmpty {
                            accumulatedContent = split.content
                            lastFlushedLength = accumulatedContent.count
                            await onPartialUpdate?(accumulatedContent)
                        }
                    }
                    if let rawCalls = messageObj["tool_calls"] as? [[String: Any]] {
                        for (idx, tc) in rawCalls.enumerated() {
                            var entry = PartialToolCall()
                            entry.id = (tc["id"] as? String) ?? "call_\(idx)"
                            if let fn = tc["function"] as? [String: Any] {
                                entry.name = (fn["name"] as? String) ?? ""
                                entry.arguments = (fn["arguments"] as? String) ?? "{}"
                            }
                            if let extra = tc["extra_content"] as? [String: Any] {
                                entry.extraContent = mergeJSONDictionaries(entry.extraContent, extra)
                            }
                            if let sig = tc["thought_signature"] as? String, !sig.isEmpty {
                                entry.thoughtSignature = sig
                            }
                            toolCallsByIndex[idx] = entry
                        }
                    }
                }
            } else if !eventType.isEmpty {
                switch eventType {
                case "response.output_text.delta":
                    if let d = json["delta"] as? String, !d.isEmpty {
                        contentPiece = d
                    }
                case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                    if let d = json["delta"] as? String, !d.isEmpty {
                        reasoningPiece = d
                    }
                case "response.reasoning_summary_text.done", "response.reasoning_text.done":
                    if !accumulatedReasoning.isEmpty && !accumulatedReasoning.hasSuffix("\n\n") {
                        reasoningPiece = "\n\n"
                    }
                case "response.output_item.added":
                    if let item = json["item"] as? [String: Any],
                       let itemType = item["type"] as? String {
                        if itemType == "function_call" || itemType == "custom_tool_call" {
                            let idx = (json["output_index"] as? Int) ?? toolCallsByIndex.count
                            var entry = toolCallsByIndex[idx] ?? PartialToolCall()
                            if let callId = item["call_id"] as? String, !callId.isEmpty {
                                entry.id = callId
                            } else if let id = item["id"] as? String, !id.isEmpty {
                                entry.id = id
                            }
                            if let name = item["name"] as? String, !name.isEmpty {
                                entry.name = name
                            }
                            toolCallsByIndex[idx] = entry
                        } else if itemType == "web_search_call" {
                            if let itemId = item["id"] as? String, !itemId.isEmpty {
                                activeWebSearchItemIds.insert(itemId)
                            } else if let outIdx = json["output_index"] as? Int {
                                activeWebSearchItemIds.insert("idx_\(outIdx)")
                            }
                            let queries = Self.extractQueries(from: item["action"])
                            await onWebSearchEvent?(.searching(query: queries.first))
                        }
                    }
                case "response.web_search_call.in_progress", "response.web_search_call.searching":
                    if let itemId = json["item_id"] as? String, !itemId.isEmpty {
                        activeWebSearchItemIds.insert(itemId)
                    } else if let outIdx = json["output_index"] as? Int {
                        activeWebSearchItemIds.insert("idx_\(outIdx)")
                    }
                    await onWebSearchEvent?(.searching(query: nil))
                case "response.web_search_call.completed":
                    if let itemId = json["item_id"] as? String, !itemId.isEmpty {
                        activeWebSearchItemIds.remove(itemId)
                    } else if let outIdx = json["output_index"] as? Int {
                        activeWebSearchItemIds.remove("idx_\(outIdx)")
                    }
                    if activeWebSearchItemIds.isEmpty {
                        await onWebSearchEvent?(.completed(query: nil, sourceCount: collectedSearchURLs.count))
                    }
                case "response.output_text.annotation.added":
                    if let ann = json["annotation"] as? [String: Any] {
                        let urlStr = ((ann["url_citation"] as? [String: Any])?["url"] as? String)
                            ?? (ann["url"] as? String)
                            ?? ""
                        if !urlStr.isEmpty {
                            collectedSearchURLs.insert(urlStr)
                        }
                        if activeWebSearchItemIds.isEmpty {
                            await onWebSearchEvent?(.completed(query: nil, sourceCount: collectedSearchURLs.count))
                        }
                    }
                case "response.function_call_arguments.delta", "response.custom_tool_call_input.delta":
                    if let d = json["delta"] as? String, !d.isEmpty {
                        let idx = (json["output_index"] as? Int) ?? max(0, toolCallsByIndex.count - 1)
                        var entry = toolCallsByIndex[idx] ?? PartialToolCall()
                        entry.arguments += d
                        toolCallsByIndex[idx] = entry
                    }
                case "response.output_item.done":
                    if let item = json["item"] as? [String: Any],
                       let itemType = item["type"] as? String {
                        if itemType == "function_call" || itemType == "custom_tool_call" {
                            let idx = (json["output_index"] as? Int) ?? max(0, toolCallsByIndex.count - 1)
                            var entry = toolCallsByIndex[idx] ?? PartialToolCall()
                            if entry.id.isEmpty {
                                entry.id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call_\(idx)"
                            }
                            if entry.name.isEmpty, let name = item["name"] as? String {
                                entry.name = name
                            }
                            if entry.arguments.isEmpty {
                                if let args = item["arguments"] as? String, !args.isEmpty {
                                    entry.arguments = args
                                } else if let input = item["input"] as? String, !input.isEmpty {
                                    entry.arguments = input
                                }
                            }
                            toolCallsByIndex[idx] = entry
                        } else if itemType == "web_search_call" {
                            if let itemId = item["id"] as? String, !itemId.isEmpty {
                                activeWebSearchItemIds.remove(itemId)
                            } else if let outIdx = json["output_index"] as? Int {
                                activeWebSearchItemIds.remove("idx_\(outIdx)")
                            }
                            let queries = Self.extractQueries(from: item["action"])
                            if let sources = (item["action"] as? [String: Any])?["sources"] as? [[String: Any]] {
                                for s in sources {
                                    if let u = s["url"] as? String, !u.isEmpty {
                                        collectedSearchURLs.insert(u)
                                    }
                                }
                            }
                            if activeWebSearchItemIds.isEmpty {
                                await onWebSearchEvent?(.completed(query: queries.first, sourceCount: collectedSearchURLs.count))
                            } else {
                                await onWebSearchEvent?(.searching(query: queries.first))
                            }
                        }
                    }
                case "response.failed":
                    let msg = ((json["response"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                        ?? "上游 Responses 流式返回失败"
                    throw NSError(domain: "OpenAIService", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
                case "response.completed", "response.done", "response.incomplete":
                    activeWebSearchItemIds.removeAll()
                    await emitWebSearchSignal(json)
                    if eventType == "response.incomplete" {
                        lastFinishReason = "incomplete"
                    } else if lastFinishReason == nil {
                        lastFinishReason = "completed"
                    }
                    if let respObj = json["response"] as? [String: Any] {
                        if let status = respObj["status"] as? String {
                            lastFinishReason = status
                        }
                        if let incompleteDetails = respObj["incomplete_details"] as? [String: Any],
                           let reason = incompleteDetails["reason"] as? String {
                            lastFinishReason = "incomplete(\(reason))"
                        }
                        if let outputs = respObj["output"] as? [[String: Any]] {
                            for item in outputs {
                                let itemType = item["type"] as? String ?? ""
                                if itemType == "message", accumulatedContent.isEmpty,
                                   let contentArr = item["content"] as? [[String: Any]] {
                                    let texts = contentArr.compactMap { $0["text"] as? String }.joined()
                                    if !texts.isEmpty {
                                        accumulatedContent = texts
                                        lastFlushedLength = accumulatedContent.count
                                        await onPartialUpdate?(accumulatedContent)
                                    }
                                } else if itemType == "reasoning", accumulatedReasoning.isEmpty {
                                    var rParts: [String] = []
                                    if let summaries = item["summary"] as? [[String: Any]] {
                                        rParts.append(contentsOf: summaries.compactMap { $0["text"] as? String })
                                    }
                                    if let contents = item["content"] as? [[String: Any]] {
                                        rParts.append(contentsOf: contents.compactMap { $0["text"] as? String })
                                    }
                                    let joined = rParts.joined(separator: "\n")
                                    if !joined.isEmpty {
                                        accumulatedReasoning = joined
                                        lastFlushedReasoningLength = accumulatedReasoning.count
                                        await onReasoningUpdate?(accumulatedReasoning)
                                    }
                                }
                            }
                        }
                    }
                default:
                    break
                }
            }

            if let piece = contentPiece, !piece.isEmpty {
                let split = splitThinkTags(piece, flushIncomplete: false)
                if !split.reasoning.isEmpty {
                    reasoningPiece = (reasoningPiece ?? "") + split.reasoning
                }
                contentPiece = split.content.isEmpty ? nil : split.content
            }

            if let rPiece = reasoningPiece, !rPiece.isEmpty {
                let wasEmpty = (lastFlushedReasoningLength == 0)
                accumulatedReasoning += rPiece
                let now = CFAbsoluteTimeGetCurrent()
                let elapsed = now - lastReasoningYieldTime
                if wasEmpty || elapsed >= 0.03 {
                    lastReasoningYieldTime = now
                    lastFlushedReasoningLength = accumulatedReasoning.count
                    await onReasoningUpdate?(accumulatedReasoning)
                }
            }

            if let piece = contentPiece, !piece.isEmpty {
                let wasEmpty = (lastFlushedLength == 0)
                accumulatedContent += piece
                let now = CFAbsoluteTimeGetCurrent()
                let elapsed = now - lastYieldTime
                if wasEmpty || elapsed >= 0.03 {
                    lastYieldTime = now
                    lastFlushedLength = accumulatedContent.count
                    await onPartialUpdate?(accumulatedContent)
                }
            }

            return false
        }

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                if byte == 0x0A {
                    if lineBuffer.last == 0x0D {
                        lineBuffer.removeLast()
                    }
                    let rawLine = String(decoding: lineBuffer, as: UTF8.self)
                    lineBuffer.removeAll(keepingCapacity: true)
                    let shouldBreak = try await processLine(rawLine)
                    if shouldBreak { break }
                } else {
                    lineBuffer.append(byte)
                }
            }

            if !lineBuffer.isEmpty {
                if lineBuffer.last == 0x0D {
                    lineBuffer.removeLast()
                }
                let rawLine = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll()
                _ = try await processLine(rawLine)
            }
        } catch {
            if !(error is CancellationError) && (error as NSError).code != NSURLErrorCancelled {
                let elapsed = String(format: "%.2fs", CFAbsoluteTimeGetCurrent() - startTime)
                await MainActor.run {
                    AppLogManager.shared.updateLog(
                        id: requestLogId,
                        category: .aiTruncated,
                        level: .error,
                        title: "\(stepPrefix)流式读取中途异常断开 [\(settings.modelName)]",
                        summary: "耗时: \(elapsed) · 已收帧: \(sseChunkCount) · 已生成: \(accumulatedContent.count) 字 · 错误: \(error.localizedDescription)",
                        details: "\(requestHeaderDetails)\n\nError: \(error.localizedDescription)\nReceived [DONE]: \(receivedDoneMarker)\nLast Finish Reason: \(lastFinishReason ?? "nil")\nContent Chars: \(accumulatedContent.count)\nReasoning Chars: \(accumulatedReasoning.count)\nLast Raw SSE Line:\n\(lastRawDataLine)"
                    )
                }
            }
            throw error
        }

        try Task.checkCancellation()

        if !receivedSSEEvent && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            if let data = joined.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let parsed = try parseNonStreamingJSON(json)
                await emitWebSearchSignal(json)
                if let usage = json["usage"] as? [String: Any],
                   let count = contextInputTokenCount(from: usage) {
                    await onContextTokenEvent?(
                        .usageReceived(
                            promptTokens: count,
                            sentEstimatedInputTokens: contextPlan.estimatedInputTokens,
                            outputContent: parsed.content ?? "",
                            outputReasoning: parsed.reasoning,
                            outputToolCalls: parsed.toolCalls,
                            serverCompletionTokens: completionTokenCount(from: usage),
                            allowCalibration: true
                        )
                    )
                }
                if let r = parsed.reasoning, !r.isEmpty {
                    await onReasoningUpdate?(r)
                }
                if let text = parsed.content, !text.isEmpty {
                    await onPartialUpdate?(text)
                }
                let elapsed = String(format: "%.2fs", CFAbsoluteTimeGetCurrent() - startTime)
                await MainActor.run {
                    AppLogManager.shared.updateLog(
                        id: requestLogId,
                        category: .aiStop,
                        level: .info,
                        title: "\(stepPrefix)AI 响应完成 [\(settings.modelName)]",
                        summary: "耗时: \(elapsed) · 正文: \(parsed.content?.count ?? 0) 字 · 工具调用: \(parsed.toolCalls?.count ?? 0)",
                        details: "\(requestHeaderDetails)\n\nMode: Non-SSE JSON fallback"
                    )
                }
                return parsed
            }
        }

        let remainingTags = splitThinkTags("", flushIncomplete: true)
        if !remainingTags.reasoning.isEmpty {
            accumulatedReasoning += remainingTags.reasoning
        }
        if !remainingTags.content.isEmpty {
            accumulatedContent += remainingTags.content
        }

        if !accumulatedReasoning.isEmpty && lastFlushedReasoningLength != accumulatedReasoning.count {
            await onReasoningUpdate?(accumulatedReasoning)
        }

        if !accumulatedContent.isEmpty && lastFlushedLength != accumulatedContent.count {
            await onPartialUpdate?(accumulatedContent)
        }

        var finalToolCalls: [ToolCallItem]? = nil
        if !toolCallsByIndex.isEmpty {
            let sortedIndices = toolCallsByIndex.keys.sorted()
            var list: [ToolCallItem] = []
            for idx in sortedIndices {
                guard let item = toolCallsByIndex[idx], !item.name.isEmpty else { continue }
                let callId = item.id.isEmpty ? "call_\(UUID().uuidString.prefix(8))" : item.id
                let args = item.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : item.arguments
                let extraJSON = item.extraContent.flatMap { jsonString(from: $0) }
                list.append(
                    ToolCallItem(
                        id: callId,
                        name: item.name,
                        arguments: args,
                        result: nil,
                        isExecuting: false,
                        error: nil,
                        extraContentJSON: extraJSON,
                        thoughtSignature: item.thoughtSignature
                    )
                )
            }
            if !list.isEmpty {
                finalToolCalls = list
            }
        }

        let elapsedStr = String(format: "%.2fs", CFAbsoluteTimeGetCurrent() - startTime)
        let fr = lastFinishReason ?? (receivedDoneMarker ? "stop(无显式finish_reason)" : "未收到finish_reason且未收到[DONE]")
        let toolCallCountResult = finalToolCalls?.count ?? 0
        let hasTextContent = !accumulatedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isLengthTruncated = (lastFinishReason == "length" || lastFinishReason == "max_tokens" || (lastFinishReason?.contains("incomplete") == true))
        let isPrematureEOF = (!receivedDoneMarker && lastFinishReason == nil)
        let isEmptyResponseTruncated = (!hasTextContent && toolCallCountResult == 0)
        let isAbnormalTruncation = (isLengthTruncated || isPrematureEOF || isEmptyResponseTruncated)

        let diagnosisNote: String
        if isLengthTruncated {
            diagnosisNote = "⚠️ 诊断结论：上游接口因达到最大输出 Token 限制 (finish_reason=\(fr)) 主动截断了输出。"
        } else if isPrematureEOF {
            diagnosisNote = "⚠️ 诊断结论：上游 HTTP 流在未发送 [DONE] 且未发送 finish_reason 的情况下提前关闭了连接（通常是反代超时或上游流中断）。"
        } else if isEmptyResponseTruncated {
            diagnosisNote = "⚠️ 诊断结论：上游流已结束 (finish_reason=\(fr), [DONE]=\(receivedDoneMarker))，但既未返回正文内容也未返回工具调用（思考长度: \(accumulatedReasoning.count) 字），属于空正文截断。"
        } else if toolCallCountResult > 0 && !hasTextContent {
            diagnosisNote = "✅ 诊断结论：上游正常结束本步流式传输并触发工具调用 (finish_reason=\(fr), 触发工具: \(toolCallCountResult) 个；工具调用中间步通常不输出正文，待工具执行完成后进入下一步继续生成)。"
        } else {
            diagnosisNote = "✅ 诊断结论：上游正常结束流式传输 (finish_reason=\(fr), [DONE]=\(receivedDoneMarker))。"
        }

        let logTitle: String
        if isAbnormalTruncation {
            logTitle = isEmptyResponseTruncated
                ? "\(stepPrefix)流式响应无正文截断 [\(settings.modelName)]"
                : "\(stepPrefix)流式输出异常截断 [\(settings.modelName)]"
        } else if toolCallCountResult > 0 && !hasTextContent {
            logTitle = "\(stepPrefix)AI 触发工具调用 [\(settings.modelName)]"
        } else {
            logTitle = "\(stepPrefix)AI 响应完成 [\(settings.modelName)]"
        }

        let tailPreview = String(accumulatedContent.suffix(160))
        let summarySuffix = toolCallCountResult > 0 ? " · 触发工具: \(toolCallCountResult) 个" : ""
        await MainActor.run {
            AppLogManager.shared.updateLog(
                id: requestLogId,
                category: isAbnormalTruncation ? .aiTruncated : .aiStop,
                level: isAbnormalTruncation ? .warning : .info,
                title: logTitle,
                summary: "耗时: \(elapsedStr) · 原因: \(fr) · [DONE]: \(receivedDoneMarker ? "是" : "否") · 正文: \(accumulatedContent.count) 字 · 帧数: \(sseChunkCount)\(summarySuffix)",
                details: "\(diagnosisNote)\n\n--- 请求参数 ---\n\(requestHeaderDetails)\n\n--- 流式响应统计 ---\nSSE Frames: \(sseChunkCount)\nFinish Reason: \(fr)\nReceived [DONE]: \(receivedDoneMarker)\nUsage: \(usageSummary.isEmpty ? "未返回" : usageSummary)\nContent Length: \(accumulatedContent.count) chars\nReasoning Length: \(accumulatedReasoning.count) chars\nTool Calls: \(toolCallCountResult)\nContent Tail (最后160字):\n\(tailPreview)\n\nLast SSE Data Frame:\n\(lastRawDataLine)"
            )
        }

        let trimmedReasoning = accumulatedReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalReasoning: String? = trimmedReasoning.isEmpty ? nil : trimmedReasoning
        let finalContent: String? = accumulatedContent.isEmpty ? nil : accumulatedContent
        if let promptTokens = lastUsagePromptTokens {
            await onContextTokenEvent?(
                .usageReceived(
                    promptTokens: promptTokens,
                    sentEstimatedInputTokens: contextPlan.estimatedInputTokens,
                    outputContent: finalContent ?? "",
                    outputReasoning: finalReasoning,
                    outputToolCalls: finalToolCalls,
                    serverCompletionTokens: lastUsageCompletionTokens,
                    allowCalibration: true
                )
            )
        }
        return (finalContent, finalReasoning, finalToolCalls)
    }

    func prepareTools(servers: [MCPServer]) -> (tools: [PreparedMCPTool], serverMap: [String: (server: MCPServer, originalToolName: String)]) {
        var preparedTools: [PreparedMCPTool] = []
        var serverMap: [String: (server: MCPServer, originalToolName: String)] = [:]
        var usedNames = Set<String>()

        for server in servers where server.isEnabled {
            let serverHex = String(server.id.lowercased().filter { $0.isHexDigit }.prefix(6))
            let serverPrefix = serverHex.isEmpty ? "m000000" : "m\(serverHex)"

            for tool in server.tools where tool.isEnabled {
                let sanitizedToolPart = sanitizeIdentifier(tool.name)
                let baseName = "\(serverPrefix)_\(sanitizedToolPart)"
                let uniqueName = makeUniqueToolName(baseName: baseName, usedNames: &usedNames)

                serverMap[uniqueName] = (server, tool.rawName)

                var functionObj: [String: Any] = [
                    "name": uniqueName,
                    "description": "[\(server.name)] \(tool.description)"
                ]
                if let sanitizedParams = sanitizeToolParameters(from: tool.inputSchemaJSON) {
                    functionObj["parameters"] = sanitizedParams
                }

                let definition: [String: Any] = [
                    "type": "function",
                    "function": functionObj
                ]
                let schemaTokens = ContextPruner.toolSchemaTokens([definition])
                preparedTools.append(
                    PreparedMCPTool(
                        name: uniqueName,
                        originalName: tool.name,
                        serverId: server.id,
                        serverName: server.name,
                        description: tool.description,
                        definition: definition,
                        estimatedSchemaTokens: schemaTokens
                    )
                )
            }
        }

        return (preparedTools, serverMap)
    }

    func buildRequestTools(
        selectedMCPTools: [[String: Any]],
        includeDiscoveryTool: Bool,
        includeLocalWorkspaceTools: Bool = true,
        includeTaskPlanTool: Bool = true
    ) -> [[String: Any]]? {
        var tools: [[String: Any]] = []
        if includeLocalWorkspaceTools {
            tools.append(contentsOf: LocalWorkspaceTools.allDefinitions)
        }
        if includeTaskPlanTool {
            tools.append(TaskPlanTools.definition)
        }
        tools.append(contentsOf: selectedMCPTools)
        if includeDiscoveryTool {
            tools.append(MCPToolDiscovery.definition)
        }
        return tools.isEmpty ? nil : tools
    }

    private func sanitizeIdentifier(_ value: String) -> String {
        let mapped = value.unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            let isAllowed = (v >= 48 && v <= 57)
                || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || v == 95
            return isAllowed ? Character(scalar) : "_"
        }
        let result = String(mapped)
        return result.isEmpty ? "tool" : result
    }

    private func makeUniqueToolName(baseName: String, usedNames: inout Set<String>) -> String {
        let maxLen = 64
        let candidate: String
        if baseName.count <= maxLen {
            candidate = baseName
        } else {
            let hashSuffix = shortFNV1aHex(baseName)
            let prefixLen = maxLen - hashSuffix.count - 1
            candidate = "\(String(baseName.prefix(prefixLen)))_\(hashSuffix)"
        }

        if usedNames.insert(candidate).inserted {
            return candidate
        }

        var counter = 2
        while true {
            let suffix = "_\(counter)"
            let allowedPrefixLen = max(1, maxLen - suffix.count)
            let numbered = "\(String(candidate.prefix(allowedPrefixLen)))\(suffix)"
            if usedNames.insert(numbered).inserted {
                return numbered
            }
            counter += 1
        }
    }

    private func shortFNV1aHex(_ text: String) -> String {
        var hash: UInt32 = 2166136261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16777619
        }
        return String(format: "%04x", hash & 0xFFFF)
    }

    private func sanitizeToolParameters(from schemaJSON: String) -> [String: Any]? {
        guard let data = schemaJSON.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var definitions: [String: Any] = [:]
        if let defs = raw["$defs"] as? [String: Any] {
            for (key, value) in defs {
                definitions[key] = value
            }
        }
        if let defs = raw["definitions"] as? [String: Any] {
            for (key, value) in defs where definitions[key] == nil {
                definitions[key] = value
            }
        }

        var sanitized = sanitizeSchemaNode(
            raw,
            root: raw,
            definitions: definitions,
            visitedRefs: [],
            depth: 0,
            isRoot: true
        )
        if (sanitized["type"] as? String) == nil {
            sanitized["type"] = "object"
        }
        guard let properties = sanitized["properties"] as? [String: Any], !properties.isEmpty else {
            return nil
        }
        return sanitized
    }

    private func sanitizeSchemaNode(
        _ node: [String: Any],
        root: [String: Any],
        definitions: [String: Any],
        visitedRefs: Set<String>,
        depth: Int,
        isRoot: Bool
    ) -> [String: Any] {
        if depth > 12 {
            return isRoot ? ["type": "object"] : ["type": "string"]
        }

        if let ref = node["$ref"] as? String {
            if visitedRefs.contains(ref) {
                return isRoot ? ["type": "object"] : ["type": "string"]
            }
            if var resolved = resolveJSONPointer(ref, root: root, definitions: definitions) {
                if resolved["description"] == nil, let desc = node["description"] as? String {
                    resolved["description"] = desc
                }
                return sanitizeSchemaNode(
                    resolved,
                    root: root,
                    definitions: definitions,
                    visitedRefs: visitedRefs.union([ref]),
                    depth: depth + 1,
                    isRoot: isRoot
                )
            }
            return isRoot ? ["type": "object"] : ["type": "string"]
        }

        var working = node

        if let allOf = working["allOf"] as? [[String: Any]], !allOf.isEmpty {
            var mergedProperties = (working["properties"] as? [String: Any]) ?? [:]
            var mergedRequired = (working["required"] as? [String]) ?? []

            for sub in allOf {
                let sanitizedSub = sanitizeSchemaNode(
                    sub,
                    root: root,
                    definitions: definitions,
                    visitedRefs: visitedRefs,
                    depth: depth + 1,
                    isRoot: false
                )
                if working["type"] == nil, let subType = sanitizedSub["type"] {
                    working["type"] = subType
                }
                if working["description"] == nil, let subDesc = sanitizedSub["description"] {
                    working["description"] = subDesc
                }
                if let subProps = sanitizedSub["properties"] as? [String: Any] {
                    for (key, value) in subProps where mergedProperties[key] == nil {
                        mergedProperties[key] = value
                    }
                }
                if let subReq = sanitizedSub["required"] as? [String] {
                    for key in subReq where !mergedRequired.contains(key) {
                        mergedRequired.append(key)
                    }
                }
            }

            if !mergedProperties.isEmpty {
                working["properties"] = mergedProperties
            }
            if !mergedRequired.isEmpty {
                working["required"] = mergedRequired
            }
            working.removeValue(forKey: "allOf")
        }

        if let variants = (working["anyOf"] as? [[String: Any]]) ?? (working["oneOf"] as? [[String: Any]]) {
            let outerDescription = working["description"] as? String
            let nonNullVariants = variants.filter { !isNullSchema($0) }

            if let mergedEnum = extractMergedStringEnum(
                from: nonNullVariants,
                root: root,
                definitions: definitions,
                visitedRefs: visitedRefs,
                depth: depth
            ) {
                working["type"] = "string"
                working["enum"] = mergedEnum
            } else if let primary = nonNullVariants.first {
                let sanitizedPrimary = sanitizeSchemaNode(
                    primary,
                    root: root,
                    definitions: definitions,
                    visitedRefs: visitedRefs,
                    depth: depth + 1,
                    isRoot: isRoot
                )
                for (key, value) in sanitizedPrimary where working[key] == nil {
                    working[key] = value
                }
                if working["type"] == nil {
                    working["type"] = sanitizedPrimary["type"] ?? "string"
                }
            } else {
                working["type"] = "string"
            }

            if let outerDescription, !outerDescription.isEmpty {
                working["description"] = outerDescription
            }
            working.removeValue(forKey: "anyOf")
            working.removeValue(forKey: "oneOf")
        }

        if let constVal = working["const"] {
            if let str = constVal as? String {
                working["type"] = "string"
                working["enum"] = [str]
            } else {
                if working["type"] == nil {
                    working["type"] = inferredPrimitiveType(for: constVal)
                }
                let hint = "固定值: \(constVal)"
                if let desc = working["description"] as? String, !desc.isEmpty {
                    working["description"] = "\(desc) (\(hint))"
                } else {
                    working["description"] = hint
                }
            }
        }

        for keyword in Self.unsupportedSchemaKeywords {
            working.removeValue(forKey: keyword)
        }
        working.removeValue(forKey: "const")

        if let typeArray = working["type"] as? [Any] {
            let stringTypes = typeArray.compactMap { $0 as? String }.filter { $0 != "null" }
            working["type"] = stringTypes.first ?? "string"
        }

        if working["type"] == nil {
            if working["properties"] != nil {
                working["type"] = "object"
            } else if working["items"] != nil {
                working["type"] = "array"
            } else if working["enum"] != nil {
                working["type"] = "string"
            } else {
                working["type"] = isRoot ? "object" : "string"
            }
        }

        let resolvedType = (working["type"] as? String ?? (isRoot ? "object" : "string")).lowercased()
        working["type"] = resolvedType

        if let enumValues = working["enum"] as? [Any] {
            if resolvedType == "string" {
                var seen = Set<String>()
                var stringEnum: [String] = []
                for item in enumValues {
                    let s = "\(item)"
                    if seen.insert(s).inserted {
                        stringEnum.append(s)
                    }
                }
                if stringEnum.isEmpty {
                    working.removeValue(forKey: "enum")
                } else {
                    working["enum"] = stringEnum
                }
            } else {
                working.removeValue(forKey: "enum")
                let preview = enumValues.map { "\($0)" }.joined(separator: ", ")
                if !preview.isEmpty {
                    let hint = "可选值: \(preview)"
                    if let desc = working["description"] as? String, !desc.isEmpty {
                        working["description"] = "\(desc) (\(hint))"
                    } else {
                        working["description"] = hint
                    }
                }
            }
        }

        if resolvedType == "string" {
            if let format = working["format"] as? String,
               format != "enum" && format != "date-time" {
                working.removeValue(forKey: "format")
            }
        } else {
            working.removeValue(forKey: "format")
        }

        switch resolvedType {
        case "array":
            if let itemsDict = working["items"] as? [String: Any] {
                working["items"] = sanitizeSchemaNode(
                    itemsDict,
                    root: root,
                    definitions: definitions,
                    visitedRefs: visitedRefs,
                    depth: depth + 1,
                    isRoot: false
                )
            } else {
                working["items"] = ["type": "string"]
            }

        case "object":
            var sanitizedProps: [String: Any] = [:]
            if let rawProps = working["properties"] as? [String: Any] {
                for (propKey, propVal) in rawProps {
                    if let propDict = propVal as? [String: Any] {
                        sanitizedProps[propKey] = sanitizeSchemaNode(
                            propDict,
                            root: root,
                            definitions: definitions,
                            visitedRefs: visitedRefs,
                            depth: depth + 1,
                            isRoot: false
                        )
                    } else {
                        sanitizedProps[propKey] = ["type": "string"]
                    }
                }
            }
            if !isRoot && sanitizedProps.isEmpty {
                sanitizedProps["_"] = [
                    "type": "string",
                    "description": "Optional field"
                ]
            }
            working["properties"] = sanitizedProps

            if let requiredList = working["required"] as? [String] {
                var seen = Set<String>()
                let filtered = requiredList.filter { key in
                    sanitizedProps[key] != nil && seen.insert(key).inserted
                }
                if filtered.isEmpty {
                    working.removeValue(forKey: "required")
                } else {
                    working["required"] = filtered
                }
            }

        default:
            break
        }

        return working
    }

    private func resolveJSONPointer(_ ref: String, root: [String: Any], definitions: [String: Any]) -> [String: Any]? {
        guard ref.hasPrefix("#/") else { return nil }
        let components = ref.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false).map { segment in
            String(segment)
                .replacingOccurrences(of: "~1", with: "/")
                .replacingOccurrences(of: "~0", with: "~")
        }
        guard !components.isEmpty else { return nil }

        if (components[0] == "$defs" || components[0] == "definitions"), components.count >= 2 {
            if var current: Any = definitions[components[1]] {
                for key in components.dropFirst(2) {
                    guard let dict = current as? [String: Any], let next = dict[key] else {
                        current = NSNull()
                        break
                    }
                    current = next
                }
                if let resolved = current as? [String: Any] {
                    return resolved
                }
            }
        }

        var current: Any = root
        for key in components {
            guard let dict = current as? [String: Any], let next = dict[key] else {
                return nil
            }
            current = next
        }
        return current as? [String: Any]
    }

    private func isNullSchema(_ schema: [String: Any]) -> Bool {
        if let typeStr = schema["type"] as? String, typeStr.lowercased() == "null" {
            return true
        }
        if let typeArr = schema["type"] as? [Any], typeArr.count == 1, (typeArr[0] as? String)?.lowercased() == "null" {
            return true
        }
        return false
    }

    private func extractMergedStringEnum(
        from variants: [[String: Any]],
        root: [String: Any],
        definitions: [String: Any],
        visitedRefs: Set<String>,
        depth: Int
    ) -> [String]? {
        guard !variants.isEmpty else { return nil }
        var collected: [String] = []
        var seen = Set<String>()

        for variant in variants {
            let sanitized = sanitizeSchemaNode(
                variant,
                root: root,
                definitions: definitions,
                visitedRefs: visitedRefs,
                depth: depth + 1,
                isRoot: false
            )
            guard (sanitized["type"] as? String) == "string",
                  let enumList = sanitized["enum"] as? [String],
                  !enumList.isEmpty else {
                return nil
            }
            for item in enumList where seen.insert(item).inserted {
                collected.append(item)
            }
        }
        return collected.isEmpty ? nil : collected
    }

    private func inferredPrimitiveType(for value: Any) -> String {
        if value is Bool {
            return "boolean"
        }
        if value is Int {
            return "integer"
        }
        if value is Double || value is Float || value is NSNumber {
            return "number"
        }
        return "string"
    }

    private static func extractQueries(from rawAction: Any?) -> [String] {
        guard let action = rawAction as? [String: Any] else { return [] }
        var queries: [String] = []
        if let q = action["query"] as? String {
            let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                queries.append(trimmed)
            }
        }
        if let arr = action["queries"] as? [String] {
            for q in arr {
                let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !queries.contains(trimmed) {
                    queries.append(trimmed)
                }
            }
        }
        return queries
    }

    private func extractWebSearchSignal(from json: [String: Any]) -> (urls: Set<String>, queries: [String], isInProgress: Bool)? {
        var urls = Set<String>()
        var queries: [String] = []
        var sawSignal = false
        var isInProgress = false

        func appendQuery(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !queries.contains(trimmed) {
                queries.append(trimmed)
            }
        }

        if let eventType = json["type"] as? String,
           eventType.hasPrefix("response.web_search_call.") {
            sawSignal = true
            isInProgress = (eventType != "response.web_search_call.completed")
        }
        if let item = json["item"] as? [String: Any],
           (item["type"] as? String) == "web_search_call" {
            sawSignal = true
            let st = (item["status"] as? String ?? "").lowercased()
            if st == "in_progress" || st == "searching" {
                isInProgress = true
            }
            for q in Self.extractQueries(from: item["action"]) {
                appendQuery(q)
            }
            if let sources = (item["action"] as? [String: Any])?["sources"] as? [[String: Any]] {
                for s in sources {
                    if let u = s["url"] as? String, !u.isEmpty {
                        urls.insert(u)
                    }
                }
            }
        }

        func collectAnnotations(_ raw: Any?) {
            guard let list = raw as? [[String: Any]], !list.isEmpty else { return }
            for ann in list {
                let annType = (ann["type"] as? String ?? "").lowercased()
                if annType == "url_citation" || ann["url_citation"] != nil || ann["url"] != nil {
                    sawSignal = true
                    let url = ((ann["url_citation"] as? [String: Any])?["url"] as? String)
                        ?? (ann["url"] as? String)
                        ?? ""
                    if !url.isEmpty {
                        urls.insert(url)
                    }
                }
            }
        }

        func collectGrounding(_ raw: Any?) {
            guard let grounding = raw as? [String: Any] else { return }
            if let wsQueries = grounding["webSearchQueries"] as? [String], !wsQueries.isEmpty {
                sawSignal = true
                for q in wsQueries {
                    appendQuery(q)
                }
            } else if let wsQueries = grounding["webSearchQueries"] as? [Any], !wsQueries.isEmpty {
                sawSignal = true
            }
            if let supports = grounding["groundingSupports"] as? [Any], !supports.isEmpty {
                sawSignal = true
            }
            if let entryPoint = grounding["searchEntryPoint"] as? [String: Any], !entryPoint.isEmpty {
                sawSignal = true
            }
            if let chunks = grounding["groundingChunks"] as? [[String: Any]], !chunks.isEmpty {
                sawSignal = true
                for chunk in chunks {
                    if let web = chunk["web"] as? [String: Any],
                       let uri = web["uri"] as? String, !uri.isEmpty {
                        urls.insert(uri)
                    }
                }
            }
        }

        func collectSearchResults(_ raw: Any?) {
            guard let list = raw as? [Any], !list.isEmpty else { return }
            sawSignal = true
            for item in list {
                if let urlStr = item as? String, !urlStr.isEmpty {
                    urls.insert(urlStr)
                } else if let dict = item as? [String: Any] {
                    let urlStr = (dict["url"] as? String) ?? (dict["link"] as? String) ?? ""
                    if !urlStr.isEmpty {
                        urls.insert(urlStr)
                    }
                }
            }
        }

        func collectContainer(_ obj: [String: Any]) {
            collectAnnotations(obj["annotations"])
            collectGrounding(obj["grounding_metadata"] ?? obj["groundingMetadata"])
            collectSearchResults(obj["search_results"] ?? obj["searchResults"])
            if let searchInfo = obj["search_info"] as? [String: Any] {
                collectSearchResults(searchInfo["search_results"] ?? searchInfo["searchResults"])
            }
            if let extra = obj["extra_content"] as? [String: Any] {
                collectGrounding(extra["grounding_metadata"] ?? extra["groundingMetadata"])
                if let google = extra["google"] as? [String: Any] {
                    collectGrounding(google["grounding_metadata"] ?? google["groundingMetadata"])
                }
            }
        }

        func collectOutputs(_ outputs: [[String: Any]]?) {
            guard let outputs else { return }
            for item in outputs {
                if (item["type"] as? String) == "web_search_call" {
                    sawSignal = true
                    let st = (item["status"] as? String ?? "").lowercased()
                    if st == "in_progress" || st == "searching" {
                        isInProgress = true
                    }
                    for q in Self.extractQueries(from: item["action"]) {
                        appendQuery(q)
                    }
                    if let sources = (item["action"] as? [String: Any])?["sources"] as? [[String: Any]] {
                        for s in sources {
                            if let u = s["url"] as? String, !u.isEmpty {
                                urls.insert(u)
                            }
                        }
                    }
                }
                if let contentArr = item["content"] as? [[String: Any]] {
                    for part in contentArr {
                        collectAnnotations(part["annotations"])
                    }
                }
            }
        }

        if let citations = json["citations"] as? [Any], !citations.isEmpty {
            sawSignal = true
            for item in citations {
                if let urlStr = item as? String, !urlStr.isEmpty {
                    urls.insert(urlStr)
                } else if let dict = item as? [String: Any],
                          let urlStr = dict["url"] as? String, !urlStr.isEmpty {
                    urls.insert(urlStr)
                }
            }
        }

        collectContainer(json)
        collectOutputs(json["output"] as? [[String: Any]])

        if let candidates = json["candidates"] as? [[String: Any]] {
            for candidate in candidates {
                collectContainer(candidate)
            }
        }

        if let choices = json["choices"] as? [[String: Any]] {
            for choice in choices {
                collectContainer(choice)
                if let delta = choice["delta"] as? [String: Any] {
                    collectContainer(delta)
                }
                if let messageObj = choice["message"] as? [String: Any] {
                    collectContainer(messageObj)
                }
            }
        }

        if let respObj = json["response"] as? [String: Any] {
            collectOutputs(respObj["output"] as? [[String: Any]])
        }

        guard sawSignal else { return nil }
        return (urls, queries, isInProgress)
    }

    private func applyWebSearchInjection(to payload: inout [String: Any], settings: OpenAISettings) -> String? {
        guard let config = settings.resolvedWebSearchConfig() else { return nil }

        switch config.mode {
        case .enableSearch:
            payload["enable_search"] = true
            return "enable_search=true"

        case .webSearchFlag:
            payload["web_search"] = true
            return "web_search=true"

        case .webSearchOptions:
            payload["web_search_options"] = ["search_context_size": "medium"]
            return "web_search_options={search_context_size: medium}"

        case .openRouterPlugin:
            var plugins = (payload["plugins"] as? [[String: Any]]) ?? []
            if !plugins.contains(where: { ($0["id"] as? String) == "web" }) {
                plugins.append(["id": "web"])
            }
            payload["plugins"] = plugins
            return "plugins=[{id: web}]"

        case .onlineModelSuffix:
            let baseModel = (payload["model"] as? String) ?? settings.modelName
            if !baseModel.isEmpty && !baseModel.hasSuffix(":online") {
                payload["model"] = "\(baseModel):online"
            }
            return "model=\((payload["model"] as? String) ?? baseModel)"

        case .googleSearchTool, .responsesWebSearch:
            var currentTools = (payload["tools"] as? [[String: Any]]) ?? []
            if !currentTools.contains(where: {
                let t = $0["type"] as? String
                return t == "web_search" || t == "web_search_preview"
            }) {
                currentTools.append(["type": "web_search"])
            }
            payload["tools"] = currentTools
            return config.mode == .responsesWebSearch ? "responses + web_search" : "tools+={type: web_search}"

        case .customJSON:
            let trimmed = config.customJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = trimmed.data(using: .utf8),
                  let customDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  !customDict.isEmpty else {
                return "custom_json 解析失败或为空（已跳过）"
            }
            var injectedKeys: [String] = []
            for (key, value) in customDict.sorted(by: { $0.key < $1.key }) {
                if key == "messages" || key == "stream" {
                    continue
                }
                if key == "tools",
                   let incomingTools = value as? [[String: Any]],
                   var existingTools = payload["tools"] as? [[String: Any]] {
                    existingTools.append(contentsOf: incomingTools)
                    payload["tools"] = existingTools
                } else if let existingDict = payload[key] as? [String: Any],
                          let incomingDict = value as? [String: Any] {
                    payload[key] = mergeJSONDictionaries(existingDict, incomingDict)
                } else {
                    payload[key] = value
                }
                injectedKeys.append(key)
            }
            return injectedKeys.isEmpty ? nil : "custom_json(\(injectedKeys.joined(separator: ", ")))"
        }
    }

    private func mergeJSONDictionaries(_ base: [String: Any]?, _ incoming: [String: Any]) -> [String: Any] {
        var result = base ?? [:]
        for (key, value) in incoming {
            if let existingDict = result[key] as? [String: Any],
               let incomingDict = value as? [String: Any] {
                result[key] = mergeJSONDictionaries(existingDict, incomingDict)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private func jsonString(from dictionary: [String: Any]) -> String? {
        guard !dictionary.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private func contextInputTokenCount(from usage: [String: Any]) -> Int? {
        guard let promptValue = usage["prompt_tokens"] ?? usage["input_tokens"],
              let prompt = tokenCount(from: promptValue),
              prompt > 0 else { return nil }
        return prompt
    }

    private func completionTokenCount(from usage: [String: Any]) -> Int? {
        guard let completionValue = usage["completion_tokens"] ?? usage["output_tokens"],
              let count = tokenCount(from: completionValue),
              count >= 0 else { return nil }
        return count
    }

    private func tokenCount(from value: Any) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let count = number.intValue
        return count >= 0 ? count : nil
    }

    private func mergedSystemInstructions(
        settings: OpenAISettings,
        extraSystemNotice: String?,
        contextNotice: String?
    ) -> String {
        var systemPrompt = settings.systemPrompt
        if let extraSystemNotice, !extraSystemNotice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                systemPrompt = extraSystemNotice
            } else {
                systemPrompt += "\n\n" + extraSystemNotice
            }
        }
        if let contextNotice {
            if systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                systemPrompt = contextNotice
            } else {
                systemPrompt += "\n\n" + contextNotice
            }
        }
        return systemPrompt
    }

    private func mergedMessageText(for msg: ChatMessage) -> String {
        var combinedText = msg.content
        let attachments = msg.attachments ?? []

        for att in attachments {
            switch att.kind {
            case .longText:
                if let text = att.textContent, !text.isEmpty {
                    if combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        combinedText = text
                    } else {
                        combinedText += "\n\n" + text
                    }
                }
            case .file:
                if let wp = att.workspacePath, !wp.isEmpty {
                    let block = ChatAttachment.workspaceReferencePrompt(path: wp, summary: att.metadataSummary)
                    if combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        combinedText = block
                    } else {
                        combinedText += "\n\n" + block
                    }
                } else if let text = att.textContent, !text.isEmpty {
                    let block = "--- 文件: \(att.fileName) ---\n\(text)\n--- 文件结束 ---"
                    if combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        combinedText = block
                    } else {
                        combinedText += "\n\n" + block
                    }
                }
            case .image:
                break
            }
        }
        return combinedText
    }

    private func buildResponsesPayload(
        settings: OpenAISettings,
        messages: [ChatMessage],
        tools: [[String: Any]]?,
        extraSystemNotice: String?,
        contextNotice: String?,
        webSearchConfig: (mode: WebSearchInjectionMode, customJSON: String)?
    ) -> (payload: [String: Any], webSearchSummary: String?) {
        let systemPrompt = mergedSystemInstructions(
            settings: settings,
            extraSystemNotice: extraSystemNotice,
            contextNotice: contextNotice
        )

        var inputItems: [[String: Any]] = []
        for msg in messages {
            let combinedText = mergedMessageText(for: msg)
            let attachments = msg.attachments ?? []
            let imageAttachments = attachments.filter { $0.kind == .image && ($0.imageDataBase64?.isEmpty == false) }

            switch msg.role {
            case .user:
                if !imageAttachments.isEmpty {
                    var contentParts: [[String: Any]] = []
                    let textBody = combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    contentParts.append([
                        "type": "input_text",
                        "text": textBody.isEmpty ? "请分析上传的图片内容" : textBody
                    ])
                    for img in imageAttachments {
                        if let b64 = img.imageDataBase64 {
                            contentParts.append([
                                "type": "input_image",
                                "image_url": "data:\(img.mimeType);base64,\(b64)"
                            ])
                        }
                    }
                    inputItems.append(["role": "user", "content": contentParts])
                } else {
                    inputItems.append(["role": "user", "content": combinedText])
                }

            case .system:
                if !combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    inputItems.append(["role": "developer", "content": combinedText])
                }

            case .assistant:
                let hasCalls = (msg.toolCalls?.isEmpty == false)
                if !combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !hasCalls {
                    inputItems.append(["role": "assistant", "content": combinedText])
                }
                if let toolCalls = msg.toolCalls {
                    for tc in toolCalls {
                        inputItems.append([
                            "type": "function_call",
                            "call_id": tc.id,
                            "name": tc.name,
                            "arguments": tc.arguments
                        ])
                    }
                }

            case .tool:
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": msg.toolCallId ?? "",
                    "output": combinedText
                ])
            }
        }

        var responseTools: [[String: Any]] = []
        if let tools {
            for tool in tools {
                if (tool["type"] as? String) == "function",
                   let fn = tool["function"] as? [String: Any],
                   let name = fn["name"] as? String {
                    var item: [String: Any] = [
                        "type": "function",
                        "name": name
                    ]
                    if let desc = fn["description"] as? String {
                        item["description"] = desc
                    }
                    if let params = fn["parameters"] {
                        item["parameters"] = params
                    }
                    if let strict = fn["strict"] {
                        item["strict"] = strict
                    }
                    responseTools.append(item)
                } else {
                    responseTools.append(tool)
                }
            }
        }

        var webSearchSummary: String? = nil
        if webSearchConfig != nil {
            if !responseTools.contains(where: {
                let t = $0["type"] as? String
                return t == "web_search" || t == "web_search_preview"
            }) {
                responseTools.append(["type": "web_search"])
            }
            webSearchSummary = "responses + web_search"
        }

        var payload: [String: Any] = [
            "model": settings.modelName,
            "input": inputItems,
            "temperature": settings.temperature,
            "stream": true
        ]
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["instructions"] = systemPrompt
        }
        if !responseTools.isEmpty {
            payload["tools"] = responseTools
        }
        if responseTools.contains(where: {
            let t = $0["type"] as? String
            return t == "web_search" || t == "web_search_preview"
        }) {
            payload["include"] = ["web_search_call.action.sources"]
        }
        let lowerModel = settings.modelName.lowercased()
        if lowerModel.contains("gemini") || lowerModel.hasPrefix("o1") || lowerModel.hasPrefix("o3") || lowerModel.hasPrefix("o4") || lowerModel.contains("gpt-5") || lowerModel.contains("reason") || lowerModel.contains("think") || lowerModel.contains("r1") {
            payload["reasoning"] = ["summary": "auto"]
        }

        return (payload, webSearchSummary)
    }

    private func buildOpenAIMessages(
        settings: OpenAISettings,
        messages: [ChatMessage],
        extraSystemNotice: String?,
        contextNotice: String?
    ) -> [[String: Any]] {
        let systemPrompt = mergedSystemInstructions(
            settings: settings,
            extraSystemNotice: extraSystemNotice,
            contextNotice: contextNotice
        )

        var openAIMessages: [[String: Any]] = []
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openAIMessages.append([
                "role": "system",
                "content": systemPrompt
            ])
        }

        for msg in messages {
            let combinedText = mergedMessageText(for: msg)
            let attachments = msg.attachments ?? []
            let imageAttachments = attachments.filter { $0.kind == .image && ($0.imageDataBase64?.isEmpty == false) }

            var m: [String: Any] = [
                "role": msg.role.rawValue
            ]

            if !imageAttachments.isEmpty && msg.role == .user {
                var contentParts: [[String: Any]] = []
                let textBody = combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
                contentParts.append([
                    "type": "text",
                    "text": textBody.isEmpty ? "请分析上传的图片内容" : textBody
                ])
                for img in imageAttachments {
                    if let b64 = img.imageDataBase64 {
                        contentParts.append([
                            "type": "image_url",
                            "image_url": [
                                "url": "data:\(img.mimeType);base64,\(b64)"
                            ]
                        ])
                    }
                }
                m["content"] = contentParts
            } else {
                m["content"] = combinedText
            }

            if let toolCalls = msg.toolCalls, !toolCalls.isEmpty {
                m["tool_calls"] = toolCalls.map { tc -> [String: Any] in
                    var callDict: [String: Any] = [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": tc.arguments
                        ]
                    ]
                    if let extraJSON = tc.extraContentJSON,
                       let extraData = extraJSON.data(using: .utf8),
                       let extraObj = try? JSONSerialization.jsonObject(with: extraData) {
                        callDict["extra_content"] = extraObj
                    }
                    if let sig = tc.thoughtSignature, !sig.isEmpty {
                        callDict["thought_signature"] = sig
                    }
                    return callDict
                }
            }
            if let toolCallId = msg.toolCallId {
                m["tool_call_id"] = toolCallId
            }
            openAIMessages.append(m)
        }
        return openAIMessages
    }

    private func extractTextAndReasoning(from obj: [String: Any]) -> (content: String?, reasoning: String?) {
        var contentParts: [String] = []
        var reasoningParts: [String] = []

        if let str = obj["content"] as? String, !str.isEmpty {
            contentParts.append(str)
        } else if let arr = obj["content"] as? [[String: Any]] {
            for part in arr {
                let partType = (part["type"] as? String ?? "").lowercased()
                let isThought = (part["thought"] as? Bool) == true
                if isThought || partType == "thinking" || partType == "thought" || partType == "reasoning" {
                    if let r = (part["thinking"] as? String) ?? (part["thought"] as? String) ?? (part["text"] as? String), !r.isEmpty {
                        reasoningParts.append(r)
                    }
                } else if let t = (part["text"] as? String) ?? (part["content"] as? String), !t.isEmpty {
                    contentParts.append(t)
                }
            }
        }

        for key in ["reasoning_content", "reasoning", "thinking", "thought", "reasoning_text", "reasoning_summary"] {
            if let r = obj[key] as? String, !r.isEmpty {
                reasoningParts.append(r)
                break
            }
        }

        if let details = obj["reasoning_details"] as? [[String: Any]] {
            for item in details {
                if let t = (item["text"] as? String) ?? (item["summary"] as? String) ?? (item["content"] as? String), !t.isEmpty {
                    reasoningParts.append(t)
                }
            }
        }

        if let extra = obj["extra_content"] as? [String: Any],
           let google = extra["google"] as? [String: Any],
           let thought = google["thought"] as? String,
           !thought.isEmpty {
            reasoningParts.append(thought)
        }

        let joinedContent = contentParts.joined()
        let joinedReasoning = reasoningParts.joined()
        return (
            joinedContent.isEmpty ? nil : joinedContent,
            joinedReasoning.isEmpty ? nil : joinedReasoning
        )
    }

    private func splitContentAndThinkTags(_ raw: String) -> (content: String, reasoning: String) {
        var working = raw
        var extractedReasoning: [String] = []
        let pairs = [("<think>", "</think>"), ("<thought>", "</thought>")]
        for (openTag, closeTag) in pairs {
            while let openRange = working.range(of: openTag) {
                if let closeRange = working.range(of: closeTag, range: openRange.upperBound..<working.endIndex) {
                    let inner = String(working[openRange.upperBound..<closeRange.lowerBound])
                    if !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        extractedReasoning.append(inner)
                    }
                    working.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else {
                    let inner = String(working[openRange.upperBound...])
                    if !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        extractedReasoning.append(inner)
                    }
                    working.removeSubrange(openRange.lowerBound..<working.endIndex)
                }
            }
        }
        return (working, extractedReasoning.joined(separator: "\n\n"))
    }

    private func parseNonStreamingJSON(_ json: [String: Any]) throws -> (content: String?, reasoning: String?, toolCalls: [ToolCallItem]?) {
        if let errObj = json["error"] as? [String: Any],
           let msg = errObj["message"] as? String {
            throw NSError(domain: "OpenAIService", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if let choices = json["choices"] as? [[String: Any]],
           let firstChoice = choices.first,
           let choiceMsg = firstChoice["message"] as? [String: Any] {
            let extracted = extractTextAndReasoning(from: choiceMsg)
            var content = extracted.content
            var reasoningPieces: [String] = []
            if let r = extracted.reasoning, !r.isEmpty {
                reasoningPieces.append(r)
            }
            if let c = content, !c.isEmpty {
                let split = splitContentAndThinkTags(c)
                if !split.reasoning.isEmpty {
                    reasoningPieces.append(split.reasoning)
                }
                content = split.content.isEmpty ? nil : split.content
            }
            let reasoning = reasoningPieces.isEmpty ? nil : reasoningPieces.joined(separator: "\n\n")
            var parsedToolCalls: [ToolCallItem]? = nil

            if let rawCalls = choiceMsg["tool_calls"] as? [[String: Any]] {
                var items: [ToolCallItem] = []
                for c in rawCalls {
                    guard let id = c["id"] as? String,
                          let fn = c["function"] as? [String: Any],
                          let name = fn["name"] as? String else { continue }
                    let args = (fn["arguments"] as? String) ?? "{}"
                    let extraJSON = (c["extra_content"] as? [String: Any]).flatMap { jsonString(from: $0) }
                    let thoughtSig = (c["thought_signature"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    items.append(
                        ToolCallItem(
                            id: id,
                            name: name,
                            arguments: args,
                            result: nil,
                            isExecuting: false,
                            error: nil,
                            extraContentJSON: extraJSON,
                            thoughtSignature: thoughtSig
                        )
                    )
                }
                if !items.isEmpty {
                    parsedToolCalls = items
                }
            }

            let trimmedReasoning = reasoning?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (content, (trimmedReasoning?.isEmpty == false) ? trimmedReasoning : nil, parsedToolCalls)
        }

        if let outputs = json["output"] as? [[String: Any]] {
            var contentParts: [String] = []
            var reasoningParts: [String] = []
            var items: [ToolCallItem] = []

            for item in outputs {
                let itemType = item["type"] as? String ?? ""
                if itemType == "message", let contentArr = item["content"] as? [[String: Any]] {
                    contentParts.append(contentsOf: contentArr.compactMap { $0["text"] as? String })
                } else if itemType == "reasoning" {
                    if let summaries = item["summary"] as? [[String: Any]] {
                        reasoningParts.append(contentsOf: summaries.compactMap { $0["text"] as? String })
                    }
                    if let contents = item["content"] as? [[String: Any]] {
                        reasoningParts.append(contentsOf: contents.compactMap { $0["text"] as? String })
                    }
                } else if itemType == "function_call" || itemType == "custom_tool_call" {
                    let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call_\(items.count)"
                    let name = (item["name"] as? String) ?? ""
                    let args = (item["arguments"] as? String) ?? (item["input"] as? String) ?? "{}"
                    if !name.isEmpty {
                        items.append(ToolCallItem(id: id, name: name, arguments: args, result: nil, isExecuting: false, error: nil))
                    }
                }
            }

            let finalContent = contentParts.joined()
            let finalReasoning = reasoningParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return (
                finalContent.isEmpty ? nil : finalContent,
                finalReasoning.isEmpty ? nil : finalReasoning,
                items.isEmpty ? nil : items
            )
        }

        throw NSError(domain: "OpenAIService", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法解析返回内容"])
    }
}
