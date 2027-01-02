import Foundation
import SwiftUI
import Combine
import UIKit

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

    func snapshotPartial() -> (text: String, reasoning: String, reasoningDuration: TimeInterval?) {
        let bestText = targetText.isEmpty ? displayedText : targetText
        let bestReasoning = targetReasoning.isEmpty ? displayedReasoning : targetReasoning
        return (bestText, bestReasoning, currentStepReasoningDuration)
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
    @Published var isCompacting: Bool = false
    @Published var compactionProgressText: String? = nil
    @Published var compactionError: String? = nil
    @Published var lastCompactionNotice: String? = nil
    @Published var pendingUserPrompt: PendingUserPrompt? = nil

    let streamingState = StreamingTurnState()

    private var pendingUserPromptContinuation: CheckedContinuation<(value: String, cancelled: Bool, timedOut: Bool), Never>? = nil
    private var pendingUserPromptTimeoutTask: Task<Void, Never>? = nil

    private var generationTask: Task<Void, Never>? = nil
    private var compactionTask: Task<Void, Never>? = nil
    private var activeGenerationToken: UUID? = nil
    private var activeCompactionToken: UUID? = nil
    private var activeConversationId: String? = nil
    private var activeTurnId: String? = nil
    private var activeTurnPrompt: String? = nil
    private var activeTurnStartDate: Date? = nil
    private var currentRunGeneratedMessageIds: Set<String> = []
    private var isCancelledByUser: Bool = false
    private var lastContextStreamUpdateTime: CFAbsoluteTime = 0
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private static var activeCoordinators: [String: AgentCoordinator] = [:]

    static let compactedUserMessageIdPrefix = "compact_user_"
    static let compactedAssistantMessageIdPrefix = "compact_assistant_"

    static func coordinator(for conversationId: String) -> AgentCoordinator {
        activeCoordinators[conversationId] ?? AgentCoordinator()
    }

    func resolvePendingUserPrompt(value: String) {
        pendingUserPromptTimeoutTask?.cancel()
        pendingUserPromptTimeoutTask = nil
        let cont = pendingUserPromptContinuation
        pendingUserPromptContinuation = nil
        pendingUserPrompt = nil
        cont?.resume(returning: (value, false, false))
    }

    func cancelPendingUserPrompt() {
        pendingUserPromptTimeoutTask?.cancel()
        pendingUserPromptTimeoutTask = nil
        let cont = pendingUserPromptContinuation
        pendingUserPromptContinuation = nil
        pendingUserPrompt = nil
        cont?.resume(returning: ("", true, false))
    }

    private func timeoutPendingUserPrompt() {
        pendingUserPromptTimeoutTask = nil
        guard let cont = pendingUserPromptContinuation else { return }
        pendingUserPromptContinuation = nil
        pendingUserPrompt = nil
        cont.resume(returning: ("", false, true))
    }

    private func requestUserPrompt(_ prompt: PendingUserPrompt) async -> (value: String, cancelled: Bool, timedOut: Bool) {
        cancelPendingUserPrompt()
        let timeoutSec = UserPromptTools.defaultTimeoutSeconds
        let promptWithDeadline = PendingUserPrompt(
            id: prompt.id,
            question: prompt.question,
            options: prompt.options,
            isSecret: prompt.isSecret,
            allowCustomInput: prompt.allowCustomInput,
            placeholder: prompt.placeholder,
            deadline: Date().addingTimeInterval(timeoutSec)
        )
        return await withCheckedContinuation { continuation in
            pendingUserPromptContinuation = continuation
            pendingUserPrompt = promptWithDeadline
            statusText = prompt.isSecret ? "等待安全输入" : "等待你的选择"
            let timeoutNs = UInt64(timeoutSec * 1_000_000_000)
            pendingUserPromptTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard !Task.isCancelled else { return }
                self?.timeoutPendingUserPrompt()
            }
        }
    }

    nonisolated private static func readableToolName(_ rawName: String) -> String {
        if MCPToolDiscovery.isResourceReadCall(name: rawName) {
            return "读取 MCP 资源"
        }
        if MCPToolDiscovery.isDownloadFetchCall(name: rawName) {
            return "拉取 MCP 下载内容"
        }
        if MCPToolDiscovery.isProxyCall(name: rawName) {
            return "调用 MCP 工具"
        }
        if RuntimeInspectionTools.isInspectionTool(rawName) {
            return RuntimeInspectionTools.readableName(rawName)
        }
        if SubtaskDelegationTools.isDelegateTool(rawName) {
            return SubtaskDelegationTools.readableName(rawName)
        }
        if UserPromptTools.isAskUserTool(rawName) {
            return UserPromptTools.readableName(rawName)
        }
        if LocalWorkspaceTools.isWorkspaceTool(rawName) {
            return LocalWorkspaceTools.readableName(rawName)
        }
        if TaskPlanTools.isTaskPlanTool(rawName) {
            return TaskPlanTools.readableName(rawName)
        }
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

    private static func combineExtraSystemNotices(_ notices: String?...) -> String? {
        let parts = notices
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    nonisolated static func canonicalToolSignature(name: String, argumentsJSON: String) -> String {
        let trimmedArgs = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedArgs.isEmpty,
              let data = trimmedArgs.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(obj),
              let canonicalData = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let canonicalString = String(data: canonicalData, encoding: .utf8) else {
            return "\(name)::\(trimmedArgs)"
        }
        return "\(name)::\(canonicalString)"
    }

    nonisolated static func spilloverThresholdCharacters(forInputBudgetTokens inputBudgetTokens: Int) -> Int {
        min(40_000, max(12_000, inputBudgetTokens / 5))
    }

    nonisolated static func formatSpilloverToolMessage(
        savedPath: String,
        rawOutput: String,
        lineCount: Int
    ) -> String {
        let head = String(rawOutput.prefix(6_000))
        let tail = String(rawOutput.suffix(2_000))
        return """
        [工具返回内容较长（共 \(rawOutput.count) 字符 / \(lineCount) 行），完整原文已自动保存至工作区文件 \(savedPath)。如需查找中间细节，请使用 \(LocalWorkspaceTools.searchFilesName) 或 \(LocalWorkspaceTools.readFileName)(path="\(savedPath)", start_line=..., end_line=...) 分段读取。]

        --- 头部预览（前 6,000 字）---
        \(head)

        ...（中间内容已保存至 \(savedPath)）...

        --- 尾部预览（后 2,000 字）---
        \(tail)
        """
    }

    private func beginBackgroundTaskIfNeeded(named name: String = "OpenMCPGeneration") {
        guard backgroundTaskId == .invalid else { return }
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTaskIfNeeded()
            }
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskId != .invalid else { return }
        let id = backgroundTaskId
        backgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(id)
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
        if !isGenerating && !isCompacting {
            releaseAfterGeneration(conversationId)
            endBackgroundTaskIfNeeded()
        }
    }

    private func completeCompactionTask(token: UUID, conversationId: String) {
        guard activeCompactionToken == token else { return }
        activeCompactionToken = nil
        compactionTask = nil
        isCompacting = false
        compactionProgressText = nil
        if !isGenerating {
            releaseAfterGeneration(conversationId)
            endBackgroundTaskIfNeeded()
        }
    }

    static func canCompactConversation(
        _ messages: [ChatMessage],
        checkpoint: CompactionCheckpoint? = nil
    ) -> Bool {
        let activeMessages: [ChatMessage]
        let hasPriorCheckpoint: Bool
        if let cp = checkpoint,
           let cpIdx = messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }) {
            hasPriorCheckpoint = true
            let tailStart = cpIdx + 1
            activeMessages = tailStart < messages.count ? Array(messages[tailStart...]) : []
        } else {
            hasPriorCheckpoint = false
            activeMessages = messages
        }

        let nonEmpty = activeMessages.filter {
            !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !($0.attachments ?? []).isEmpty
                || !($0.toolCalls ?? []).isEmpty
        }
        guard nonEmpty.count >= 2 else { return false }
        let turns = ContextPruner.turnRanges(in: nonEmpty)
        if !hasPriorCheckpoint,
           turns.count == 1,
           let first = nonEmpty.first,
           first.id.hasPrefix(compactedUserMessageIdPrefix) {
            return false
        }
        if turns.count >= 2 {
            return true
        }
        return hasPriorCheckpoint && ContextPruner.estimatedMessageTokens(nonEmpty) >= 4_000
    }

    func startCompactConversation(
        conversationId: String,
        settings: OpenAISettings,
        servers: [MCPServer]
    ) {
        guard activeGenerationToken == nil, !isGenerating, activeCompactionToken == nil, !isCompacting else { return }
        guard let conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }),
              Self.canCompactConversation(conversation.messages, checkpoint: conversation.compactionCheckpoint) else { return }

        compactionError = nil
        lastCompactionNotice = nil
        compactionProgressText = nil
        isCompacting = true
        let token = UUID()
        activeCompactionToken = token
        retainForActiveGeneration(conversationId)
        compactionTask = Task { @MainActor in
            defer { completeCompactionTask(token: token, conversationId: conversationId) }
            _ = await performCompactConversation(
                conversationId: conversationId,
                settings: settings,
                servers: servers,
                isAutomatic: false
            )
        }
    }

    func cancelCompaction() {
        guard isCompacting else { return }
        activeCompactionToken = nil
        compactionTask?.cancel()
        compactionTask = nil
        isCompacting = false
        compactionProgressText = nil
        compactionError = nil
        if !isGenerating {
            endBackgroundTaskIfNeeded()
        }
    }

    @discardableResult
    private func performCompactConversation(
        conversationId: String,
        settings: OpenAISettings,
        servers: [MCPServer],
        isAutomatic: Bool
    ) async -> Bool {
        beginBackgroundTaskIfNeeded(named: "OpenMCPCompaction")
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }),
              Self.canCompactConversation(conversation.messages, checkpoint: conversation.compactionCheckpoint) else {
            return false
        }

        let effectiveSettings = settings.resolvedSettings(for: conversation)
        let contextLimit = ContextPruner.effectiveContextLimit(for: effectiveSettings)
        let inputBudget = ContextPruner.inputBudgetTokens(for: contextLimit)

        guard let plan = ContextPruner.makeCompactionPlan(
            messages: conversation.messages,
            checkpoint: conversation.compactionCheckpoint,
            inputBudgetTokens: inputBudget
        ) else {
            if !isAutomatic {
                compactionError = "当前新增对话内容不足，暂无需继续压缩。"
            }
            return false
        }

        let chunks = ContextPruner.compactionTranscriptChunks(
            for: plan.newlyCompactedMessages,
            inputBudgetTokens: inputBudget
        )
        guard !chunks.isEmpty else {
            if !isAutomatic {
                compactionError = "当前对话没有可用于总结的文本内容。"
            }
            return false
        }

        let beforeTokens = ContextTokenStore.shared.entries[conversationId]?.count
            ?? ContextPruner.estimatedMessageTokens(conversation.effectiveModelMessages)

        var compactionSettings = effectiveSettings
        compactionSettings.temperature = 0.2
        compactionSettings.systemPrompt = """
        你是一个精准的对话上下文交接摘要专家。请将历史对话记录压缩成一份高密度、结构化的中文交接摘要，用于替代早期冗长历史并支持后续无损衔接对话。

        请严格按照以下 5 个二级标题输出（某节若无内容则简写“无”）：
        ## 1. 核心目标与约束
        - 用户的核心意图、明确要求、偏好及明确禁止事项。
        ## 2. 已核实事实与关键细节
        - 精确文件路径、代码标识符（类名/方法名/字段名）、接口参数、配置数值与 URL。
        ## 3. 已完成事项与阶段结论
        - 已确认的结论、已完成修改、以及工具调用提炼出的核心结果（过滤重复日志噪音）。
        ## 4. 未解决报错与排障避坑
        - 尚未解决的问题、报错原因及已证伪的尝试（避免后续重复踩坑）。
        ## 5. 当前进度与下一步
        - 尚未完成的事项及紧接着要执行的下一步操作。

        要求：
        - 严格忠实于原文数字、路径、标识符与错误信息，不得臆造未出现内容；
        - 若输入中包含“既有交接摘要”，必须将其与新增历史片段合并去重，保留完整连续性；
        - 只输出结构化摘要正文，不要寒暄或额外开场白。
        """

        do {
            var runningSummary = plan.existingCheckpoint?.summaryContent
            for (chunkIdx, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                if isAutomatic && isCancelledByUser {
                    return false
                }

                if chunks.count > 1 {
                    let progressLabel = isAutomatic
                        ? "上下文接近上限，自动压缩 (\(chunkIdx + 1)/\(chunks.count))"
                        : "正在分段压缩总结 (\(chunkIdx + 1)/\(chunks.count))"
                    compactionProgressText = progressLabel
                    if isAutomatic {
                        statusText = progressLabel
                    }
                } else if isAutomatic {
                    statusText = "上下文接近上限，正在自动总结"
                }

                let promptBody: String
                if let prev = runningSummary, !prev.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    promptBody = """
                    【既有交接摘要】
                    \(prev)

                    【新增历史片段（第 \(chunkIdx + 1)/\(chunks.count) 段）】
                    \(chunk)

                    请将上述新增历史片段中的关键信息合并进既有交接摘要，去除重复并更新进度与下一步，输出完整的新版 5 段结构化交接摘要：
                    """
                } else {
                    promptBody = "请将以下历史对话记录整理为完整的 5 段结构化交接摘要：\n\n\(chunk)"
                }

                let promptMsg = ChatMessage(role: .user, content: promptBody)
                let result = try await OpenAIService.shared.streamChatCompletion(
                    settings: compactionSettings,
                    messages: [promptMsg],
                    tools: nil,
                    extraSystemNotice: nil,
                    conversationId: conversationId,
                    conversationTitle: conversation.title,
                    turnId: UUID().uuidString,
                    turnPrompt: isAutomatic ? "自动上下文压缩" : "大总结压缩对话",
                    stepIndex: chunkIdx + 1
                )

                try Task.checkCancellation()
                if isAutomatic && isCancelledByUser {
                    return false
                }

                guard let stageSummary = result.content?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !stageSummary.isEmpty else {
                    if !isAutomatic {
                        compactionError = "模型未返回有效总结内容，原始对话已保留。"
                    }
                    return false
                }
                runningSummary = stageSummary
            }

            guard let finalSummary = runningSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !finalSummary.isEmpty else {
                if !isAutomatic {
                    compactionError = "模型未返回有效总结内容，原始对话已保留。"
                }
                return false
            }

            if let latestConv = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) {
                conversation = latestConv
            }

            conversation.compactionCheckpoint = CompactionCheckpoint(
                compactedThroughMessageId: plan.compactedThroughMessageId,
                compactedMessageCount: plan.totalCompactedMessageCount,
                summaryContent: finalSummary
            )
            conversation.updatedAt = Date()
            DataStorage.shared.updateConversation(conversation, persistImmediately: true)

            ContextTokenStore.shared.endLiveSession(conversationId: conversationId)
            ContextTokenStore.shared.refreshBaseline(
                conversation: conversation,
                settings: settings,
                servers: servers
            )

            let afterTokens = ContextTokenStore.shared.entries[conversationId]?.count
                ?? ContextPruner.estimatedMessageTokens(conversation.effectiveModelMessages)
            let freedTokens = max(0, beforeTokens - afterTokens)
            let freedLabel = Self.compactTokenDisplay(freedTokens)
            let prefix = isAutomatic ? "已自动压缩前 " : "已压缩前 "
            let notice = freedTokens > 0
                ? "\(prefix)\(plan.totalCompactedMessageCount) 条消息（保留最近 \(plan.keptTailCount) 条原文），释放 \(freedLabel)"
                : "\(prefix)\(plan.totalCompactedMessageCount) 条消息为结构化摘要（原文已保留）"
            lastCompactionNotice = notice

            AppLogManager.shared.log(
                category: .aiStop,
                level: .info,
                title: isAutomatic ? "自动上下文压缩完成" : "对话大总结压缩完成",
                summary: notice,
                details: "分段数: \(chunks.count)\n涵盖原始消息数: \(plan.totalCompactedMessageCount)\n保留近端消息数: \(plan.keptTailCount)\n压缩前估算: \(beforeTokens) tokens\n压缩后估算: \(afterTokens) tokens",
                conversationId: conversationId,
                conversationTitle: conversation.title
            )
            return true
        } catch {
            if Task.isCancelled || error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                return false
            }
            if !isAutomatic {
                compactionError = "压缩失败：\(error.localizedDescription)"
            } else {
                AppLogManager.shared.log(
                    category: .aiStop,
                    level: .warning,
                    title: "自动上下文压缩失败（已回退常规裁剪）",
                    summary: error.localizedDescription,
                    conversationId: conversationId,
                    conversationTitle: conversation.title
                )
            }
            return false
        }
    }

    private static func compactTokenDisplay(_ value: Int) -> String {
        ContextTokenStore.formatCompactCount(value)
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
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }
        guard activeGenerationToken == nil, !isGenerating, !isCompacting else { return }
        compactionError = nil
        lastCompactionNotice = nil
        let sendStartDate = Date()
        let token = UUID()
        activeGenerationToken = token
        isCancelledByUser = false
        activeConversationId = conversationId
        // 立刻切到生成状态，避免插入消息时触发 ChatDetailView.onChange 同步重算整段长上下文 Token
        errorMessage = nil
        isGenerating = true
        thinkingStartTime = sendStartDate
        statusText = "等待响应"

        var didAppendUserMessage = false
        if !ChatAttachment.shouldPackageAsLongText(trimmed) {
            let userMsg = ChatMessage(
                role: .user,
                content: trimmed,
                attachments: attachments.isEmpty ? nil : attachments
            )
            conversation.messages.append(userMsg)
            conversation.updatedAt = sendStartDate
            if conversation.messages.filter({ $0.role == .user }).count == 1 && conversation.title == "新对话" {
                if !trimmed.isEmpty {
                    let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
                    conversation.title = String(firstLine.prefix(18))
                } else if let firstAtt = attachments.first {
                    conversation.title = String(firstAtt.fileName.prefix(18))
                }
            }
            DataStorage.shared.updateConversation(conversation, persistImmediately: false)
            didAppendUserMessage = true
        }

        retainForActiveGeneration(conversationId)
        generationTask = Task { @MainActor in
            defer { completeGenerationTask(token: token, conversationId: conversationId) }
            await sendMessage(
                conversationId: conversationId,
                userPrompt: userPrompt,
                attachments: attachments,
                settings: settings,
                servers: servers,
                turnStartDate: sendStartDate,
                didAppendUserMessage: didAppendUserMessage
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
        guard activeGenerationToken == nil, !isGenerating, !isCompacting else { return }
        compactionError = nil
        lastCompactionNotice = nil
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

    nonisolated static func finalizeMessagesOnUserStop(
        messages: inout [ChatMessage],
        generatedIds: Set<String>,
        activeMessageId: String?,
        partialText: String,
        partialReasoning: String,
        partialReasoningDuration: TimeInterval?,
        turnStartDate: Date?,
        now: Date = Date()
    ) -> (keptCount: Int, removedEmptyPlaceholder: Bool, didMutate: Bool) {
        var didMutate = false
        var removedEmptyPlaceholder = false

        let trimmedPartialText = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPartialReasoning = partialReasoning.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 将尚未落盘的流式正文/思考内容回写到当前占位消息；若仍完全为空则仅移除该空白占位消息
        if let activeId = activeMessageId,
           let msgIdx = messages.firstIndex(where: { $0.id == activeId }) {
            var preservedPartial = false
            if messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !trimmedPartialText.isEmpty {
                messages[msgIdx].content = partialText
                preservedPartial = true
                didMutate = true
            }
            if (messages[msgIdx].reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !trimmedPartialReasoning.isEmpty {
                messages[msgIdx].reasoningContent = partialReasoning
                messages[msgIdx].reasoningDuration = partialReasoningDuration
                preservedPartial = true
                didMutate = true
            }

            let hasContent = !messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasReasoning = !(messages[msgIdx].reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasToolCalls = !(messages[msgIdx].toolCalls ?? []).isEmpty

            if !hasContent && !hasReasoning && !hasToolCalls {
                messages.remove(at: msgIdx)
                removedEmptyPlaceholder = true
                didMutate = true
            } else if preservedPartial, let start = turnStartDate, messages[msgIdx].generationDuration == nil {
                messages[msgIdx].generationDuration = max(0.1, now.timeIntervalSince(start))
                didMutate = true
            }
        }

        // 2. 收尾本轮处于执行中的工具调用，并补齐缺失的 tool 响应消息，避免后续请求因 tool_call_id 不配对报错
        var existingToolResultIds = Set(messages.compactMap { msg -> String? in
            msg.role == .tool ? msg.toolCallId : nil
        })

        var idx = 0
        while idx < messages.count {
            let msg = messages[idx]
            guard msg.role == .assistant,
                  generatedIds.contains(msg.id),
                  var calls = msg.toolCalls,
                  !calls.isEmpty else {
                idx += 1
                continue
            }

            var callsChanged = false
            var missingToolMessages: [ChatMessage] = []
            let callIdSet = Set(calls.map(\.id))

            for i in calls.indices {
                if calls[i].isExecuting {
                    calls[i].isExecuting = false
                    if calls[i].error == nil && calls[i].result == nil {
                        calls[i].error = "用户已手动停止"
                        calls[i].result = "用户已手动停止，未完成此工具调用。"
                    }
                    callsChanged = true
                }
                if !existingToolResultIds.contains(calls[i].id) {
                    existingToolResultIds.insert(calls[i].id)
                    missingToolMessages.append(
                        ChatMessage(
                            role: .tool,
                            content: "Error: 用户已手动停止，未完成此工具调用。",
                            toolCallId: calls[i].id
                        )
                    )
                }
            }

            if callsChanged {
                messages[idx].toolCalls = calls
                didMutate = true
            }

            if !missingToolMessages.isEmpty {
                var insertIndex = idx + 1
                while insertIndex < messages.count,
                      messages[insertIndex].role == .tool,
                      let tcId = messages[insertIndex].toolCallId,
                      callIdSet.contains(tcId) {
                    insertIndex += 1
                }
                messages.insert(contentsOf: missingToolMessages, at: insertIndex)
                didMutate = true
                idx += 1
                continue
            }

            idx += 1
        }

        let keptCount = messages.reduce(0) { count, msg in
            count + (generatedIds.contains(msg.id) ? 1 : 0)
        }
        return (keptCount, removedEmptyPlaceholder, didMutate)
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
        cancelPendingUserPrompt()
        let turnStart = activeTurnStartDate
        let activeMsgId = streamingState.activeMessageId
        let partial = streamingState.snapshotPartial()
        let partialTextLength = partial.text.count
        let partialReasoningLength = partial.reasoning.count
        let generatedIds = currentRunGeneratedMessageIds
        currentRunGeneratedMessageIds.removeAll()
        streamingState.reset()

        var updatedConversation: Conversation? = nil
        var resultSummary: (keptCount: Int, removedEmptyPlaceholder: Bool, didMutate: Bool) = (0, false, false)

        if let convId = convId,
           var conversation = DataStorage.shared.conversations.first(where: { $0.id == convId }) {
            let outcome = Self.finalizeMessagesOnUserStop(
                messages: &conversation.messages,
                generatedIds: generatedIds,
                activeMessageId: activeMsgId,
                partialText: partial.text,
                partialReasoning: partial.reasoning,
                partialReasoningDuration: partial.reasoningDuration,
                turnStartDate: turnStart
            )
            resultSummary = outcome
            if outcome.didMutate {
                conversation.updatedAt = Date()
                updatedConversation = conversation
            }
        }

        let reasoningNote = partialReasoningLength > 0 ? "，思考 \(partialReasoningLength) 字" : ""
        let placeholderNote = resultSummary.removedEmptyPlaceholder ? "，已移除空白占位消息" : ""
        AppLogManager.shared.log(
            category: .aiStop,
            level: .info,
            title: "用户手动停止输出",
            summary: "已保留本轮已生成内容 (\(resultSummary.keptCount) 条消息，正文 \(partialTextLength) 字\(reasoningNote)\(placeholderNote))",
            conversationId: convId,
            turnId: currentTurnId,
            turnPrompt: currentTurnPrompt
        )

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let updated = updatedConversation {
                DataStorage.shared.updateConversation(updated, persistImmediately: true)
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
        activeTurnStartDate = nil
        if !isCompacting {
            endBackgroundTaskIfNeeded()
        }
    }

    func sendMessage(
        conversationId: String,
        userPrompt: String,
        attachments: [ChatAttachment] = [],
        settings: OpenAISettings,
        servers: [MCPServer],
        turnStartDate: Date = Date(),
        didAppendUserMessage: Bool = false
    ) async {
        let trimmed = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        if didAppendUserMessage {
            // 先让出一帧，确保乐观展示的新消息气泡、清空输入框与滚动动画立刻流畅完成
            try? await Task.sleep(nanoseconds: 16_000_000)
            if isCancelledByUser || Task.isCancelled {
                return
            }
            DataStorage.shared.saveConversations()
        } else {
            guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }

            var finalContent = trimmed
            var finalAttachments = attachments

            if ChatAttachment.shouldPackageAsLongText(trimmed) {
                let packaged = await Task.detached(priority: .userInitiated) {
                    ChatAttachment.makeLongTextAttachment(from: trimmed)
                }.value
                if isCancelledByUser || Task.isCancelled {
                    return
                }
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
            try? await Task.sleep(nanoseconds: 16_000_000)
            if isCancelledByUser || Task.isCancelled {
                return
            }
        }

        await runGenerationLoop(conversationId: conversationId, settings: settings, servers: servers, turnStartDate: turnStartDate)
    }

    nonisolated static func truncateMessagesForRetry(
        messages: inout [ChatMessage],
        compactionCheckpoint: inout CompactionCheckpoint?,
        messageId: String,
        newPrompt: String? = nil
    ) -> Bool {
        guard let idx = messages.firstIndex(where: { $0.id == messageId }) else { return false }

        let targetIsUser = (messages[idx].role == .user)
        let keptThroughIndex: Int?
        let checkpointInvalidationIndex: Int

        if targetIsUser {
            if let updated = newPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !updated.isEmpty {
                let nonLongAttachments = (messages[idx].attachments ?? []).filter { $0.kind != .longText }
                if ChatAttachment.shouldPackageAsLongText(updated) {
                    var newAtts = nonLongAttachments
                    newAtts.append(ChatAttachment.makeLongTextAttachment(from: updated))
                    messages[idx].content = ""
                    messages[idx].attachments = newAtts
                } else {
                    messages[idx].content = updated
                    messages[idx].attachments = nonLongAttachments.isEmpty ? nil : nonLongAttachments
                }
            }
            keptThroughIndex = idx
            checkpointInvalidationIndex = idx
        } else if let userIdx = messages[0...idx].lastIndex(where: { $0.role == .user }) {
            keptThroughIndex = userIdx
            checkpointInvalidationIndex = userIdx
        } else {
            keptThroughIndex = nil
            checkpointInvalidationIndex = idx
        }

        if let keptThroughIndex {
            if keptThroughIndex + 1 < messages.count {
                messages.removeSubrange((keptThroughIndex + 1)..<messages.count)
            }
        } else {
            messages.removeSubrange(idx..<messages.count)
        }

        if let cp = compactionCheckpoint {
            if let cpIdx = messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }) {
                if cpIdx >= checkpointInvalidationIndex {
                    compactionCheckpoint = nil
                }
            } else {
                compactionCheckpoint = nil
            }
        }
        return true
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
        guard Self.truncateMessagesForRetry(
            messages: &conversation.messages,
            compactionCheckpoint: &conversation.compactionCheckpoint,
            messageId: messageId,
            newPrompt: newPrompt
        ) else { return }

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
        beginBackgroundTaskIfNeeded(named: "OpenMCPGeneration")
        defer {
            if !isCompacting {
                endBackgroundTaskIfNeeded()
            }
        }
        guard var conversation = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else { return }
        let effectiveSettings = settings.resolvedSettings(for: conversation)

        let turnId = UUID().uuidString
        let lastUserMsg = conversation.messages.last(where: { $0.role == .user })
        let rawPromptText: String = {
            if let text = lastUserMsg?.content.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            if let firstAtt = lastUserMsg?.attachments?.first {
                if let wp = firstAtt.workspacePath, !wp.isEmpty {
                    return wp
                }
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
        activeTurnStartDate = turnStartDate
        currentRunGeneratedMessageIds.removeAll()
        errorMessage = nil
        isGenerating = true
        thinkingStartTime = turnStartDate
        statusText = "等待响应"

        await LocalWorkspaceManager.shared.refreshFilesInBackground(for: conversationId)
        if isCancelledByUser || Task.isCancelled {
            return
        }
        MCPToolSyncManager.shared.scheduleSyncStaleServers()

        let prepared = await Task.detached(priority: .userInitiated) {
            OpenAIService.shared.prepareTools(servers: servers)
        }.value
        if isCancelledByUser || Task.isCancelled {
            return
        }
        let availableMCPTools = prepared.tools
        let toolServerMap = prepared.serverMap
        let contextLimit = max(4_096, effectiveSettings.contextWindowTokens)
        let outputReserve = max(512, min(contextLimit / 10, 8_192))
        let inputBudget = max(1, contextLimit - outputReserve)
        let useDiscovery = MCPToolDiscovery.shouldUseDiscovery(tools: availableMCPTools, inputBudgetTokens: inputBudget)
        let mcpCatalogNotice = useDiscovery ? MCPToolDiscovery.catalogNotice(for: availableMCPTools) : nil
        let mcpResourceNotice = MCPToolDiscovery.resourceCatalogNotice(for: servers)
        let hasMCPResources = (mcpResourceNotice != nil)
        let hasEnabledMCPServers = servers.contains(where: \.isEnabled)
        let staticSystemNotice = Self.combineExtraSystemNotices(
            mcpCatalogNotice,
            mcpResourceNotice,
            LocalWorkspaceManager.staticSystemNotice,
            TaskPlanTools.systemNotice
        )
        let selectedMCPTools: [[String: Any]] = useDiscovery ? [] : availableMCPTools.map(\.definition)
        var discoveredMCPTools: [[String: Any]] = []
        var discoveryAttempts = 0
        if effectiveSettings.autoCompactionEnabled,
           Self.canCompactConversation(conversation.messages, checkpoint: conversation.compactionCheckpoint) {
            let initialTools = OpenAIService.shared.buildRequestTools(
                selectedMCPTools: selectedMCPTools,
                includeDiscoveryTool: useDiscovery,
                includeLocalWorkspaceTools: true,
                includeMCPResourceTool: hasMCPResources,
                includeMCPDownloadTool: hasEnabledMCPServers
            )
            let initialWorkspaceReminder = await LocalWorkspaceManager.shared.workspaceIndexReminderInBackground(
                for: conversationId
            )
            if isCancelledByUser || Task.isCancelled {
                return
            }
            let initialNotice = Self.combineExtraSystemNotices(
                staticSystemNotice,
                initialWorkspaceReminder
            )
            let modelMessagesSnapshot = conversation.effectiveModelMessages
            let preflight = await Task.detached(priority: .userInitiated) {
                ContextPruner.prepare(
                    settings: effectiveSettings,
                    messages: modelMessagesSnapshot,
                    tools: initialTools,
                    extraSystemNotice: initialNotice
                )
            }.value
            if isCancelledByUser || Task.isCancelled {
                return
            }
            let ratio = ContextTokenStore.shared.calibrationRatio(for: effectiveSettings)
            let calibratedEstimate = Int(round(Double(preflight.estimatedInputTokens) * ratio))
            let anchoredCount = ContextTokenStore.shared.entries[conversationId]?.count ?? 0
            if preflight.didPrune || Double(max(calibratedEstimate, anchoredCount)) >= Double(inputBudget) * 0.85 {
                statusText = "上下文接近上限，正在自动总结"
                _ = await performCompactConversation(
                    conversationId: conversationId,
                    settings: effectiveSettings,
                    servers: servers,
                    isAutomatic: true
                )
                if isCancelledByUser || Task.isCancelled {
                    return
                }
                if let refreshed = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) {
                    conversation = refreshed
                }
                statusText = "等待响应"
            }
        }

        var requestMessages = conversation.effectiveModelMessages
        var stepIndex = 0
        let maxSteps = max(10, min(100, effectiveSettings.maxAgentSteps))
        var lastStepBatchSignature: String? = nil
        var consecutiveRepeatCount = 0
        var recentBatchSignatures: [String] = []
        var consecutiveFailedSteps = 0
        let spilloverThreshold = Self.spilloverThresholdCharacters(forInputBudgetTokens: inputBudget)

        while true {
            if isCancelledByUser || Task.isCancelled {
                return
            }
            let isForceWrapUpStep = stepIndex >= maxSteps
            stepIndex += 1
            let contextMessages = requestMessages
            let requestTools: [[String: Any]]? = isForceWrapUpStep
                ? nil
                : OpenAIService.shared.buildRequestTools(
                    selectedMCPTools: selectedMCPTools,
                    // 保持 discovery 工具定义全程稳定不中途移除，避免搜满上限时炸掉整个 Prefix Cache；上限在返回结果里提示
                    includeDiscoveryTool: useDiscovery,
                    includeLocalWorkspaceTools: true,
                    includeMCPResourceTool: hasMCPResources,
                    includeMCPDownloadTool: hasEnabledMCPServers
                )
            let wrapUpNotice: String? = isForceWrapUpStep
                ? "重要提醒：已达到单轮最大工具执行步数（\(maxSteps) 步），请立即停用工具，直接基于目前已掌握的资料整理并输出完整中文总结与后续建议。"
                : nil
            // system 提示词仅保持纯静态说明以吃满服务端 Prefix Cache；动态工作区目录索引放到请求尾部 <system-reminder>
            let workspaceReminder = await LocalWorkspaceManager.shared.workspaceIndexReminderInBackground(
                for: conversationId
            )
            if isCancelledByUser || Task.isCancelled {
                return
            }
            let stepDynamicReminder = Self.combineExtraSystemNotices(
                workspaceReminder,
                wrapUpNotice
            )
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
                    extraSystemNotice: staticSystemNotice,
                    dynamicReminder: stepDynamicReminder,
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
                    onStatusUpdate: { [weak self] liveStatus in
                        guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                        let trimmedStatus = liveStatus.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedStatus.isEmpty {
                            self.statusText = trimmedStatus
                        }
                    },
                    onContextTokenEvent: { [weak self] event in
                        guard let self = self, !self.isCancelledByUser, !Task.isCancelled else { return }
                        switch event {
                        case .requestPrepared(let estimatedInput, let systemTokens, let schemaTokens, let inputBudget, let contextWindow, let didPrune):
                            self.lastContextStreamUpdateTime = CFAbsoluteTimeGetCurrent()
                            ContextTokenStore.shared.handleRequestPrepared(
                                conversationId: conversationId,
                                settings: effectiveSettings,
                                estimatedInputTokens: estimatedInput,
                                systemAndToolsTokens: systemTokens,
                                toolSchemaTokens: schemaTokens,
                                inputBudgetTokens: inputBudget,
                                contextWindowTokens: contextWindow,
                                didPrune: didPrune
                            )
                        case .usageReceived(let promptTokens, let sentEstimated, let outputContent, let outputReasoning, let outputToolCalls, let completionTokens, let allowCalibration):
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
                                serverCompletionTokens: completionTokens,
                                allowCalibration: allowCalibration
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
                        if discoveryAttempts >= MCPToolDiscovery.maximumSearchRounds {
                            requestResultsByCallId[discoveryCall.id] = ChatMessage(
                                role: .tool,
                                content: "已达到本轮工具检索次数上限（\(MCPToolDiscovery.maximumSearchRounds) 次）。请勿继续搜索，直接基于目前已加载的工具继续执行或向用户总结回答。",
                                toolCallId: discoveryCall.id
                            )
                            for extraCall in discoveryCalls.dropFirst() {
                                requestResultsByCallId[extraCall.id] = ChatMessage(
                                    role: .tool,
                                    content: "已达到本轮工具检索次数上限，请直接使用已加载工具或总结回答。",
                                    toolCallId: extraCall.id
                                )
                            }
                        } else {
                            statusText = "检索相关工具中"
                            discoveryAttempts = min(
                                MCPToolDiscovery.maximumSearchRounds,
                                discoveryAttempts + discoveryCalls.count
                            )
                            let query = MCPToolDiscovery.query(from: discoveryCall.arguments)
                            let selection = MCPToolDiscovery.selectTools(
                                query: query,
                                allTools: availableMCPTools,
                                existingTools: discoveredMCPTools
                            )
                            discoveredMCPTools = selection.selected
                            requestResultsByCallId[discoveryCall.id] = ChatMessage(
                                role: .tool,
                                content: MCPToolDiscovery.schemaResult(
                                    query: query,
                                    newlyLoaded: selection.newlyLoaded,
                                    selectedTools: discoveredMCPTools,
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

                    let currentBatchSignature = calls.map {
                        Self.canonicalToolSignature(name: $0.name, argumentsJSON: $0.arguments)
                    }.joined(separator: "|")
                    if currentBatchSignature == lastStepBatchSignature {
                        consecutiveRepeatCount += 1
                    } else {
                        lastStepBatchSignature = currentBatchSignature
                        consecutiveRepeatCount = 1
                    }
                    recentBatchSignatures.append(currentBatchSignature)
                    if recentBatchSignatures.count > 8 {
                        recentBatchSignatures.removeFirst(recentBatchSignatures.count - 8)
                    }
                    let detectedPeriodicLoop: Bool = {
                        let n = recentBatchSignatures.count
                        if n >= 4,
                           recentBatchSignatures[n - 1] == recentBatchSignatures[n - 3],
                           recentBatchSignatures[n - 2] == recentBatchSignatures[n - 4],
                           recentBatchSignatures[n - 1] != recentBatchSignatures[n - 2] {
                            return true
                        }
                        if n >= 6,
                           recentBatchSignatures[n - 1] == recentBatchSignatures[n - 4],
                           recentBatchSignatures[n - 2] == recentBatchSignatures[n - 5],
                           recentBatchSignatures[n - 3] == recentBatchSignatures[n - 6],
                           !(recentBatchSignatures[n - 1] == recentBatchSignatures[n - 2] && recentBatchSignatures[n - 2] == recentBatchSignatures[n - 3]) {
                            return true
                        }
                        return false
                    }()

                    if !executingCalls.isEmpty {
                        struct ToolOutcome {
                            let output: String
                            let images: [MCPExtractedImage]
                            let error: String?
                            let duration: TimeInterval
                            let serverName: String
                            let displayToolName: String
                            let isRemoteMCP: Bool
                            let persistedOutputOverride: String?

                            init(
                                output: String,
                                images: [MCPExtractedImage],
                                error: String?,
                                duration: TimeInterval,
                                serverName: String,
                                displayToolName: String,
                                isRemoteMCP: Bool,
                                persistedOutputOverride: String? = nil
                            ) {
                                self.output = output
                                self.images = images
                                self.error = error
                                self.duration = duration
                                self.serverName = serverName
                                self.displayToolName = displayToolName
                                self.isRemoteMCP = isRemoteMCP
                                self.persistedOutputOverride = persistedOutputOverride
                            }
                        }

                        var outcomes: [Int: ToolOutcome] = [:]
                        var localIndices: [Int] = []
                        var remoteIndices: [Int] = []

                        for i in executingCalls.indices {
                            let call = executingCalls[i]
                            if TaskPlanTools.isTaskPlanTool(call.name)
                                || LocalWorkspaceTools.isWorkspaceTool(call.name)
                                || UserPromptTools.isAskUserTool(call.name) {
                                localIndices.append(i)
                            } else if MCPToolDiscovery.isResourceReadCall(name: call.name)
                                        || MCPToolDiscovery.isDownloadFetchCall(name: call.name)
                                        || MCPToolDiscovery.isProxyCall(name: call.name)
                                        || RuntimeInspectionTools.isInspectionTool(call.name)
                                        || SubtaskDelegationTools.isDelegateTool(call.name)
                                        || toolServerMap[call.name] != nil {
                                remoteIndices.append(i)
                            } else {
                                let errMsg = "未找到工具"
                                let output = "Error: 未找到对应的 MCP 工具映射 (\(call.name))"
                                outcomes[i] = ToolOutcome(
                                    output: output,
                                    images: [],
                                    error: errMsg,
                                    duration: 0,
                                    serverName: "未知服务",
                                    displayToolName: call.name,
                                    isRemoteMCP: false
                                )
                            }
                        }

                        if remoteIndices.count > 1 {
                            statusText = "并行调用 \(remoteIndices.count) 个工具中"
                        } else if let firstIdx = executingCalls.indices.first {
                            statusText = "调用工具: \(Self.readableToolName(executingCalls[firstIdx].name))"
                        }

                        // 本地任务规划与工作区文件读写保持串行，防止并发写同一文件产生竞态
                        for i in localIndices {
                            if isCancelledByUser || Task.isCancelled {
                                return
                            }
                            let call = executingCalls[i]
                            statusText = "调用工具: \(Self.readableToolName(call.name))"
                            let callStart = CFAbsoluteTimeGetCurrent()
                            if UserPromptTools.isAskUserTool(call.name) {
                                guard let prompt = UserPromptTools.parsePrompt(from: call.arguments) else {
                                    outcomes[i] = ToolOutcome(
                                        output: "Error: 缺少必填参数 question。",
                                        images: [],
                                        error: "缺少参数 question",
                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                        serverName: "用户交互",
                                        displayToolName: UserPromptTools.readableName(call.name),
                                        isRemoteMCP: false
                                    )
                                    continue
                                }
                                let reply = await requestUserPrompt(prompt)
                                if isCancelledByUser || Task.isCancelled {
                                    return
                                }
                                if reply.timedOut {
                                    let timeoutMessage = prompt.isSecret
                                        ? "用户 15 秒内未输入敏感凭证（已超时）。请勿伪造密钥，直接跳过需要该凭证的步骤，或改用其他方案并向用户说明。"
                                        : "用户 15 秒内未回复（已自动超时）。请直接选择你认为最合理、最稳妥的策略自行推进并完成任务，在最终回复中简要说明你的选择即可。"
                                    outcomes[i] = ToolOutcome(
                                        output: timeoutMessage,
                                        images: [],
                                        error: nil,
                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                        serverName: "用户交互",
                                        displayToolName: UserPromptTools.readableName(call.name),
                                        isRemoteMCP: false
                                    )
                                } else if reply.cancelled {
                                    outcomes[i] = ToolOutcome(
                                        output: "用户已取消本次输入/选择。请根据情况改为文字询问或使用合理默认方案继续。",
                                        images: [],
                                        error: "用户已取消",
                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                        serverName: "用户交互",
                                        displayToolName: UserPromptTools.readableName(call.name),
                                        isRemoteMCP: false
                                    )
                                } else if prompt.isSecret {
                                    let masked = "[用户已输入敏感凭证（长度 \(reply.value.count)），聊天记录已脱敏隐藏]"
                                    outcomes[i] = ToolOutcome(
                                        output: reply.value,
                                        images: [],
                                        error: nil,
                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                        serverName: "用户交互",
                                        displayToolName: UserPromptTools.readableName(call.name),
                                        isRemoteMCP: false,
                                        persistedOutputOverride: masked
                                    )
                                } else {
                                    outcomes[i] = ToolOutcome(
                                        output: "用户答复：\(reply.value)",
                                        images: [],
                                        error: nil,
                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                        serverName: "用户交互",
                                        displayToolName: UserPromptTools.readableName(call.name),
                                        isRemoteMCP: false
                                    )
                                }
                                continue
                            }
                            if TaskPlanTools.isTaskPlanTool(call.name) {
                                let execResult = TaskPlanTools.execute(argumentsJSON: call.arguments)
                                outcomes[i] = ToolOutcome(
                                    output: execResult.output,
                                    images: [],
                                    error: execResult.error,
                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                    serverName: "任务规划",
                                    displayToolName: TaskPlanTools.readableName(call.name),
                                    isRemoteMCP: false
                                )
                            } else {
                                let execResult = LocalWorkspaceTools.execute(
                                    name: call.name,
                                    argumentsJSON: call.arguments,
                                    conversationId: conversationId
                                )
                                outcomes[i] = ToolOutcome(
                                    output: execResult.output,
                                    images: [],
                                    error: execResult.error,
                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                    serverName: "本地工作区",
                                    displayToolName: LocalWorkspaceTools.readableName(call.name),
                                    isRemoteMCP: false
                                )
                            }
                        }

                        // 远程 MCP 工具并发执行（最大 8 并发），按原顺序写回结果
                        if !remoteIndices.isEmpty {
                            let snapshotCalls = executingCalls
                            let enabledServers = servers.filter(\.isEnabled)
                            let targetConversationId = conversationId
                            let maxConcurrency = 8
                            await withTaskGroup(of: (Int, ToolOutcome).self) { group in
                                var nextOffset = 0

                                func enqueueNext() {
                                    guard nextOffset < remoteIndices.count, !Task.isCancelled else { return }
                                    let idx = remoteIndices[nextOffset]
                                    nextOffset += 1
                                    let call = snapshotCalls[idx]
                                    let args = call.arguments
                                    if RuntimeInspectionTools.isInspectionTool(call.name) {
                                        let toolName = call.name
                                        group.addTask {
                                            let callStart = CFAbsoluteTimeGetCurrent()
                                            let res = await RuntimeInspectionTools.execute(
                                                name: toolName,
                                                argumentsJSON: args,
                                                conversationId: targetConversationId
                                            )
                                            return (
                                                idx,
                                                ToolOutcome(
                                                    output: res.output,
                                                    images: res.images,
                                                    error: res.error,
                                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                    serverName: "本地运行时",
                                                    displayToolName: RuntimeInspectionTools.readableName(toolName),
                                                    isRemoteMCP: false
                                                )
                                            )
                                        }
                                        return
                                    }

                                    if SubtaskDelegationTools.isDelegateTool(call.name) {
                                        let subSettings = effectiveSettings
                                        group.addTask {
                                            let callStart = CFAbsoluteTimeGetCurrent()
                                            let res = await SubtaskDelegationTools.execute(
                                                argumentsJSON: args,
                                                settings: subSettings,
                                                conversationId: targetConversationId
                                            )
                                            return (
                                                idx,
                                                ToolOutcome(
                                                    output: res.output,
                                                    images: [],
                                                    error: res.error,
                                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                    serverName: "并行子任务",
                                                    displayToolName: SubtaskDelegationTools.readableName(call.name),
                                                    isRemoteMCP: false
                                                )
                                            )
                                        }
                                        return
                                    }

                                    if MCPToolDiscovery.isDownloadFetchCall(name: call.name) {
                                        group.addTask {
                                            let callStart = CFAbsoluteTimeGetCurrent()
                                            let parsed = MCPToolDiscovery.parseDownloadFetchArguments(args)
                                            guard !parsed.url.isEmpty else {
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: 缺少必填参数 url。",
                                                        images: [],
                                                        error: "缺少参数 url",
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: "MCP 下载",
                                                        displayToolName: "mcp_download",
                                                        isRemoteMCP: false
                                                    )
                                                )
                                            }
                                            guard let matched = MCPService.matchServer(
                                                forRawURL: parsed.url,
                                                serverName: parsed.serverName,
                                                in: enabledServers
                                            ) else {
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: 仅允许拉取与已启用 MCP 服务同源（相同协议、主机与端口）的下载链接，未匹配到来源服务：\(parsed.url)",
                                                        images: [],
                                                        error: "非同源或未匹配到服务",
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: parsed.serverName.isEmpty ? "MCP 下载" : parsed.serverName,
                                                        displayToolName: "mcp_download",
                                                        isRemoteMCP: false
                                                    )
                                                )
                                            }
                                            do {
                                                let downloaded = try await MCPService.shared.fetchDownload(
                                                    server: matched.server,
                                                    url: matched.resolvedURL
                                                )
                                                let sizeText = ByteCountFormatter.string(fromByteCount: Int64(downloaded.data.count), countStyle: .file)
                                                let truncatedNote = downloaded.truncated
                                                    ? "\n[提示：文件超过 4 MB 上限，仅读取了前 4 MB]"
                                                    : ""

                                                func saveToWorkspace() async -> WorkspaceFileItem? {
                                                    await MainActor.run {
                                                        let preferred = "mcp_downloads/\(downloaded.suggestedFileName)"
                                                        let uniquePath = LocalWorkspaceManager.shared.uniqueSuggestedPath(
                                                            preferredName: preferred,
                                                            conversationId: targetConversationId
                                                        )
                                                        return try? LocalWorkspaceManager.shared.saveFileData(
                                                            relativePath: uniquePath,
                                                            data: downloaded.data,
                                                            conversationId: targetConversationId
                                                        )
                                                    }
                                                }

                                                if let imageMime = MCPService.normalizedImageMimeType(downloaded.mimeType), !downloaded.truncated {
                                                    let img = MCPExtractedImage(
                                                        mimeType: imageMime,
                                                        base64Data: downloaded.data.base64EncodedString()
                                                    )
                                                    var summary = "[已拉取图片附件: \(downloaded.suggestedFileName) · \(sizeText) · \(imageMime)]"
                                                    if parsed.saveToWorkspace, let saved = await saveToWorkspace() {
                                                        summary += "\n已保存至当前对话工作区：`\(saved.relativePath)`"
                                                    }
                                                    return (
                                                        idx,
                                                        ToolOutcome(
                                                            output: summary,
                                                            images: [img],
                                                            error: nil,
                                                            duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                            serverName: matched.server.name,
                                                            displayToolName: "mcp_download",
                                                            isRemoteMCP: true
                                                        )
                                                    )
                                                }

                                                if MCPService.isTextLikeDownload(
                                                    mimeType: downloaded.mimeType,
                                                    contentType: downloaded.contentType,
                                                    data: downloaded.data,
                                                    truncated: downloaded.truncated
                                                ), let text = MCPService.decodeUTF8Safely(downloaded.data, truncated: downloaded.truncated) {
                                                    if parsed.saveToWorkspace, let saved = await saveToWorkspace() {
                                                        let preview = String(text.prefix(1500))
                                                        let suffix = text.count > 1500 ? "\n…（后续内容请使用 workspace_read_file 读取）" : ""
                                                        let output = """
                                                        [已保存 MCP 下载文件至工作区: \(saved.relativePath) · \(sizeText) · \(downloaded.mimeType)]\(truncatedNote)
                                                        共 \(saved.lineCount) 行，前段预览：
                                                        \(preview)\(suffix)
                                                        """
                                                        return (
                                                            idx,
                                                            ToolOutcome(
                                                                output: output,
                                                                images: [],
                                                                error: nil,
                                                                duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                                serverName: matched.server.name,
                                                                displayToolName: "mcp_download",
                                                                isRemoteMCP: true
                                                            )
                                                        )
                                                    }
                                                    let output = "[下载内容: \(downloaded.suggestedFileName) · \(sizeText) · \(downloaded.mimeType)]\(truncatedNote)\n\(text)"
                                                    return (
                                                        idx,
                                                        ToolOutcome(
                                                            output: output,
                                                            images: [],
                                                            error: nil,
                                                            duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                            serverName: matched.server.name,
                                                            displayToolName: "mcp_download",
                                                            isRemoteMCP: true
                                                        )
                                                    )
                                                }

                                                let savedItem = await saveToWorkspace()
                                                let savedDesc = savedItem.map { "已保存至当前对话工作区：`\($0.relativePath)`（可在「本地文件」中查看或分享）。" }
                                                    ?? "保存至工作区失败。"
                                                let output = "[已拉取二进制下载内容: \(downloaded.suggestedFileName) · \(sizeText) · \(downloaded.contentType)]\(truncatedNote)\n\(savedDesc)（二进制数据不直接展开为文本）"
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: output,
                                                        images: [],
                                                        error: nil,
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: matched.server.name,
                                                        displayToolName: "mcp_download",
                                                        isRemoteMCP: true
                                                    )
                                                )
                                            } catch {
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: \(error.localizedDescription)",
                                                        images: [],
                                                        error: error.localizedDescription,
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: matched.server.name,
                                                        displayToolName: "mcp_download",
                                                        isRemoteMCP: true
                                                    )
                                                )
                                            }
                                        }
                                        return
                                    }

                                    if MCPToolDiscovery.isResourceReadCall(name: call.name) {
                                        group.addTask {
                                            let callStart = CFAbsoluteTimeGetCurrent()
                                            let parsed = MCPToolDiscovery.parseResourceReadArguments(args)
                                            let targetServer = enabledServers.first(where: {
                                                $0.name.caseInsensitiveCompare(parsed.serverName) == .orderedSame
                                            }) ?? enabledServers.first(where: { srv in
                                                srv.resources.contains(where: { $0.uri == parsed.uri })
                                            })
                                            guard let server = targetServer else {
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: 未找到提供资源 \(parsed.uri) 的已启用 MCP 服务 (\(parsed.serverName))",
                                                        images: [],
                                                        error: "未找到 MCP 服务",
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: parsed.serverName.isEmpty ? "MCP 资源" : parsed.serverName,
                                                        displayToolName: "resources/read",
                                                        isRemoteMCP: false
                                                    )
                                                )
                                            }
                                            do {
                                                let res = try await MCPService.shared.readResource(server: server, uri: parsed.uri)
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: res.text,
                                                        images: [],
                                                        error: nil,
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: server.name,
                                                        displayToolName: "resources/read",
                                                        isRemoteMCP: true
                                                    )
                                                )
                                            } catch {
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: \(error.localizedDescription)",
                                                        images: [],
                                                        error: error.localizedDescription,
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: server.name,
                                                        displayToolName: "resources/read",
                                                        isRemoteMCP: true
                                                    )
                                                )
                                            }
                                        }
                                        return
                                    }

                                    let resolvedTarget: (mapping: (server: MCPServer, originalToolName: String), rawArgs: String)? = {
                                        if MCPToolDiscovery.isProxyCall(name: call.name) {
                                            let parsed = MCPToolDiscovery.parseProxyCallArguments(args)
                                            if let exact = toolServerMap[parsed.toolName] {
                                                return (exact, parsed.argumentsJSON)
                                            }
                                            let matches = toolServerMap.values.filter {
                                                $0.originalToolName == parsed.toolName
                                            }
                                            if matches.count == 1, let only = matches.first {
                                                return (only, parsed.argumentsJSON)
                                            }
                                            return nil
                                        }
                                        if let exact = toolServerMap[call.name] {
                                            return (exact, args)
                                        }
                                        return nil
                                    }()
                                    guard let target = resolvedTarget else {
                                        if MCPToolDiscovery.isProxyCall(name: call.name) {
                                            let parsed = MCPToolDiscovery.parseProxyCallArguments(args)
                                            group.addTask {
                                                let callStart = CFAbsoluteTimeGetCurrent()
                                                let msg = parsed.toolName.isEmpty
                                                    ? "缺少必填参数 name。"
                                                    : "未找到已启用的 MCP 工具「\(parsed.toolName)」，请先通过 \(MCPToolDiscovery.functionName) 检索精确工具名。"
                                                return (
                                                    idx,
                                                    ToolOutcome(
                                                        output: "Error: \(msg)",
                                                        images: [],
                                                        error: msg,
                                                        duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                        serverName: "MCP 代理",
                                                        displayToolName: parsed.toolName.isEmpty ? "MCP 工具" : parsed.toolName,
                                                        isRemoteMCP: false
                                                    )
                                                )
                                            }
                                        }
                                        return
                                    }
                                    let mapping = target.mapping
                                    let server = mapping.server
                                    let rawToolName = mapping.originalToolName
                                    let forwardedArgs = target.rawArgs
                                    let totalRemote = remoteIndices.count
                                    group.addTask {
                                        let callStart = CFAbsoluteTimeGetCurrent()
                                        do {
                                            let detailed = try await MCPService.shared.callToolDetailed(
                                                server: server,
                                                rawName: rawToolName,
                                                argumentsJSON: forwardedArgs,
                                                onProgress: { [weak self] label in
                                                    guard totalRemote == 1 else { return }
                                                    Task { @MainActor [weak self] in
                                                        guard let self = self, !self.isCancelledByUser else { return }
                                                        self.statusText = "\(Self.readableToolName(rawToolName)) · \(label)"
                                                    }
                                                }
                                            )
                                            return (
                                                idx,
                                                ToolOutcome(
                                                    output: detailed.text,
                                                    images: detailed.images,
                                                    error: nil,
                                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                    serverName: server.name,
                                                    displayToolName: rawToolName,
                                                    isRemoteMCP: true
                                                )
                                            )
                                        } catch {
                                            return (
                                                idx,
                                                ToolOutcome(
                                                    output: "Error: \(error.localizedDescription)",
                                                    images: [],
                                                    error: error.localizedDescription,
                                                    duration: CFAbsoluteTimeGetCurrent() - callStart,
                                                    serverName: server.name,
                                                    displayToolName: rawToolName,
                                                    isRemoteMCP: true
                                                )
                                            )
                                        }
                                    }
                                }

                                for _ in 0..<min(maxConcurrency, remoteIndices.count) {
                                    enqueueNext()
                                }

                                for await (idx, outcome) in group {
                                    outcomes[idx] = outcome
                                    enqueueNext()
                                }
                            }
                        }

                        if isCancelledByUser || Task.isCancelled {
                            return
                        }

                        let stepHasFailure = executingCalls.indices.contains { outcomes[$0]?.error != nil }
                        if stepHasFailure {
                            consecutiveFailedSteps += 1
                        } else {
                            consecutiveFailedSteps = 0
                        }
                        let lastOutcomeIndex = executingCalls.indices.last { outcomes[$0] != nil }

                        for i in executingCalls.indices {
                            let call = executingCalls[i]
                            guard let outcome = outcomes[i] else { continue }
                            let callElapsed = String(format: "%.2fs", outcome.duration)
                            var modelToolOutput = outcome.output

                            var savedToolImages: [ChatAttachment] = []
                            for (imgIdx, extractedImg) in outcome.images.enumerated() {
                                guard let imgData = Data(base64Encoded: extractedImg.base64Data) else { continue }
                                let attId = UUID().uuidString
                                let savedKey = MediaStorageManager.shared.saveData(
                                    imgData,
                                    mimeType: extractedImg.mimeType,
                                    conversationId: conversationId,
                                    attachmentId: attId
                                )
                                let ext = extractedImg.mimeType.contains("png") ? "png" : (extractedImg.mimeType.contains("webp") ? "webp" : "jpg")
                                savedToolImages.append(
                                    ChatAttachment(
                                        id: attId,
                                        kind: .image,
                                        fileName: "tool_\(stepIndex)_\(imgIdx + 1).\(ext)",
                                        mimeType: extractedImg.mimeType,
                                        fileSize: imgData.count,
                                        imageDataBase64: savedKey == nil ? extractedImg.base64Data : nil,
                                        localMediaFileName: savedKey,
                                        workspaceConversationId: conversationId
                                    )
                                )
                            }

                            // 超大远程 MCP 输出自动溢写至当前对话工作区文件，避免撑爆上下文
                            if outcome.isRemoteMCP,
                               outcome.error == nil,
                               outcome.output.count > spilloverThreshold {
                                let trimmedOut = outcome.output.trimmingCharacters(in: .whitespacesAndNewlines)
                                let ext = (trimmedOut.hasPrefix("{") || trimmedOut.hasPrefix("[")) ? "json" : "txt"
                                let safeToolName = String(outcome.displayToolName.map {
                                    ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_"
                                })
                                let preferredName = "tool_outputs/step\(stepIndex)_\(safeToolName.isEmpty ? "tool" : safeToolName)_\(String(call.id.suffix(6))).\(ext)"
                                if let saved = try? LocalWorkspaceManager.shared.saveImportedFile(
                                    preferredName: preferredName,
                                    content: outcome.output,
                                    conversationId: conversationId
                                ) {
                                    modelToolOutput = Self.formatSpilloverToolMessage(
                                        savedPath: saved.relativePath,
                                        rawOutput: outcome.output,
                                        lineCount: saved.lineCount
                                    )
                                }
                            }

                            if i == lastOutcomeIndex {
                                if consecutiveRepeatCount >= 3 {
                                    modelToolOutput += "\n\n[系统提醒：已连续 \(consecutiveRepeatCount) 次以相同参数调用同一工具。如非在轮询等待状态变化，请结合已有结果调整策略或向用户说明情况。]"
                                } else if detectedPeriodicLoop {
                                    modelToolOutput += "\n\n[系统提醒：检测到工具调用出现周期性交替重复（如 A→B→A→B）。如非在轮询等待状态变化，请先分析当前状态或报错原因，改用新策略或向用户说明卡点。]"
                                } else if consecutiveFailedSteps >= 3 {
                                    modelToolOutput += "\n\n[系统提醒：已连续 \(consecutiveFailedSteps) 步出现工具执行失败。请先暂停重试，定位失败根因并调整方案；若外部条件不支持，请直接向用户说明原因。]"
                                }
                            }

                            let persistedText = outcome.persistedOutputOverride ?? outcome.output
                            let persistedModelContent = outcome.persistedOutputOverride ?? modelToolOutput
                            executingCalls[i].result = persistedText
                            executingCalls[i].resultImages = savedToolImages.isEmpty ? nil : savedToolImages
                            executingCalls[i].error = outcome.error
                            executingCalls[i].durationSeconds = outcome.duration
                            executingCalls[i].isExecuting = false
                            conversation.messages[msgIndex].toolCalls = executingCalls

                            AppLogManager.shared.logToolCall(
                                conversationId: conversationId,
                                conversationTitle: conversation.title,
                                turnId: turnId,
                                turnPrompt: turnPrompt,
                                stepIndex: stepIndex,
                                toolName: outcome.displayToolName,
                                serverName: outcome.serverName,
                                elapsed: callElapsed,
                                isSuccess: outcome.error == nil,
                                summary: outcome.error == nil
                                    ? "服务: \(outcome.serverName) · 耗时: \(callElapsed) · 返回: \(persistedText.count) 字\(savedToolImages.isEmpty ? "" : " · 图片: \(savedToolImages.count) 张")"
                                    : "服务: \(outcome.serverName) · 失败: \(outcome.error ?? "")",
                                arguments: call.arguments,
                                outputPreview: String(persistedText.prefix(1_800))
                            )

                            let toolMsg = ChatMessage(
                                role: .tool,
                                content: persistedModelContent,
                                attachments: savedToolImages.isEmpty ? nil : savedToolImages,
                                toolCallId: call.id
                            )
                            currentRunGeneratedMessageIds.insert(toolMsg.id)
                            conversation.messages.append(toolMsg)
                            if outcome.persistedOutputOverride != nil {
                                requestResultsByCallId[call.id] = ChatMessage(
                                    role: .tool,
                                    content: modelToolOutput,
                                    attachments: savedToolImages.isEmpty ? nil : savedToolImages,
                                    toolCallId: call.id
                                )
                            } else {
                                requestResultsByCallId[call.id] = toolMsg
                            }
                            DataStorage.shared.updateConversation(conversation, persistImmediately: false)
                        }

                        let nextToolsPreview = OpenAIService.shared.buildRequestTools(
                            selectedMCPTools: selectedMCPTools,
                            includeDiscoveryTool: useDiscovery,
                            includeLocalWorkspaceTools: true,
                            includeMCPResourceTool: hasMCPResources,
                            includeMCPDownloadTool: hasEnabledMCPServers
                        )
                        let nextExtraNotice = Self.combineExtraSystemNotices(
                            staticSystemNotice,
                            LocalWorkspaceManager.workspaceIndexReminder(for: conversationId)
                        )
                        ContextTokenStore.shared.refreshBaseline(
                            conversation: conversation,
                            settings: settings,
                            servers: servers,
                            overrideTools: nextToolsPreview,
                            overrideExtraNotice: nextExtraNotice,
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
                            extraSystemNotice: staticSystemNotice,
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
                                case .requestPrepared(let estimatedInput, let systemTokens, let schemaTokens, let inputBudget, let contextWindow, let didPrune):
                                    self.lastContextStreamUpdateTime = CFAbsoluteTimeGetCurrent()
                                    ContextTokenStore.shared.handleRequestPrepared(
                                        conversationId: conversationId,
                                        settings: effectiveSettings,
                                        estimatedInputTokens: estimatedInput,
                                        systemAndToolsTokens: systemTokens,
                                        toolSchemaTokens: schemaTokens,
                                        inputBudgetTokens: inputBudget,
                                        contextWindowTokens: contextWindow,
                                        didPrune: didPrune
                                    )
                                case .usageReceived(let promptTokens, let sentEstimated, let outputContent, let outputReasoning, let outputToolCalls, let completionTokens, let allowCalibration):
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
                                        serverCompletionTokens: completionTokens,
                                        allowCalibration: allowCalibration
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
                let partial = streamingState.snapshotPartial()
                streamingState.reset()
                var preservedPartial = false
                if msgIndex < conversation.messages.count {
                    if conversation.messages[msgIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !partial.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        conversation.messages[msgIndex].content = partial.text
                        preservedPartial = true
                    }
                    if (conversation.messages[msgIndex].reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !partial.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        conversation.messages[msgIndex].reasoningContent = partial.reasoning
                        conversation.messages[msgIndex].reasoningDuration = partial.reasoningDuration
                        preservedPartial = true
                    }
                    if conversation.messages[msgIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       (conversation.messages[msgIndex].reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       (conversation.messages[msgIndex].toolCalls ?? []).isEmpty {
                        conversation.messages.remove(at: msgIndex)
                    } else if preservedPartial {
                        conversation.messages[msgIndex].generationDuration = max(0.1, Date().timeIntervalSince(turnStartDate))
                        conversation.updatedAt = Date()
                    }
                }
                DataStorage.shared.updateConversation(conversation, persistImmediately: true)
                if preservedPartial {
                    errorMessage = "连接已中断，已保留已生成内容：\(error.localizedDescription)"
                } else {
                    errorMessage = error.localizedDescription
                }
                break
            }
        }

        if !isCancelledByUser && !Task.isCancelled {
            ContextTokenStore.shared.endLiveSession(conversationId: conversationId)
            ContextTokenStore.shared.syncExactAnchorMessages(
                conversation: conversation,
                settings: settings,
                servers: servers
            )
            ContextTokenStore.shared.refreshBaseline(
                conversation: conversation,
                settings: settings,
                servers: servers
            )
            if let prewarmContent = Self.trailingAssistantTurnContent(in: conversation.messages) {
                let prewarmTheme = settings.currentTheme
                let prewarmConvId = conversationId
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        MarkdownRenderCache.shared.prewarm(
                            content: prewarmContent,
                            theme: prewarmTheme,
                            conversationId: prewarmConvId
                        )
                        continuation.resume()
                    }
                }
            }
            if isCancelledByUser || Task.isCancelled {
                return
            }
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
            activeTurnStartDate = nil
        }
    }

    private static func trailingAssistantTurnContent(in messages: [ChatMessage]) -> String? {
        var parts: [String] = []
        for message in messages.reversed() {
            if message.role == .user {
                break
            }
            guard message.role == .assistant else { continue }
            let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                parts.append(message.content)
            }
        }
        guard !parts.isEmpty else { return nil }
        return parts.reversed().joined(separator: "\n\n")
    }
}
