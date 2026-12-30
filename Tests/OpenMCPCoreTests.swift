import XCTest
@testable import OpenMCP

final class OpenMCPCoreTests: XCTestCase {
    func testResolvedSettingsAppliesCustomSystemPrompt() {
        var settings = OpenAISettings(
            modelName: "gpt-4o",
            systemPrompt: "Global Prompt"
        )
        let convWithCustom = Conversation(
            title: "Custom",
            messages: [],
            customSystemPrompt: "  Local Conversation Prompt  "
        )
        let resolvedCustom = settings.resolvedSettings(for: convWithCustom)
        XCTAssertEqual(resolvedCustom.systemPrompt, "Local Conversation Prompt")

        let convWithBlank = Conversation(
            title: "Blank",
            messages: [],
            customSystemPrompt: "   \n "
        )
        let resolvedBlank = settings.resolvedSettings(for: convWithBlank)
        XCTAssertEqual(resolvedBlank.systemPrompt, "Global Prompt")

        settings.systemPrompt = "Updated"
        XCTAssertEqual(settings.resolvedSettings(for: nil).systemPrompt, "Updated")
    }

    func testWebSearchWildcardRuleMatching() {
        let rule = WebSearchModelRule(
            isEnabled: true,
            modelPattern: "gemini*, gpt-4o*",
            mode: .webSearchOptions
        )
        XCTAssertTrue(rule.matches(modelName: "gemini-4-hydrogen"))
        XCTAssertTrue(rule.matches(modelName: "GPT-4O-MINI"))
        XCTAssertFalse(rule.matches(modelName: "claude-3-7-sonnet"))
    }

