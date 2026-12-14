import Foundation
import SwiftUI
import Combine

@MainActor
final class StreamingTurnState: ObservableObject {
    @Published var activeMessageId: String? = nil
    @Published var displayedText: String = ""
    @Published var displayedReasoning: String = ""
    @Published var isStreamingReasoning: Bool = false
    @Published private(set) var activeReasoningStartTime: Date? = nil

    var isScrollInteracting: Bool { false }

    private var targetText: String = ""
    private var targetReasoning: String = ""
    private var lastCommittedTextUTF8Count: Int = 0
    private var lastCommittedReasoningUTF8Count: Int = 0
    private var isStreamComplete: Bool = false
    private var isUserScrolling: Bool = false
    private var reasoningEndTime: Date? = nil
    private var flushTimer: Timer? = nil

    private static let chunkFlushInterval: TimeInterval = 0.05

    var currentStepReasoningDuration: TimeInterval? {
        guard let start = activeReasoningStartTime else { return nil }
        let end = reasoningEndTime ?? Date()
        return max(0.1, end.timeIntervalSince(start))
    }

    func begin(messageId: String) {
        stopFlushTimer()
        targetText = ""
        targetReasoning = ""
        lastCommittedTextUTF8Count = 0
        lastCommittedReasoningUTF8Count = 0
        isStreamComplete = false
        reasoningEndTime = nil

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeMessageId = messageId
            displayedText = ""
            displayedReasoning = ""
            isStreamingReasoning = false
            activeReasoningStartTime = nil
        }
    }

    func setDisplayPaused(_ paused: Bool) {}

    func setUserScrolling(_ scrolling: Bool) {
        guard isUserScrolling != scrolling else { return }
        isUserScrolling = scrolling
        if scrolling {
            stopFlushTimer()
        } else if lastCommittedTextUTF8Count != targetText.utf8.count || lastCommittedReasoningUTF8Count != targetReasoning.utf8.count {
            flushAccumulatedChunks()
        }
    }

    func pushPartialText(_ newText: String) {
        if activeReasoningStartTime != nil && reasoningEndTime == nil && !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reasoningEndTime = Date()
        }
        guard targetText.utf8.count != newText.utf8.count || targetText != newText else { return }
        targetText = newText
        guard !isUserScrolling else { return }

        if lastCommittedTextUTF8Count == 0 && !newText.isEmpty {
            flushAccumulatedChunks()
            return
        }
        if isStreamingReasoning {
            commitDisplayed(text: nil, reasoning: nil, streamingReasoning: false)
        }
        ensureFlushTimer()
    }

    func pushPartialReasoning(_ newReasoning: String) {
        if activeReasoningStartTime == nil && !newReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                activeReasoningStartTime = Date()
            }
        }
        guard targetReasoning.utf8.count != newReasoning.utf8.count || targetReasoning != newReasoning else { return }
        targetReasoning = newReasoning
        guard !isUserScrolling else { return }

        if lastCommittedReasoningUTF8Count == 0 && !newReasoning.isEmpty {
            flushAccumulatedChunks()
            return
        }
        ensureFlushTimer()
    }

    private func ensureFlushTimer() {
        guard !isUserScrolling, flushTimer == nil else { return }
        let timer = Timer(timeInterval: Self.chunkFlushInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickFlush()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        flushTimer = timer
    }

    private func stopFlushTimer() {
        flushTimer?.invalidate()
        flushTimer = nil
    }

    private func tickFlush() {
        flushAccumulatedChunks()
        if lastCommittedTextUTF8Count == targetText.utf8.count && lastCommittedReasoningUTF8Count == targetReasoning.utf8.count {
            stopFlushTimer()
        }
    }

    private func flushAccumulatedChunks() {
        let targetTextBytes = targetText.utf8.count
        let targetReasoningBytes = targetReasoning.utf8.count

        let nextText: String? = (lastCommittedTextUTF8Count != targetTextBytes) ? targetText : nil
        let nextReasoning: String? = (lastCommittedReasoningUTF8Count != targetReasoningBytes) ? targetReasoning : nil

        if nextText != nil {
            lastCommittedTextUTF8Count = targetTextBytes
        }
        if nextReasoning != nil {
            lastCommittedReasoningUTF8Count = targetReasoningBytes
        }

        let nextStreamingReasoning = (targetTextBytes == 0 && targetReasoningBytes > 0 && !isStreamComplete)
        if nextText != nil || nextReasoning != nil || isStreamingReasoning != nextStreamingReasoning {
            commitDisplayed(text: nextText, reasoning: nextReasoning, streamingReasoning: nextStreamingReasoning)
        }
    }

    private func commitDisplayed(text: String?, reasoning: String?, streamingReasoning: Bool?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let text = text, displayedText != text {
                displayedText = text
            }
            if let reasoning = reasoning, displayedReasoning != reasoning {
                displayedReasoning = reasoning
            }
            if let streamingReasoning = streamingReasoning, isStreamingReasoning != streamingReasoning {
                isStreamingReasoning = streamingReasoning
            }
        }
    }

    func prepareForContinuation() {
        isStreamComplete = false
    }

    func finishImmediate(with finalText: String, finalReasoning: String? = nil) {
        stopFlushTimer()
        if activeReasoningStartTime != nil && reasoningEndTime == nil {
            reasoningEndTime = Date()
        }
        targetText = finalText
        lastCommittedTextUTF8Count = finalText.utf8.count
        if let finalReasoning = finalReasoning {
            targetReasoning = finalReasoning
            lastCommittedReasoningUTF8Count = finalReasoning.utf8.count
        }
        isStreamComplete = true
        commitDisplayed(text: finalText, reasoning: finalReasoning, streamingReasoning: false)
    }

    func reset() {
        stopFlushTimer()
        targetText = ""
        targetReasoning = ""
        lastCommittedTextUTF8Count = 0
        lastCommittedReasoningUTF8Count = 0
        isStreamComplete = false
        isUserScrolling = false
        reasoningEndTime = nil

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeMessageId = nil
            displayedText = ""
            displayedReasoning = ""
            isStreamingReasoning = false
            activeReasoningStartTime = nil
        }
    }
}

