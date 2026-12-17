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
}