    func testConversationDecodeBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "id": "conv-1",
          "title": "Legacy",
          "messages": []
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(Conversation.self, from: data)
        XCTAssertEqual(decoded.id, "conv-1")
        XCTAssertEqual(decoded.title, "Legacy")
        XCTAssertFalse(decoded.isPinned)
        XCTAssertNil(decoded.customSystemPrompt)
        XCTAssertNil(decoded.compactionCheckpoint)
    }

    func testContextPrunerEffectiveMessagesAndCompactionPlan() {
        let m1 = ChatMessage(id: "m1", role: .user, content: "First question")
        let m2 = ChatMessage(id: "m2", role: .assistant, content: "First answer")
        let m3 = ChatMessage(id: "m3", role: .user, content: "Second question")
        let m4 = ChatMessage(id: "m4", role: .assistant, content: "Second answer")
        let m5 = ChatMessage(id: "m5", role: .user, content: "Latest question")
        let m6 = ChatMessage(id: "m6", role: .assistant, content: "Latest answer")
        let all = [m1, m2, m3, m4, m5, m6]

        let checkpoint = CompactionCheckpoint(
            id: "cp-1",
            compactedThroughMessageId: "m4",
            compactedMessageCount: 4,
            summaryContent: "## 1. 核心目标与约束\nTest summary"
        )

        let effective = ContextPruner.effectiveMessages(from: all, checkpoint: checkpoint)
        XCTAssertEqual(effective.count, 4)
        XCTAssertEqual(effective[0].role, .user)
        XCTAssertEqual(effective[1].role, .assistant)
        XCTAssertEqual(effective[1].content, checkpoint.summaryContent)
        XCTAssertEqual(effective[2].id, "m5")
        XCTAssertEqual(effective[3].id, "m6")

        let plan = ContextPruner.makeCompactionPlan(
            messages: all,
            checkpoint: nil,
            inputBudgetTokens: 16_000
        )
        XCTAssertNotNil(plan)
        XCTAssertTrue((plan?.totalCompactedMessageCount ?? 0) >= 2)
        XCTAssertTrue((plan?.keptTailCount ?? 0) >= 2)
    }

    func testCompactionTranscriptChunksSplitsLargeHistory() {
        let bigBody = String(repeating: "Swift concurrency details and MCP payload verification. ", count: 150)
        var msgs: [ChatMessage] = []
        for idx in 0..<12 {
            msgs.append(ChatMessage(id: "u\(idx)", role: .user, content: "Question \(idx): \(bigBody)"))
            msgs.append(ChatMessage(id: "a\(idx)", role: .assistant, content: "Answer \(idx): \(bigBody)"))
        }

        let chunks = ContextPruner.compactionTranscriptChunks(for: msgs, inputBudgetTokens: 5_000)
        XCTAssertGreaterThan(chunks.count, 1)
    }

    func testMCPToolMergePreservesDisabledState() {
        let existing = [
            MCPTool(name: "srv_read", rawName: "read", description: "Old", isEnabled: false),
            MCPTool(name: "srv_write", rawName: "write", description: "Old", isEnabled: true)
        ]
        let fetched = [
            MCPTool(name: "srv_read", rawName: "read", description: "New", isEnabled: true),
            MCPTool(name: "srv_write", rawName: "write", description: "New", isEnabled: true),
            MCPTool(name: "srv_delete", rawName: "delete", description: "Brand new", isEnabled: true)
        ]

        let merged = MCPService.mergeTools(existing: existing, fetched: fetched)
        XCTAssertEqual(merged.count, 3)
        XCTAssertFalse(merged[0].isEnabled)
        XCTAssertTrue(merged[1].isEnabled)
        XCTAssertTrue(merged[2].isEnabled)
    }

    func testMarkdownParserParsesBlocks() {
        let md = """
        # Title

        Intro paragraph.

        ```swift
        let x = 1
        ```

        ---
        """
        let blocks = MarkdownParser.parse(md)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0].diagnosticType, "heading")
        XCTAssertEqual(blocks[1].diagnosticType, "paragraph")
        XCTAssertEqual(blocks[2].diagnosticType, "code")
        XCTAssertEqual(blocks[3].diagnosticType, "divider")
    }

    func testMCPServiceProtocolVersionNegotiationSupport() {
        XCTAssertTrue(MCPService.isSupportedProtocolVersion("2025-11-25"))
        XCTAssertTrue(MCPService.isSupportedProtocolVersion("2025-06-18"))
        XCTAssertTrue(MCPService.isSupportedProtocolVersion("2025-03-26"))
        XCTAssertTrue(MCPService.isSupportedProtocolVersion("2024-11-05"))
        XCTAssertFalse(MCPService.isSupportedProtocolVersion("2023-01-01"))
    }

    func testCanonicalToolSignatureNormalizesJSONKeys() {
        let sig1 = AgentCoordinator.canonicalToolSignature(
            name: "mcp__search",
            argumentsJSON: #"{"b":2,"a":1,"nested":{"y":true,"x":false}}"#
        )
        let sig2 = AgentCoordinator.canonicalToolSignature(
            name: "mcp__search",
            argumentsJSON: #"{"nested": {"x": false, "y": true}, "a": 1, "b": 2}"#
        )
        let sig3 = AgentCoordinator.canonicalToolSignature(
            name: "mcp__search",
            argumentsJSON: #"{"a":2,"b":1}"#
        )
        XCTAssertEqual(sig1, sig2)
        XCTAssertNotEqual(sig1, sig3)
    }

    func testSpilloverThresholdAndPreviewFormatting() {
        XCTAssertEqual(AgentCoordinator.spilloverThresholdCharacters(forInputBudgetTokens: 20_000), 12_000)
        XCTAssertEqual(AgentCoordinator.spilloverThresholdCharacters(forInputBudgetTokens: 100_000), 20_000)
        XCTAssertEqual(AgentCoordinator.spilloverThresholdCharacters(forInputBudgetTokens: 400_000), 40_000)

        let raw = String(repeating: "A", count: 7_000) + "\nMIDDLE\n" + String(repeating: "Z", count: 3_000)
        let formatted = AgentCoordinator.formatSpilloverToolMessage(
            savedPath: "tool_outputs/sample.txt",
            rawOutput: raw,
            lineCount: 3
        )
        XCTAssertTrue(formatted.contains("tool_outputs/sample.txt"))
        XCTAssertTrue(formatted.contains("3 行"))
        XCTAssertTrue(formatted.contains("AAAAAA"))
        XCTAssertTrue(formatted.contains("ZZZZZZ"))
        XCTAssertFalse(formatted.contains("MIDDLE"))
    }

    func testOpenAISettingsMaxAgentStepsClamping() throws {
        let low = OpenAISettings(maxAgentSteps: 2)
        XCTAssertEqual(low.maxAgentSteps, 10)

        let high = OpenAISettings(maxAgentSteps: 999)
        XCTAssertEqual(high.maxAgentSteps, 100)

        let mid = OpenAISettings(maxAgentSteps: 65)
        XCTAssertEqual(mid.maxAgentSteps, 65)

        let legacyJSON = Data(#"{"baseURL":"https://api.openai.com/v1","apiKey":"sk-test","model":"gpt-4o"}"#.utf8)
        let decoded = try JSONDecoder().decode(OpenAISettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.maxAgentSteps, 50)
        XCTAssertEqual(decoded.protocolMode, .auto)
        XCTAssertEqual(decoded.reasoningEffort, .auto)
    }

    func testProtocolModeAndReasoningEffortResolution() {
        let anthropicSettings = OpenAISettings(baseURL: "https://api.anthropic.com/v1")
        XCTAssertEqual(anthropicSettings.resolvedProtocolMode(), .anthropicMessages)

        let responsesSettings = OpenAISettings(baseURL: "https://api.openai.com/v1/responses")
        XCTAssertEqual(responsesSettings.resolvedProtocolMode(), .openAIResponses)

        var forcedAnthropic = OpenAISettings(baseURL: "https://relay.example.com/v1")
        forcedAnthropic.protocolMode = .anthropicMessages
        XCTAssertEqual(forcedAnthropic.resolvedProtocolMode(), .anthropicMessages)

        XCTAssertTrue(OpenAIService.shouldOmitTemperature(modelName: "o3-mini"))
        XCTAssertTrue(OpenAIService.shouldOmitTemperature(modelName: "o1"))
        XCTAssertFalse(OpenAIService.shouldOmitTemperature(modelName: "gpt-4o"))
    }

    func testBilingualMCPToolDiscoveryAndTrailingReminder() {
        let tools = [
            PreparedMCPTool(
                name: "m1_create_issue",
                originalName: "create_issue",
                serverId: "s1",
                serverName: "GitHub",
                description: "Create a new GitHub issue",
                definition: [
                    "type": "function",
                    "function": ["name": "m1_create_issue", "parameters": ["type": "object"]]
                ],
                estimatedSchemaTokens: 50
            ),
            PreparedMCPTool(
                name: "m1_search_files",
                originalName: "search_files",
                serverId: "s1",
                serverName: "FS",
                description: "Search local files by keyword",
                definition: [
                    "type": "function",
                    "function": ["name": "m1_search_files", "parameters": ["type": "object"]]
                ],
                estimatedSchemaTokens: 50
            )
        ]

        let cnIssue = MCPToolDiscovery.selectTools(query: "创建问题", allTools: tools, existingTools: [])
        XCTAssertEqual(cnIssue.newlyLoaded.first?.name, "m1_create_issue")

        let reminder = OpenAIService.composeTrailingReminder(
            contextNotice: "Pruned earlier turns",
            dynamicReminder: "Workspace changed"
        )
        XCTAssertNotNil(reminder)
        XCTAssertTrue(reminder?.hasPrefix("<system-reminder>") == true)
        XCTAssertTrue(reminder?.contains("Workspace changed") == true)
    }

    func testMCPToolOutputExtractsTextAndImagesAndRetryClassification() {
        let payload: [String: Any] = [
            "content": [
                ["type": "text", "text": "Captured page"],
                ["type": "image", "data": "AQID", "mimeType": "image/png"]
            ]
        ]
        let parsed = MCPService.extractToolOutput(from: payload)
        XCTAssertEqual(parsed.text, "Captured page")
        XCTAssertEqual(parsed.images.count, 1)
        XCTAssertEqual(parsed.images[0].mimeType, "image/png")
        XCTAssertEqual(parsed.images[0].base64Data, "AQID")

        XCTAssertTrue(OpenAIService.isRetryableHTTPStatus(429))
        XCTAssertTrue(OpenAIService.isRetryableHTTPStatus(503))
        XCTAssertFalse(OpenAIService.isRetryableHTTPStatus(400))
    }

    func testMediaStorageExternalizesAndCleansUpAttachment() {
        let sampleData = Data([0x89, 0x50, 0x4E, 0x47])
        let b64 = sampleData.base64EncodedString()
        var att = ChatAttachment(
            id: "media_test_1",
            kind: .image,
            fileName: "shot.png",
            mimeType: "image/png",
            fileSize: sampleData.count,
            imageDataBase64: b64
        )
        let migrated = MediaStorageManager.shared.externalizeAttachment(&att, conversationId: "conv_media_test")
        XCTAssertTrue(migrated)
        XCTAssertNil(att.imageDataBase64)
        XCTAssertNotNil(att.localMediaFileName)
        XCTAssertTrue(att.hasImagePayload)
        XCTAssertEqual(att.resolvedMediaData(), sampleData)
        MediaStorageManager.shared.deleteMediaForConversation("conv_media_test")
    }

    func testContextPrunerFoldsLargeDuplicateAndStaleExternalMCPOutputsOnly() {
        let settings = OpenAISettings(modelName: "gpt-4o", contextWindowTokens: 1_000_000)
        let bigFileV1 = String(repeating: "const line = 'version 1 payload';\n", count: 160) // > 4000 chars
        let bigFileV2 = String(repeating: "const line = 'version 2 payload';\n", count: 160)
        let smallResult = "short mcp status ok"

        let callRead1 = ToolCallItem(
            id: "c_read_1",
            name: "github_get_file_contents",
            arguments: "{\"repo\":\"OpenMCP\",\"owner\":\"Wu2200\",\"path\":\"Sources/App.swift\"}"
        )
        let callSmall1 = ToolCallItem(
            id: "c_small_1",
            name: "github_get_me",
            arguments: "{}"
        )
        let callRead2 = ToolCallItem(
            id: "c_read_2",
            name: "github_get_file_contents",
            arguments: "{\"path\":\"Sources/App.swift\",\"owner\":\"Wu2200\",\"repo\":\"OpenMCP\"}"
        )
        let callSmall2 = ToolCallItem(
            id: "c_small_2",
            name: "github_get_me",
            arguments: "{}"
        )
        let callEdit = ToolCallItem(
            id: "c_edit_1",
            name: "github_push_files",
            arguments: "{\"owner\":\"Wu2200\",\"repo\":\"OpenMCP\",\"branch\":\"main\",\"files\":[{\"path\":\"Sources/Other.swift\",\"content\":\"new\"}],\"message\":\"update\"}"
        )
        let callReadOther = ToolCallItem(
            id: "c_read_other",
            name: "github_get_file_contents",
            arguments: "{\"owner\":\"Wu2200\",\"repo\":\"OpenMCP\",\"path\":\"Sources/Other.swift\"}"
        )

        let messages: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "Read files"),
            ChatMessage(id: "a1", role: .assistant, content: "", toolCalls: [callRead1, callSmall1, callReadOther]),
            ChatMessage(id: "t1", role: .tool, content: bigFileV1, toolCallId: "c_read_1"),
            ChatMessage(id: "t_small_1", role: .tool, content: smallResult, toolCallId: "c_small_1"),
            ChatMessage(id: "t_other", role: .tool, content: bigFileV1, toolCallId: "c_read_other"),
            ChatMessage(id: "a2", role: .assistant, content: "Checked."),
            ChatMessage(id: "u2", role: .user, content: "Read again and edit other"),
            ChatMessage(id: "a3", role: .assistant, content: "", toolCalls: [callRead2, callSmall2, callEdit]),
            ChatMessage(id: "t2", role: .tool, content: bigFileV2, toolCallId: "c_read_2"),
            ChatMessage(id: "t_small_2", role: .tool, content: smallResult, toolCallId: "c_small_2"),
            ChatMessage(id: "t_edit", role: .tool, content: "Updated file", toolCallId: "c_edit_1")
        ]

        let plan = ContextPruner.prepare(settings: settings, messages: messages, tools: nil)
        let byId = Dictionary(uniqueKeysWithValues: plan.messages.map { ($0.id, $0.content) })

        // 大体积同参数重复读取（即便 JSON key 顺序不同）：旧结果被折叠，最新结果完整保留
        XCTAssertTrue(byId["t1"]?.hasPrefix("[已折叠重复工具输出：") == true)
        XCTAssertEqual(byId["t2"], bigFileV2)
        // 小体积重复调用：保持原样不改写，避免无谓破坏 Prefix Cache
        XCTAssertEqual(byId["t_small_1"], smallResult)
        // 远端同路径文件被写入修改后：此前的大体积读取快照自动折叠
        XCTAssertTrue(byId["t_other"]?.hasPrefix("[已折叠过时远端文件读取：") == true)
    }

    func testFinalizeMessagesOnUserStopPreservesPartialOutputAndClosesExecutingTools() {
        let start = Date(timeIntervalSince1970: 1_000)
        let stopTime = Date(timeIntervalSince1970: 1_005)

        // 1. 有流式正文与思考时保留内容并记录时长
        var messagesWithPartial: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "Explain Swift actors"),
            ChatMessage(id: "a1", role: .assistant, content: "", reasoningContent: nil, toolCalls: nil)
        ]
        let partialOutcome = AgentCoordinator.finalizeMessagesOnUserStop(
            messages: &messagesWithPartial,
            generatedIds: ["a1"],
            activeMessageId: "a1",
            partialText: "Swift actors isolate mutable state",
            partialReasoning: "Need a clear summary",
            partialReasoningDuration: 1.8,
            turnStartDate: start,
            now: stopTime
        )
        XCTAssertTrue(partialOutcome.didMutate)
        XCTAssertFalse(partialOutcome.removedEmptyPlaceholder)
        XCTAssertEqual(partialOutcome.keptCount, 1)
        XCTAssertEqual(messagesWithPartial.count, 2)
        XCTAssertEqual(messagesWithPartial[1].content, "Swift actors isolate mutable state")
        XCTAssertEqual(messagesWithPartial[1].reasoningContent, "Need a clear summary")
        XCTAssertEqual(messagesWithPartial[1].reasoningDuration, 1.8)
        XCTAssertEqual(messagesWithPartial[1].generationDuration, 5.0)

        // 2. 尚无任何内容时仅移除空白占位消息，不误删前序步骤
        var messagesWithEmptyStep2: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "Search"),
            ChatMessage(id: "a1", role: .assistant, content: "Checking...", toolCalls: [
                ToolCallItem(id: "call_1", name: "lookup", arguments: "{}", result: "ok", isExecuting: false)
            ]),
            ChatMessage(id: "t1", role: .tool, content: "ok", toolCallId: "call_1"),
            ChatMessage(id: "a2", role: .assistant, content: "")
        ]
        let emptyOutcome = AgentCoordinator.finalizeMessagesOnUserStop(
            messages: &messagesWithEmptyStep2,
            generatedIds: ["a1", "t1", "a2"],
            activeMessageId: "a2",
            partialText: "   ",
            partialReasoning: "",
            partialReasoningDuration: nil,
            turnStartDate: start,
            now: stopTime
        )
        XCTAssertTrue(emptyOutcome.removedEmptyPlaceholder)
        XCTAssertEqual(emptyOutcome.keptCount, 2)
        XCTAssertEqual(messagesWithEmptyStep2.map(\.id), ["u1", "a1", "t1"])

        // 3. 工具执行中被手动停止：保留 assistant 消息、终止 isExecuting 并补齐缺失的 tool 响应
        var messagesWithRunningTool: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "Run tool"),
            ChatMessage(id: "a1", role: .assistant, content: "Calling tool", toolCalls: [
                ToolCallItem(id: "call_run", name: "fetch_data", arguments: "{}", isExecuting: true)
            ])
        ]
        let toolOutcome = AgentCoordinator.finalizeMessagesOnUserStop(
            messages: &messagesWithRunningTool,
            generatedIds: ["a1"],
            activeMessageId: "a1",
            partialText: "Calling tool",
            partialReasoning: "",
            partialReasoningDuration: nil,
            turnStartDate: start,
            now: stopTime
        )
        XCTAssertTrue(toolOutcome.didMutate)
        XCTAssertEqual(messagesWithRunningTool.count, 3)
        XCTAssertEqual(messagesWithRunningTool[1].toolCalls?.first?.isExecuting, false)
        XCTAssertEqual(messagesWithRunningTool[1].toolCalls?.first?.error, "用户已手动停止")
        XCTAssertEqual(messagesWithRunningTool[2].role, .tool)
        XCTAssertEqual(messagesWithRunningTool[2].toolCallId, "call_run")
    }

    func testTruncateMessagesForRetryWithCompactionCheckpoint() {
        // 1. 重试较早压缩点之后的 assistant 消息：先前在 removeSubrange 后访问 messages[idx] 会越界崩溃
        var msgs1: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "first"),
            ChatMessage(id: "a1", role: .assistant, content: "first reply"),
            ChatMessage(id: "u2", role: .user, content: "second"),
            ChatMessage(id: "a2", role: .assistant, content: "second reply")
        ]
        var cp1: CompactionCheckpoint? = CompactionCheckpoint(
            compactedThroughMessageId: "a1",
            compactedMessageCount: 2,
            summaryContent: "summary"
        )
        XCTAssertTrue(AgentCoordinator.truncateMessagesForRetry(
            messages: &msgs1,
            compactionCheckpoint: &cp1,
            messageId: "a2"
        ))
        XCTAssertEqual(msgs1.map(\.id), ["u1", "a1", "u2"])
        XCTAssertNotNil(cp1)

        // 2. 重试的 assistant 所属 user 恰好位于压缩点处（或更早）：清空失效压缩点且不越界
        var msgs2 = msgs1 + [ChatMessage(id: "a2", role: .assistant, content: "second reply")]
        var cp2: CompactionCheckpoint? = CompactionCheckpoint(
            compactedThroughMessageId: "u2",
            compactedMessageCount: 3,
            summaryContent: "summary"
        )
        XCTAssertTrue(AgentCoordinator.truncateMessagesForRetry(
            messages: &msgs2,
            compactionCheckpoint: &cp2,
            messageId: "a2"
        ))
        XCTAssertEqual(msgs2.map(\.id), ["u1", "a1", "u2"])
        XCTAssertNil(cp2)

        // 3. 重试无前置 user 的 assistant 消息：删除 idx..<count 且保留仍存在的更早压缩点
        var msgs3: [ChatMessage] = [
            ChatMessage(id: "s0", role: .assistant, content: "orphan 0"),
            ChatMessage(id: "s1", role: .assistant, content: "orphan 1")
        ]
        var cp3: CompactionCheckpoint? = CompactionCheckpoint(
            compactedThroughMessageId: "s0",
            compactedMessageCount: 1,
            summaryContent: "summary"
        )
        XCTAssertTrue(AgentCoordinator.truncateMessagesForRetry(
            messages: &msgs3,
            compactionCheckpoint: &cp3,
            messageId: "s1"
        ))
        XCTAssertEqual(msgs3.map(\.id), ["s0"])
        XCTAssertNotNil(cp3)
    }
}