@MainActor
final class GenerationActivityTracker: ObservableObject {
    static let shared = GenerationActivityTracker()

    @Published private(set) var labels: [String: String] = [:]

    func set(_ label: String?, for conversationId: String) {
        if let label = label, !label.isEmpty {
            guard labels[conversationId] != label else { return }
            labels[conversationId] = label
        } else {
            guard labels[conversationId] != nil else { return }
            labels.removeValue(forKey: conversationId)
        }
    }
}

@MainActor
class AgentCoordinator: ObservableObject {
    @Published var isGenerating: Bool = false {
        didSet {
            publishActivity(isGenerating ? (statusText.isEmpty ? "等待响应" : statusText) : nil)
        }
    }
    @Published var statusText: String = "" {
        didSet {
            publishActivity(isGenerating && !statusText.isEmpty ? statusText : nil)
        }
    }
    @Published var errorMessage: String? = nil
    @Published var thinkingStartTime: Date? = nil

    let streamingState = StreamingTurnState()

    private var generationTask: Task<Void, Never>? = nil
    private var activeGenerationToken: UUID? = nil
    private var activeConversationId: String? = nil
    private var activeTurnId: String? = nil
    private var activeTurnPrompt: String? = nil
    private var currentRunGeneratedMessageIds: Set<String> = []
    private var isCancelledByUser: Bool = false
    private var lastContextStreamUpdateTime: CFAbsoluteTime = 0
    private static var activeCoordinators: [String: AgentCoordinator] = [:]

    static func coordinator(for conversationId: String) -> AgentCoordinator {
        activeCoordinators[conversationId] ?? AgentCoordinator()
    }

    private static func readableToolName(_ rawName: String) -> String {
        let parts = rawName.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            let prefix = parts[0]
            if prefix.count == 6, prefix.allSatisfy({ $0.isHexDigit }) {
                return String(parts[1])
            }
            if prefix.count == 7, prefix.first == "m", prefix.dropFirst().allSatisfy({ $0.isHexDigit }) {
                return String(parts[1])
            }
        }
        return rawName
    }

    private func publishActivity(_ label: String?) {
        guard let conversationId = activeConversationId else { return }
        GenerationActivityTracker.shared.set(label, for: conversationId)
    }

    private func retainForActiveGeneration(_ conversationId: String) {
        Self.activeCoordinators[conversationId] = self
    }

    private func releaseAfterGeneration(_ conversationId: String?) {
        guard let conversationId = conversationId,
              Self.activeCoordinators[conversationId] === self else { return }
        Self.activeCoordinators.removeValue(forKey: conversationId)
    }

    private func completeGenerationTask(token: UUID, conversationId: String) {
        guard activeGenerationToken == token else { return }
        activeGenerationToken = nil
        generationTask = nil
        if !isGenerating {
            releaseAfterGeneration(conversationId)
        }
    }

    func startSendMessage(
        conversationId: String,
        userPrompt: String,
        attachments: [ChatAttachment] = [],
        settings: OpenAISettings,
        servers: [MCPServer]
    ) {
        let trimmed = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard DataStorage.shared.conversations.contains(where: { $0.id == conversationId }) else { return }
        guard activeGenerationToken == nil, !isGenerating else { return }
        let sendStartDate = Date()
        let token = UUID()
        activeGenerationToken = token
        retainForActiveGeneration(conversationId)
        generationTask = Task { @MainActor in
            defer { completeGenerationTask(token: token, conversationId: conversationId) }
            await sendMessage(
                conversationId: conversationId,
                userPrompt: userPrompt,
                attachments: attachments,
                settings: settings,
                servers: servers,
                turnStartDate: sendStartDate
            )
        }
    }

    func startRetryFromMessage(
        conversationId: String,
        messageId: String,
        newPrompt: String? = nil,
        settings: OpenAISettings,
        servers: [MCPServer]
    ) {
        guard let conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }),
              conversation.messages.contains(where: { $0.id == messageId }) else { return }
        guard activeGenerationToken == nil, !isGenerating else { return }
        let retryStartDate = Date()
        let token = UUID()
        activeGenerationToken = token
        retainForActiveGeneration(conversationId)
        generationTask = Task { @MainActor in
            defer { completeGenerationTask(token: token, conversationId: conversationId) }
            await retryFromMessage(
                conversationId: conversationId,
                messageId: messageId,
                newPrompt: newPrompt,
                settings: settings,
                servers: servers,
                turnStartDate: retryStartDate
            )
        }
    }

    func stopGeneration() {
        guard isGenerating else { return }
        isCancelledByUser = true
        activeGenerationToken = nil
        generationTask?.cancel()
        generationTask = nil

        let convId = activeConversationId
        let currentTurnId = activeTurnId
        let currentTurnPrompt = activeTurnPrompt
        let partialLength = streamingState.displayedText.count
        let idsToDelete = currentRunGeneratedMessageIds
        currentRunGeneratedMessageIds.removeAll()
        streamingState.reset()

        AppLogManager.shared.log(
            category: .aiStop,
            level: .info,
            title: "用户手动停止输出",
            summary: "已清理本轮生成消息 (\(idsToDelete.count) 条)，停止前已显示 \(partialLength) 字",
            conversationId: convId,
            turnId: currentTurnId,
            turnPrompt: currentTurnPrompt
        )

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let convId = convId, !idsToDelete.isEmpty {
                DataStorage.shared.deleteMessageTurn(conversationId: convId, messageIds: Array(idsToDelete))
            }
            if let convId = convId {
                ContextTokenStore.shared.endLiveSession(conversationId: convId)
            }
            isGenerating = false
            thinkingStartTime = nil
            statusText = ""
            errorMessage = nil
        }
        lastContextStreamUpdateTime = 0
        releaseAfterGeneration(convId)
        activeConversationId = nil
        activeTurnId = nil
        activeTurnPrompt = nil
    }

    func sendMessage(
        conversationId: String,
        userPrompt: String,
        attachments: [ChatAttachment] = [],
        settings: OpenAISettings,
        servers: [MCPServer],
        turnStartDate: Date = Date()
    ) async {
        let trimmed = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }

        var finalContent = trimmed
        var finalAttachments = attachments

        if ChatAttachment.shouldPackageAsLongText(trimmed) {
            let packaged = ChatAttachment.makeLongTextAttachment(from: trimmed)
            finalAttachments.append(packaged)
            finalContent = ""
        }

        let userMsg = ChatMessage(
            role: .user,
            content: finalContent,
            attachments: finalAttachments.isEmpty ? nil : finalAttachments
        )
        conversation.messages.append(userMsg)
        conversation.updatedAt = Date()

        if conversation.messages.filter({ $0.role == .user }).count == 1 && conversation.title == "新对话" {
            if !trimmed.isEmpty {
                let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
                conversation.title = String(firstLine.prefix(18))
            } else if let firstAtt = finalAttachments.first {
                conversation.title = String(firstAtt.fileName.prefix(18))
            }
        }
        DataStorage.shared.updateConversation(conversation)

        await runGenerationLoop(conversationId: conversationId, settings: settings, servers: servers, turnStartDate: turnStartDate)
    }

    func retryFromMessage(
        conversationId: String,
        messageId: String,
        newPrompt: String? = nil,
        settings: OpenAISettings,
        servers: [MCPServer],
        turnStartDate: Date = Date()
    ) async {
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }
        guard let idx = conversation.messages.firstIndex(where: { $0.id == messageId }) else { return }

        if conversation.messages[idx].role == .user {
            if let updated = newPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !updated.isEmpty {
                let nonLongAttachments = (conversation.messages[idx].attachments ?? []).filter { $0.kind != .longText }
                if ChatAttachment.shouldPackageAsLongText(updated) {
                    var newAtts = nonLongAttachments
                    newAtts.append(ChatAttachment.makeLongTextAttachment(from: updated))
                    conversation.messages[idx].content = ""
                    conversation.messages[idx].attachments = newAtts
                } else {
                    conversation.messages[idx].content = updated
                    conversation.messages[idx].attachments = nonLongAttachments.isEmpty ? nil : nonLongAttachments
                }
            }
            if idx + 1 < conversation.messages.count {
                conversation.messages.removeSubrange((idx + 1)..<conversation.messages.count)
            }
        } else {
            if let userIdx = conversation.messages[0...idx].lastIndex(where: { $0.role == .user }) {
                if userIdx + 1 < conversation.messages.count {
                    conversation.messages.removeSubrange((userIdx + 1)..<conversation.messages.count)
                }
            } else {
                conversation.messages.removeSubrange(idx..<conversation.messages.count)
            }
        }

        conversation.updatedAt = Date()
        DataStorage.shared.updateConversation(conversation)

        await runGenerationLoop(conversationId: conversationId, settings: settings, servers: servers, turnStartDate: turnStartDate)
    }

    private func runGenerationLoop(
        conversationId: String,
        settings: OpenAISettings,
        servers: [MCPServer],
        turnStartDate: Date
    ) async {
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }
        let effectiveSettings = settings.resolvedSettings(for: conversation)

        let turnId = UUID().uuidString
        let lastUserMsg = conversation.messages.last(where: { $0.role == .user })
        let rawPromptText: String = {
            if let text = lastUserMsg?.content.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            if let firstAtt = lastUserMsg?.attachments?.first {
                if let snippet = firstAtt.textContent?.trimmingCharacters(in: .whitespacesAndNewlines), !snippet.isEmpty {
                    return snippet
                }
                return firstAtt.fileName
            }
            return "对话交互"
        }()
        let turnPrompt = String(rawPromptText.replacingOccurrences(of: "\n", with: " ").prefix(48))

        isCancelledByUser = false
        lastContextStreamUpdateTime = 0
        activeConversationId = conversationId
        activeTurnId = turnId
        activeTurnPrompt = turnPrompt
        currentRunGeneratedMessageIds.removeAll()
        errorMessage = nil
        isGenerating = true
        thinkingStartTime = turnStartDate
        statusText = "等待响应"

        let prepared = OpenAIService.shared.prepareTools(servers: servers)
        let availableMCPTools = prepared.tools
        let toolServerMap = prepared.serverMap
        let contextLimit = max(4_096, effectiveSettings.contextWindowTokens)
        let outputReserve = max(512, min(contextLimit / 10, 8_192))
        let inputBudget = max(1, contextLimit - outputReserve)
        let useDiscovery = MCPToolDiscovery.shouldUseDiscovery(tools: availableMCPTools, inputBudgetTokens: inputBudget)
        let toolCatalogNotice = useDiscovery ? MCPToolDiscovery.catalogNotice(for: availableMCPTools) : nil
        var selectedMCPTools: [[String: Any]] = useDiscovery ? [] : availableMCPTools.map(\.definition)
        var exposedToolNames = Set(selectedMCPTools.compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        })
        var discoveryAttempts = 0
        var requestMessages = conversation.messages
        var stepIndex = 0

        while true {
            if isCancelledByUser || Task.isCancelled {
                return
            }
            stepIndex += 1
            let contextMessages = requestMessages
            let requestTools: [[String: Any]]? = {
                guard !availableMCPTools.isEmpty else { return nil }
                var tools = selectedMCPTools
                if useDiscovery && discoveryAttempts < MCPToolDiscovery.maximumSearchRounds {
                    tools.append(MCPToolDiscovery.definition)
                }
                return tools.isEmpty ? nil : tools
            }()
            let placeholderMsg = ChatMessage(
                role: .assistant,
                content: "",
                reasoningContent: nil,
                toolCalls: nil
            )
            currentRunGeneratedMessageIds.insert(placeholderMsg.id)
            streamingState.begin(messageId: placeholderMsg.id)

            conversation.messages.append(placeholderMsg)
            let msgIndex = conversation.messages.count - 1
            DataStorage.shared.updateConversation(conversation, persistImmediately: false)

            do {
                let (content, reasoning, toolCalls) = try await OpenAIService.shared.streamChatCompletion(
                    settings: effectiveSettings,
                    messages: contextMessages,
                    tools: requestTools,
                    extraSystemNotice: toolCatalogNotice,
                    conversationId: conversationId,
                    conversationTitle: conversation.title,
                    turnId: turnId,
                    turnPrompt: turnPrompt,
                    stepIndex: stepIndex,
                    onPartialUpdate: { [weak self] partialText in
                        guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                        if !partialText.isEmpty && self.statusText != "输出中" {
                            self.statusText = "输出中"
                        }
                        self.streamingState.pushPartialText(partialText)
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - self.lastContextStreamUpdateTime >= 0.2 {
                            self.lastContextStreamUpdateTime = now
                            ContextTokenStore.shared.updateStreamingOutput(
                                conversationId: conversationId,
                                settings: effectiveSettings,
                                partialText: partialText
                            )
                        }
                    },
                    onReasoningUpdate: { [weak self] partialReasoning in
                        guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                        if !partialReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.statusText != "深度思考中" {
                            self.statusText = "深度思考中"
                        }
                        self.streamingState.pushPartialReasoning(partialReasoning)
                    },
                    onContextTokenEvent: { [weak self] event in
                        guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                        switch event {
                        case .requestPrepared(let estimatedInput, let schemaTokens, let inputBudget, let contextWindow, let didPrune):
                            self.lastContextStreamUpdateTime = CFAbsoluteTimeGetCurrent()
                            ContextTokenStore.shared.handleRequestPrepared(
                                conversationId: conversationId,
                                settings: effectiveSettings,
                                estimatedInputTokens: estimatedInput,
                                toolSchemaTokens: schemaTokens,
                                inputBudgetTokens: inputBudget,
                                contextWindowTokens: contextWindow,
                                didPrune: didPrune
                            )
                        case .usageReceived(let promptTokens, let sentEstimated, let outputContent, let outputReasoning, let outputToolCalls, let completionTokens):
                            ContextTokenStore.shared.handleUsageReceived(
                                conversationId: conversationId,
                                conversation: conversation,
                                settings: effectiveSettings,
                                servers: servers,
                                promptTokens: promptTokens,
                                sentEstimatedInputTokens: sentEstimated,
                                outputContent: outputContent,
                                outputReasoning: outputReasoning,
                                outputToolCalls: outputToolCalls,
                                serverCompletionTokens: completionTokens
                            )
                        }
                    }
                )

                if isCancelledByUser || Task.isCancelled {
                    return
                }

                let finalText = content ?? ""
                streamingState.finishImmediate(with: finalText, finalReasoning: reasoning)

                conversation.messages[msgIndex].content = finalText
                conversation.messages[msgIndex].reasoningContent = reasoning
                if let r = reasoning, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    conversation.messages[msgIndex].reasoningDuration = streamingState.currentStepReasoningDuration
                }
                DataStorage.shared.updateConversation(conversation, persistImmediately: false)
                ContextTokenStore.shared.updateStreamingOutput(
                    conversationId: conversationId,
                    settings: effectiveSettings,
                    partialText: finalText
                )

                if let calls = toolCalls, !calls.isEmpty {
                    let requestAssistantMessage = ChatMessage(
                        role: .assistant,
                        content: finalText,
                        reasoningContent: reasoning,
                        toolCalls: calls
                    )
                    let discoveryCalls = calls.filter { MCPToolDiscovery.isDiscoveryCall(name: $0.name) }
                    let actualCalls = calls.filter { !MCPToolDiscovery.isDiscoveryCall(name: $0.name) }
                    var requestResultsByCallId: [String: ChatMessage] = [:]

                    if let discoveryCall = discoveryCalls.first {
                        statusText = "检索相关工具中"
                        discoveryAttempts = min(
                            MCPToolDiscovery.maximumSearchRounds,
                            discoveryAttempts + discoveryCalls.count
                        )
                        let query = MCPToolDiscovery.query(from: discoveryCall.arguments)
                        let selection = MCPToolDiscovery.selectTools(
                            query: query,
                            allTools: availableMCPTools,
                            existingTools: selectedMCPTools
                        )
                        selectedMCPTools = selection.selected
                        for tool in selectedMCPTools {
                            if let name = (tool["function"] as? [String: Any])?["name"] as? String {
                                exposedToolNames.insert(name)
                            }
                        }
                        requestResultsByCallId[discoveryCall.id] = ChatMessage(
                            role: .tool,
                            content: MCPToolDiscovery.result(
                                query: query,
                                newlyLoaded: selection.newlyLoaded,
                                selectedTools: selectedMCPTools,
                                allTools: availableMCPTools
                            ),
                            toolCallId: discoveryCall.id
                        )
                        for extraCall in discoveryCalls.dropFirst() {
                            requestResultsByCallId[extraCall.id] = ChatMessage(
                                role: .tool,
                                content: "本轮已处理一个工具搜索请求；如需其他工具，请在下一轮继续搜索。",
                                toolCallId: extraCall.id
                            )
                        }
                    }

                    var executingCalls = actualCalls.map { call -> ToolCallItem in
                        var item = call
                        item.isExecuting = true
                        return item
                    }
                    conversation.messages[msgIndex].toolCalls = executingCalls.isEmpty ? nil : executingCalls
                    if !executingCalls.isEmpty {
                        DataStorage.shared.updateConversation(conversation, persistImmediately: false)
                    }

                    for i in executingCalls.indices {
                        if isCancelledByUser || Task.isCancelled {
                            return
                        }
                        let call = executingCalls[i]
                        statusText = "调用工具: \(Self.readableToolName(call.name))"

                        var toolOutput = ""
                        if let mapping = toolServerMap[call.name] {
                            let currentSelectedNames = Set(selectedMCPTools.compactMap {
                                ($0["function"] as? [String: Any])?["name"] as? String
                            })
                            if !currentSelectedNames.contains(call.name),
                               let preparedTool = availableMCPTools.first(where: { $0.name == call.name }) {
                                exposedToolNames.insert(preparedTool.name)
                                selectedMCPTools.append(preparedTool.definition)
                                if selectedMCPTools.count > MCPToolDiscovery.maxSelectedTools {
                                    selectedMCPTools = Array(selectedMCPTools.suffix(MCPToolDiscovery.maxSelectedTools))
                                }
                            }
                            let callStart = CFAbsoluteTimeGetCurrent()
                            do {
                                toolOutput = try await MCPService.shared.callTool(
                                    server: mapping.server,
                                    rawName: mapping.originalToolName,
                                    argumentsJSON: call.arguments
                                )
                                let duration = CFAbsoluteTimeGetCurrent() - callStart
                                executingCalls[i].result = toolOutput
                                executingCalls[i].durationSeconds = duration
                                let callElapsed = String(format: "%.2fs", duration)
                                AppLogManager.shared.logToolCall(
                                    conversationId: conversationId,
                                    conversationTitle: conversation.title,
                                    turnId: turnId,
                                    turnPrompt: turnPrompt,
                                    stepIndex: stepIndex,
                                    toolName: mapping.originalToolName,
                                    serverName: mapping.server.name,
                                    elapsed: callElapsed,
                                    isSuccess: true,
                                    summary: "服务: \(mapping.server.name) · 耗时: \(callElapsed) · 返回: \(toolOutput.count) 字",
                                    arguments: call.arguments,
                                    outputPreview: String(toolOutput.prefix(600))
                                )
                            } catch {
                                if isCancelledByUser || Task.isCancelled || error is CancellationError {
                                    return
                                }
                                let duration = CFAbsoluteTimeGetCurrent() - callStart
                                let callElapsed = String(format: "%.2fs", duration)
                                let errStr = "Error: \(error.localizedDescription)"
                                toolOutput = errStr
                                executingCalls[i].error = error.localizedDescription
                                executingCalls[i].result = errStr
                                executingCalls[i].durationSeconds = duration
                                AppLogManager.shared.logToolCall(
                                    conversationId: conversationId,
                                    conversationTitle: conversation.title,
                                    turnId: turnId,
                                    turnPrompt: turnPrompt,
                                    stepIndex: stepIndex,
                                    toolName: mapping.originalToolName,
                                    serverName: mapping.server.name,
                                    elapsed: callElapsed,
                                    isSuccess: false,
                                    summary: "服务: \(mapping.server.name) · 失败: \(error.localizedDescription)",
                                    arguments: call.arguments,
                                    outputPreview: error.localizedDescription
                                )
                            }
                        } else {
                            toolOutput = "Error: 未找到对应的 MCP 工具映射 (\(call.name))"
                            executingCalls[i].error = "未找到工具"
                            executingCalls[i].result = toolOutput
                            AppLogManager.shared.logToolCall(
                                conversationId: conversationId,
                                conversationTitle: conversation.title,
                                turnId: turnId,
                                turnPrompt: turnPrompt,
                                stepIndex: stepIndex,
                                toolName: call.name,
                                serverName: "未知服务",
                                elapsed: "0.00s",
                                isSuccess: false,
                                summary: "未找到对应的 MCP 工具映射",
                                arguments: call.arguments,
                                outputPreview: toolOutput
                            )
                        }

                        if isCancelledByUser || Task.isCancelled {
                            return
                        }

                        executingCalls[i].isExecuting = false
                        conversation.messages[msgIndex].toolCalls = executingCalls

                        let toolMsg = ChatMessage(
                            role: .tool,
                            content: toolOutput,
                            toolCallId: call.id
                        )
                        currentRunGeneratedMessageIds.insert(toolMsg.id)
                        conversation.messages.append(toolMsg)
                        requestResultsByCallId[call.id] = toolMsg
                        DataStorage.shared.updateConversation(conversation, persistImmediately: false)
                        let nextToolsPreview: [[String: Any]]? = {
                            guard !availableMCPTools.isEmpty else { return nil }
                            var tools = selectedMCPTools
                            if useDiscovery && discoveryAttempts < MCPToolDiscovery.maximumSearchRounds {
                                tools.append(MCPToolDiscovery.definition)
                            }
                            return tools.isEmpty ? nil : tools
                        }()
                        ContextTokenStore.shared.refreshBaseline(
                            conversation: conversation,
                            settings: settings,
                            servers: servers,
                            overrideTools: nextToolsPreview,
                            overrideExtraNotice: toolCatalogNotice,
                            persistChanges: false
                        )
                    }

                    requestMessages.append(requestAssistantMessage)
                    for call in calls {
                        if let result = requestResultsByCallId[call.id] {
                            requestMessages.append(result)
                        }
                    }

                    if actualCalls.isEmpty,
                       finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       (reasoning ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       msgIndex < conversation.messages.count {
                        conversation.messages.remove(at: msgIndex)
                        currentRunGeneratedMessageIds.remove(placeholderMsg.id)
                    }
                    DataStorage.shared.updateConversation(conversation, persistImmediately: true)
                    statusText = "等待响应"
                } else {
                    if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stepIndex > 1 {
                        statusText = "生成总结中"
                        streamingState.prepareForContinuation()
                        var recoveryMessages = contextMessages
                        recoveryMessages.append(
                            ChatMessage(
                                role: .user,
                                content: "请基于以上已获取的工具执行结果，直接输出完整的中文分析与总结正文。"
                            )
                        )
                        if let recovered = try? await OpenAIService.shared.streamChatCompletion(
                            settings: effectiveSettings,
                            messages: recoveryMessages,
                            tools: nil,
                            extraSystemNotice: nil,
                            conversationId: conversationId,
                            conversationTitle: conversation.title,
                            turnId: turnId,
                            turnPrompt: turnPrompt,
                            stepIndex: stepIndex + 1,
                            onPartialUpdate: { [weak self] partialText in
                                guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                                if !partialText.isEmpty && self.statusText != "输出中" {
                                    self.statusText = "输出中"
                                }
                                self.streamingState.pushPartialText(partialText)
                                let now = CFAbsoluteTimeGetCurrent()
                                if now - self.lastContextStreamUpdateTime >= 0.2 {
                                    self.lastContextStreamUpdateTime = now
                                    ContextTokenStore.shared.updateStreamingOutput(
                                        conversationId: conversationId,
                                        settings: effectiveSettings,
                                        partialText: partialText
                                    )
                                }
                            },
                            onReasoningUpdate: { [weak self] partialReasoning in
                                guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                                if !partialReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.statusText != "深度思考中" {
                                    self.statusText = "深度思考中"
                                }
                                self.streamingState.pushPartialReasoning(partialReasoning)
                            },
                            onContextTokenEvent: { [weak self] event in
                                guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                                switch event {
                                case .requestPrepared(let estimatedInput, let schemaTokens, let inputBudget, let contextWindow, let didPrune):
                                    self.lastContextStreamUpdateTime = CFAbsoluteTimeGetCurrent()
                                    ContextTokenStore.shared.handleRequestPrepared(
                                        conversationId: conversationId,
                                        settings: effectiveSettings,
                                        estimatedInputTokens: estimatedInput,
                                        toolSchemaTokens: schemaTokens,
                                        inputBudgetTokens: inputBudget,
                                        contextWindowTokens: contextWindow,
                                        didPrune: didPrune
                                    )
                                case .usageReceived(let promptTokens, let sentEstimated, let outputContent, let outputReasoning, let outputToolCalls, let completionTokens):
                                    ContextTokenStore.shared.handleUsageReceived(
                                        conversationId: conversationId,
                                        conversation: conversation,
                                        settings: effectiveSettings,
                                        servers: servers,
                                        promptTokens: promptTokens,
                                        sentEstimatedInputTokens: sentEstimated,
                                        outputContent: outputContent,
                                        outputReasoning: outputReasoning,
                                        outputToolCalls: outputToolCalls,
                                        serverCompletionTokens: completionTokens
                                    )
                                }
                            }
                        ), let recText = recovered.content, !recText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let combinedReasoning = recovered.reasoning ?? reasoning
                            streamingState.finishImmediate(with: recText, finalReasoning: combinedReasoning)
                            conversation.messages[msgIndex].content = recText
                            conversation.messages[msgIndex].reasoningContent = combinedReasoning
                            if let recR = recovered.reasoning, !recR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                conversation.messages[msgIndex].reasoningDuration = streamingState.currentStepReasoningDuration
                            }
                        }
                    }
                    if msgIndex < conversation.messages.count {
                        conversation.messages[msgIndex].generationDuration = max(0.1, Date().timeIntervalSince(turnStartDate))
                    }
                    conversation.updatedAt = Date()
                    DataStorage.shared.updateConversation(conversation, persistImmediately: true)
                    break
                }
            } catch {
                if isCancelledByUser || Task.isCancelled || error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                    return
                }
                streamingState.reset()
                if msgIndex < conversation.messages.count,
                   conversation.messages[msgIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   (conversation.messages[msgIndex].toolCalls ?? []).isEmpty {
                    conversation.messages.remove(at: msgIndex)
                }
                DataStorage.shared.updateConversation(conversation, persistImmediately: true)
                errorMessage = error.localizedDescription
                break
            }
        }

        if !isCancelledByUser && !Task.isCancelled {
            ContextTokenStore.shared.endLiveSession(conversationId: conversationId)
            ContextTokenStore.shared.refreshBaseline(
                conversation: conversation,
                settings: settings,
                servers: servers
            )
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isGenerating = false
                streamingState.reset()
                thinkingStartTime = nil
                statusText = ""
            }
            currentRunGeneratedMessageIds.removeAll()
            releaseAfterGeneration(activeConversationId)
            activeConversationId = nil
            activeTurnId = nil
            activeTurnPrompt = nil
        }
    }
}
