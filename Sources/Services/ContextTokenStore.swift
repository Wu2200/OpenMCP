import Foundation
import SwiftUI

enum ContextTokenEvent {
    case requestPrepared(
        estimatedInputTokens: Int,
        systemAndToolsTokens: Int,
        toolSchemaTokens: Int,
        inputBudgetTokens: Int,
        contextWindowTokens: Int,
        didPrune: Bool
    )
    case usageReceived(
        promptTokens: Int,
        sentEstimatedInputTokens: Int,
        outputContent: String,
        outputReasoning: String?,
        outputToolCalls: [ToolCallItem]?,
        serverCompletionTokens: Int?,
        allowCalibration: Bool
    )
}

@MainActor
final class ContextTokenStore: ObservableObject {
    static let shared = ContextTokenStore()

    /// Formats a token count strictly in `万` (10,000-unit), e.g. `0.3万`, `7.1万`, `100万`.
    static func formatCompactCount(_ value: Int) -> String {
        let clamped = max(0, value)
        if clamped == 0 {
            return "0万"
        }
        if clamped < 10_000 {
            return formatWanNumber(clamped, fractionDigits: 2) + "万"
        }
        return formatWanNumber(clamped, fractionDigits: 1) + "万"
    }

    /// Formats a token count in `万` with up to 2 decimal places for detail views.
    static func formatDetailWanCount(_ value: Int) -> String {
        let clamped = max(0, value)
        if clamped == 0 {
            return "0万"
        }
        return formatWanNumber(clamped, fractionDigits: 2) + "万"
    }

    static func formatWanNumber(_ value: Int, fractionDigits: Int = 2) -> String {
        let clamped = max(0, value)
        if clamped == 0 {
            return "0"
        }
        let wan = Double(clamped) / 10_000.0
        var formatted = String(format: "%.\(fractionDigits)f", wan)
        if formatted.contains(".") {
            while formatted.hasSuffix("0") {
                formatted.removeLast()
            }
            if formatted.hasSuffix(".") {
                formatted.removeLast()
            }
        }
        if formatted == "0" {
            return fractionDigits >= 2 ? "<0.01" : "<0.1"
        }
        return formatted
    }

    struct Entry: Codable, Equatable {
        var count: Int
        var contextWindowTokens: Int
        var inputBudgetTokens: Int
        var systemAndToolsTokens: Int
        var historyTokens: Int
        var draftTokens: Int
        var toolSchemaTokens: Int
        var isEstimated: Bool
        var didPrune: Bool
        var modelName: String
        var calibrationRatio: Double
    }

    private struct ExactAnchor {
        let messageFingerprint: Int
        let modelKey: String
        let systemPromptHash: Int
        let serversFingerprint: String
        let workspaceVersion: Int
        let promptTokens: Int
        let postStepDeltaTokens: Int
        let systemAndToolsTokens: Int
        let toolSchemaTokens: Int
        let inputBudgetTokens: Int
        let contextWindowTokens: Int
        let didPrune: Bool
    }

    private struct LiveRequestBaseline {
        let modelKey: String
        var systemAndToolsTokens: Int
        let toolSchemaTokens: Int
        var baseHistoryTokens: Int
        let inputBudgetTokens: Int
        let contextWindowTokens: Int
        let didPrune: Bool
        var isServerAnchored: Bool
    }

    private struct CachedToolContext {
        let fingerprint: String
        let inputBudgetTokens: Int
        let schemaTokens: Int
        let extraSystemNotice: String?
    }

    private struct DraftBaseSnapshot {
        let baseTotal: Int
        let systemAndToolsTokens: Int
        let historyTokens: Int
        let toolSchemaTokens: Int
        let inputBudgetTokens: Int
        let contextWindowTokens: Int
        let isServerAnchored: Bool
        let didPrune: Bool
        let modelName: String
        let calibrationRatio: Double
    }

    @Published private(set) var entries: [String: Entry]

    private let entriesStorageKey = "OpenMCP_ContextTokenEntries_v4"
    private let ratiosStorageKey = "OpenMCP_ContextCalibrationRatios_v2"

    private var calibrationRatios: [String: Double]
    private var exactAnchors: [String: ExactAnchor] = [:]
    private var liveBaselines: [String: LiveRequestBaseline] = [:]
    private var draftBases: [String: DraftBaseSnapshot] = [:]
    private var cachedToolContext: CachedToolContext? = nil
    private var pendingPersistTask: Task<Void, Never>? = nil

    private init() {
        UserDefaults.standard.removeObject(forKey: "OpenMCP_ContextTokenEntries")
        UserDefaults.standard.removeObject(forKey: "OpenMCP_ContextTokenEntries_v2")
        UserDefaults.standard.removeObject(forKey: "OpenMCP_ContextTokenEntries_v3")
        UserDefaults.standard.removeObject(forKey: "OpenMCP_ContextCalibrationRatios_v1")
        UserDefaults.standard.removeObject(forKey: "OpenMCP_MeasuredToolTokens")

        if let data = UserDefaults.standard.data(forKey: entriesStorageKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }

        if let ratioData = UserDefaults.standard.data(forKey: ratiosStorageKey),
           let decodedRatios = try? JSONDecoder().decode([String: Double].self, from: ratioData) {
            calibrationRatios = decodedRatios
        } else {
            calibrationRatios = [:]
        }
    }

    func calibrationRatio(for settings: OpenAISettings) -> Double {
        let key = modelKey(for: settings)
        return calibrationRatios[key] ?? 1.0
    }

    func resetCalibrationRatio(for settings: OpenAISettings, conversationId: String? = nil) {
        let key = modelKey(for: settings)
        calibrationRatios.removeValue(forKey: key)
        if let conversationId, exactAnchors[conversationId]?.modelKey == key {
            exactAnchors.removeValue(forKey: conversationId)
        }
        persistNow()
    }

    func refreshBaseline(
        conversation: Conversation,
        settings: OpenAISettings,
        servers: [MCPServer],
        draftText: String = "",
        draftAttachments: [ChatAttachment] = [],
        overrideTools: [[String: Any]]? = nil,
        overrideExtraNotice: String? = nil,
        liveAssistantMessageId: String? = nil,
        liveAssistantText: String = "",
        persistChanges: Bool = true
    ) {
        let effectiveSettings = settings.resolvedSettings(for: conversation)
        let mKey = modelKey(for: effectiveSettings)
        let ratio = calibrationRatios[mKey] ?? 1.0
        let contextLimit = ContextPruner.effectiveContextLimit(for: effectiveSettings)
        let inputBudget = ContextPruner.inputBudgetTokens(for: contextLimit)
        let serversFP = serversFingerprint(servers)
        let modelMessages = conversation.effectiveModelMessages
        let workingMessages: [ChatMessage] = {
            guard let liveId = liveAssistantMessageId, !liveAssistantText.isEmpty else {
                return modelMessages
            }
            return modelMessages.map { msg in
                if msg.id == liveId && msg.content.count < liveAssistantText.count {
                    var updated = msg
                    updated.content = liveAssistantText
                    return updated
                }
                return msg
            }
        }()

        let trimmedDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedDraft.isEmpty || !draftAttachments.isEmpty
        let msgFP = messagesFingerprint(workingMessages)

        let workspaceVersion = LocalWorkspaceManager.workspaceVersion(for: conversation.id)
        if overrideTools == nil,
           let anchor = exactAnchors[conversation.id],
           anchor.messageFingerprint == msgFP,
           anchor.modelKey == mKey,
           anchor.systemPromptHash == effectiveSettings.systemPrompt.hashValue,
           anchor.serversFingerprint == serversFP,
           anchor.workspaceVersion == workspaceVersion,
           anchor.contextWindowTokens == contextLimit {
            let draftTokens: Int
            if hasDraft {
                let draftMsg = ChatMessage(
                    id: "__openmcp_draft__",
                    role: .user,
                    content: trimmedDraft,
                    attachments: draftAttachments.isEmpty ? nil : draftAttachments
                )
                draftTokens = Int(round(Double(ContextPruner.estimatedTokens(for: draftMsg)) * ratio))
            } else {
                draftTokens = 0
            }

            let baseTotal = anchor.promptTokens + anchor.postStepDeltaTokens
            let historyTokens = max(0, baseTotal - anchor.systemAndToolsTokens)
            draftBases[conversation.id] = DraftBaseSnapshot(
                baseTotal: max(0, baseTotal),
                systemAndToolsTokens: anchor.systemAndToolsTokens,
                historyTokens: historyTokens,
                toolSchemaTokens: anchor.toolSchemaTokens,
                inputBudgetTokens: anchor.inputBudgetTokens,
                contextWindowTokens: anchor.contextWindowTokens,
                isServerAnchored: true,
                didPrune: anchor.didPrune,
                modelName: effectiveSettings.modelName,
                calibrationRatio: ratio
            )
            let entry = Entry(
                count: max(0, baseTotal + draftTokens),
                contextWindowTokens: anchor.contextWindowTokens,
                inputBudgetTokens: anchor.inputBudgetTokens,
                systemAndToolsTokens: anchor.systemAndToolsTokens,
                historyTokens: historyTokens,
                draftTokens: draftTokens,
                toolSchemaTokens: anchor.toolSchemaTokens,
                isEstimated: hasDraft,
                didPrune: anchor.didPrune,
                modelName: effectiveSettings.modelName,
                calibrationRatio: ratio
            )
            setEntry(entry, for: conversation.id, persistChanges: persistChanges)
            return
        }

        let toolInfo: (schemaTokens: Int, extraNotice: String?) = {
            if let overrideTools {
                return (ContextPruner.toolSchemaTokens(overrideTools), overrideExtraNotice)
            }
            return resolvedToolContext(
                conversationId: conversation.id,
                servers: servers,
                serversFP: serversFP,
                inputBudget: inputBudget
            )
        }()

        if exactAnchors[conversation.id] != nil && liveAssistantMessageId == nil && overrideTools == nil {
            exactAnchors.removeValue(forKey: conversation.id)
        }

        let breakdown = ContextPruner.estimateContext(
            settings: effectiveSettings,
            messages: workingMessages,
            draftText: draftText,
            draftAttachments: draftAttachments,
            precomputedSchemaTokens: toolInfo.schemaTokens,
            extraSystemNotice: toolInfo.extraNotice
        )

        let calibratedSystem = Int(round(Double(breakdown.systemAndToolsTokens) * ratio))
        let calibratedHistory = Int(round(Double(breakdown.historyTokens) * ratio))
        let calibratedDraft = Int(round(Double(breakdown.draftTokens) * ratio))
        let calibratedToolSchema = Int(round(Double(breakdown.toolSchemaTokens) * ratio))
        let baseTotal = max(0, calibratedSystem + calibratedHistory)
        let total = max(0, baseTotal + calibratedDraft)

        if liveAssistantMessageId == nil && overrideTools == nil {
            draftBases[conversation.id] = DraftBaseSnapshot(
                baseTotal: baseTotal,
                systemAndToolsTokens: calibratedSystem,
                historyTokens: calibratedHistory,
                toolSchemaTokens: calibratedToolSchema,
                inputBudgetTokens: breakdown.inputBudgetTokens,
                contextWindowTokens: breakdown.contextWindowTokens,
                isServerAnchored: false,
                didPrune: breakdown.didPrune,
                modelName: effectiveSettings.modelName,
                calibrationRatio: ratio
            )
        }

        let entry = Entry(
            count: total,
            contextWindowTokens: breakdown.contextWindowTokens,
            inputBudgetTokens: breakdown.inputBudgetTokens,
            systemAndToolsTokens: calibratedSystem,
            historyTokens: calibratedHistory,
            draftTokens: calibratedDraft,
            toolSchemaTokens: calibratedToolSchema,
            isEstimated: true,
            didPrune: breakdown.didPrune,
            modelName: effectiveSettings.modelName,
            calibrationRatio: ratio
        )
        setEntry(entry, for: conversation.id, persistChanges: persistChanges)
    }

    /// 进入对话时使用：将 workspaceNotice 构建、指纹校验与 ContextPruner.estimateContext 放到后台执行，避免主线程卡顿。
    func refreshBaselineAsync(
        conversation: Conversation,
        settings: OpenAISettings,
        servers: [MCPServer],
        draftText: String = "",
        draftAttachments: [ChatAttachment] = [],
        persistChanges: Bool = true
    ) async {
        let effectiveSettings = settings.resolvedSettings(for: conversation)
        let mKey = modelKey(for: effectiveSettings)
        let ratio = calibrationRatios[mKey] ?? 1.0
        let contextLimit = ContextPruner.effectiveContextLimit(for: effectiveSettings)
        let inputBudget = ContextPruner.inputBudgetTokens(for: contextLimit)
        let serversFP = serversFingerprint(servers)
        let modelMessages = conversation.effectiveModelMessages
        let trimmedDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedDraft.isEmpty || !draftAttachments.isEmpty
        let workspaceVersion = LocalWorkspaceManager.workspaceVersion(for: conversation.id)
        let existingAnchor = exactAnchors[conversation.id]

        if let anchor = existingAnchor,
           anchor.modelKey == mKey,
           anchor.systemPromptHash == effectiveSettings.systemPrompt.hashValue,
           anchor.serversFingerprint == serversFP,
           anchor.workspaceVersion == workspaceVersion,
           anchor.contextWindowTokens == contextLimit {
            let msgFP = await Task.detached(priority: .utility) {
                Self.computeMessagesFingerprint(modelMessages)
            }.value
            guard !Task.isCancelled else { return }
            if anchor.messageFingerprint == msgFP {
                let draftTokens: Int
                if hasDraft {
                    let draftMsg = ChatMessage(
                        id: "__openmcp_draft__",
                        role: .user,
                        content: trimmedDraft,
                        attachments: draftAttachments.isEmpty ? nil : draftAttachments
                    )
                    draftTokens = Int(round(Double(ContextPruner.estimatedTokens(for: draftMsg)) * ratio))
                } else {
                    draftTokens = 0
                }
                let baseTotal = anchor.promptTokens + anchor.postStepDeltaTokens
                let historyTokens = max(0, baseTotal - anchor.systemAndToolsTokens)
                draftBases[conversation.id] = DraftBaseSnapshot(
                    baseTotal: max(0, baseTotal),
                    systemAndToolsTokens: anchor.systemAndToolsTokens,
                    historyTokens: historyTokens,
                    toolSchemaTokens: anchor.toolSchemaTokens,
                    inputBudgetTokens: anchor.inputBudgetTokens,
                    contextWindowTokens: anchor.contextWindowTokens,
                    isServerAnchored: true,
                    didPrune: anchor.didPrune,
                    modelName: effectiveSettings.modelName,
                    calibrationRatio: ratio
                )
                let entry = Entry(
                    count: max(0, baseTotal + draftTokens),
                    contextWindowTokens: anchor.contextWindowTokens,
                    inputBudgetTokens: anchor.inputBudgetTokens,
                    systemAndToolsTokens: anchor.systemAndToolsTokens,
                    historyTokens: historyTokens,
                    draftTokens: draftTokens,
                    toolSchemaTokens: anchor.toolSchemaTokens,
                    isEstimated: hasDraft,
                    didPrune: anchor.didPrune,
                    modelName: effectiveSettings.modelName,
                    calibrationRatio: ratio
                )
                setEntry(entry, for: conversation.id, persistChanges: persistChanges)
                return
            }
        }

        let workspaceNotice = await LocalWorkspaceManager.shared.catalogNoticeInBackground(
            for: conversation.id,
            inputBudgetTokens: inputBudget
        )
        guard !Task.isCancelled else { return }

        let toolInfo = resolvedToolContext(
            conversationId: conversation.id,
            servers: servers,
            serversFP: serversFP,
            inputBudget: inputBudget,
            precomputedWorkspaceNotice: workspaceNotice
        )

        let breakdown = await Task.detached(priority: .utility) {
            ContextPruner.estimateContext(
                settings: effectiveSettings,
                messages: modelMessages,
                draftText: draftText,
                draftAttachments: draftAttachments,
                precomputedSchemaTokens: toolInfo.schemaTokens,
                extraSystemNotice: toolInfo.extraNotice
            )
        }.value
        guard !Task.isCancelled else { return }
        // 若后台计算期间工作区版本或服务端精确锚点已更新，丢弃过期估算避免覆盖新值
        guard LocalWorkspaceManager.workspaceVersion(for: conversation.id) == workspaceVersion else { return }
        if let latestAnchor = exactAnchors[conversation.id] {
            if existingAnchor == nil || latestAnchor.promptTokens != existingAnchor?.promptTokens || latestAnchor.messageFingerprint != existingAnchor?.messageFingerprint {
                return
            }
        }

        if exactAnchors[conversation.id] != nil {
            exactAnchors.removeValue(forKey: conversation.id)
        }

        let calibratedSystem = Int(round(Double(breakdown.systemAndToolsTokens) * ratio))
        let calibratedHistory = Int(round(Double(breakdown.historyTokens) * ratio))
        let calibratedDraft = Int(round(Double(breakdown.draftTokens) * ratio))
        let calibratedToolSchema = Int(round(Double(breakdown.toolSchemaTokens) * ratio))
        let baseTotal = max(0, calibratedSystem + calibratedHistory)
        let total = max(0, baseTotal + calibratedDraft)

        draftBases[conversation.id] = DraftBaseSnapshot(
            baseTotal: baseTotal,
            systemAndToolsTokens: calibratedSystem,
            historyTokens: calibratedHistory,
            toolSchemaTokens: calibratedToolSchema,
            inputBudgetTokens: breakdown.inputBudgetTokens,
            contextWindowTokens: breakdown.contextWindowTokens,
            isServerAnchored: false,
            didPrune: breakdown.didPrune,
            modelName: effectiveSettings.modelName,
            calibrationRatio: ratio
        )

        let entry = Entry(
            count: total,
            contextWindowTokens: breakdown.contextWindowTokens,
            inputBudgetTokens: breakdown.inputBudgetTokens,
            systemAndToolsTokens: calibratedSystem,
            historyTokens: calibratedHistory,
            draftTokens: calibratedDraft,
            toolSchemaTokens: calibratedToolSchema,
            isEstimated: true,
            didPrune: breakdown.didPrune,
            modelName: effectiveSettings.modelName,
            calibrationRatio: ratio
        )
        setEntry(entry, for: conversation.id, persistChanges: persistChanges)
    }

    @discardableResult
    func updateDraft(
        conversationId: String,
        draftText: String,
        draftAttachments: [ChatAttachment] = []
    ) -> Bool {
        guard let base = draftBases[conversationId] else { return false }
        let trimmedDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !trimmedDraft.isEmpty || !draftAttachments.isEmpty
        let draftTokens: Int
        if hasDraft {
            let draftMsg = ChatMessage(
                id: "__openmcp_draft__",
                role: .user,
                content: trimmedDraft,
                attachments: draftAttachments.isEmpty ? nil : draftAttachments
            )
            draftTokens = Int(round(Double(ContextPruner.estimatedTokens(for: draftMsg)) * base.calibrationRatio))
        } else {
            draftTokens = 0
        }

        let entry = Entry(
            count: max(0, base.baseTotal + draftTokens),
            contextWindowTokens: base.contextWindowTokens,
            inputBudgetTokens: base.inputBudgetTokens,
            systemAndToolsTokens: base.systemAndToolsTokens,
            historyTokens: base.historyTokens,
            draftTokens: draftTokens,
            toolSchemaTokens: base.toolSchemaTokens,
            isEstimated: hasDraft || !base.isServerAnchored,
            didPrune: base.didPrune,
            modelName: base.modelName,
            calibrationRatio: base.calibrationRatio
        )
        setEntry(entry, for: conversationId, persistChanges: false)
        return true
    }

    func handleRequestPrepared(
        conversationId: String,
        settings: OpenAISettings,
        estimatedInputTokens: Int,
        systemAndToolsTokens: Int,
        toolSchemaTokens: Int,
        inputBudgetTokens: Int,
        contextWindowTokens: Int,
        didPrune: Bool
    ) {
        let mKey = modelKey(for: settings)
        let ratio = calibrationRatios[mKey] ?? 1.0
        let calibratedInput = max(0, Int(round(Double(estimatedInputTokens) * ratio)))
        let calibratedToolSchema = max(0, Int(round(Double(toolSchemaTokens) * ratio)))
        let calibratedSystemAndTools = max(calibratedToolSchema, Int(round(Double(systemAndToolsTokens) * ratio)))
        let systemTokens = min(calibratedInput, calibratedSystemAndTools)
        let historyTokens = max(0, calibratedInput - systemTokens)

        liveBaselines[conversationId] = LiveRequestBaseline(
            modelKey: mKey,
            systemAndToolsTokens: systemTokens,
            toolSchemaTokens: calibratedToolSchema,
            baseHistoryTokens: historyTokens,
            inputBudgetTokens: inputBudgetTokens,
            contextWindowTokens: contextWindowTokens,
            didPrune: didPrune,
            isServerAnchored: false
        )

        let entry = Entry(
            count: calibratedInput,
            contextWindowTokens: contextWindowTokens,
            inputBudgetTokens: inputBudgetTokens,
            systemAndToolsTokens: systemTokens,
            historyTokens: historyTokens,
            draftTokens: 0,
            toolSchemaTokens: calibratedToolSchema,
            isEstimated: true,
            didPrune: didPrune,
            modelName: settings.modelName,
            calibrationRatio: ratio
        )
        setEntry(entry, for: conversationId, persistChanges: false)
    }

    func updateStreamingOutput(
        conversationId: String,
        settings: OpenAISettings,
        partialText: String
    ) {
        guard let baseline = liveBaselines[conversationId] else { return }
        let ratio = calibrationRatios[baseline.modelKey] ?? 1.0
        let trimmed = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let deltaTokens: Int
        if trimmed.isEmpty {
            deltaTokens = 0
        } else {
            let rawTokens = ContextPruner.estimatedTokenCount(partialText) + 4
            deltaTokens = max(1, Int(round(Double(rawTokens) * ratio)))
        }

        let historyTokens = baseline.baseHistoryTokens + deltaTokens
        let total = baseline.systemAndToolsTokens + historyTokens

        let entry = Entry(
            count: total,
            contextWindowTokens: baseline.contextWindowTokens,
            inputBudgetTokens: baseline.inputBudgetTokens,
            systemAndToolsTokens: baseline.systemAndToolsTokens,
            historyTokens: historyTokens,
            draftTokens: 0,
            toolSchemaTokens: baseline.toolSchemaTokens,
            isEstimated: !baseline.isServerAnchored || deltaTokens > 0,
            didPrune: baseline.didPrune,
            modelName: settings.modelName,
            calibrationRatio: ratio
        )
        setEntry(entry, for: conversationId, persistChanges: false)
    }

    func handleUsageReceived(
        conversationId: String,
        conversation: Conversation?,
        settings: OpenAISettings,
        servers: [MCPServer],
        promptTokens: Int,
        sentEstimatedInputTokens: Int,
        outputContent: String,
        outputReasoning: String?,
        outputToolCalls: [ToolCallItem]?,
        serverCompletionTokens: Int?,
        allowCalibration: Bool = true
    ) {
        guard promptTokens > 0 else { return }
        let mKey = modelKey(for: settings)

        if allowCalibration, sentEstimatedInputTokens >= 200 {
            let rawSample = Double(promptTokens) / Double(sentEstimatedInputTokens)
            let clampedSample = min(2.0, max(0.5, rawSample))
            let updatedRatio: Double
            if let existing = calibrationRatios[mKey], existing != 1.0 {
                updatedRatio = existing * 0.70 + clampedSample * 0.30
            } else {
                updatedRatio = clampedSample
            }
            calibrationRatios[mKey] = updatedRatio
        }

        let ratio = calibrationRatios[mKey] ?? 1.0
        let hasReasoning = !(outputReasoning?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasTools = !(outputToolCalls?.isEmpty ?? true)
        let hasContent = !outputContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let postStepDelta: Int
        if !hasReasoning && !hasTools, let completion = serverCompletionTokens, completion >= 0 {
            postStepDelta = completion
        } else if hasContent || hasTools {
            let assistantMsg = ChatMessage(
                role: .assistant,
                content: outputContent,
                toolCalls: outputToolCalls
            )
            postStepDelta = max(0, Int(round(Double(ContextPruner.estimatedTokens(for: assistantMsg)) * ratio)))
        } else {
            postStepDelta = 0
        }

        let contextLimit = ContextPruner.effectiveContextLimit(for: settings)
        let inputBudget = ContextPruner.inputBudgetTokens(for: contextLimit)
        let baseline = liveBaselines[conversationId]
        let systemTokens = min(promptTokens, baseline?.systemAndToolsTokens ?? 0)
        let toolSchemaTokens = baseline?.toolSchemaTokens ?? 0
        let historyTokens = max(0, promptTokens - systemTokens + postStepDelta)
        let total = promptTokens + postStepDelta

        liveBaselines[conversationId] = LiveRequestBaseline(
            modelKey: mKey,
            systemAndToolsTokens: systemTokens,
            toolSchemaTokens: toolSchemaTokens,
            baseHistoryTokens: max(0, promptTokens - systemTokens),
            inputBudgetTokens: baseline?.inputBudgetTokens ?? inputBudget,
            contextWindowTokens: baseline?.contextWindowTokens ?? contextLimit,
            didPrune: baseline?.didPrune ?? false,
            isServerAnchored: true
        )

        if let conversation {
            exactAnchors[conversationId] = ExactAnchor(
                messageFingerprint: messagesFingerprint(conversation.effectiveModelMessages),
                modelKey: mKey,
                systemPromptHash: settings.systemPrompt.hashValue,
                serversFingerprint: serversFingerprint(servers),
                workspaceVersion: LocalWorkspaceManager.workspaceVersion(for: conversationId),
                promptTokens: promptTokens,
                postStepDeltaTokens: postStepDelta,
                systemAndToolsTokens: systemTokens,
                toolSchemaTokens: toolSchemaTokens,
                inputBudgetTokens: baseline?.inputBudgetTokens ?? inputBudget,
                contextWindowTokens: baseline?.contextWindowTokens ?? contextLimit,
                didPrune: baseline?.didPrune ?? false
            )
        }

        draftBases[conversationId] = DraftBaseSnapshot(
            baseTotal: max(0, total),
            systemAndToolsTokens: systemTokens,
            historyTokens: historyTokens,
            toolSchemaTokens: toolSchemaTokens,
            inputBudgetTokens: baseline?.inputBudgetTokens ?? inputBudget,
            contextWindowTokens: baseline?.contextWindowTokens ?? contextLimit,
            isServerAnchored: true,
            didPrune: baseline?.didPrune ?? false,
            modelName: settings.modelName,
            calibrationRatio: ratio
        )

        let entry = Entry(
            count: total,
            contextWindowTokens: baseline?.contextWindowTokens ?? contextLimit,
            inputBudgetTokens: baseline?.inputBudgetTokens ?? inputBudget,
            systemAndToolsTokens: systemTokens,
            historyTokens: historyTokens,
            draftTokens: 0,
            toolSchemaTokens: toolSchemaTokens,
            isEstimated: false,
            didPrune: baseline?.didPrune ?? false,
            modelName: settings.modelName,
            calibrationRatio: ratio
        )
        setEntry(entry, for: conversationId, persistChanges: true)
    }

    func syncExactAnchorMessages(
        conversation: Conversation,
        settings: OpenAISettings,
        servers: [MCPServer]
    ) {
        let effectiveSettings = settings.resolvedSettings(for: conversation)
        let mKey = modelKey(for: effectiveSettings)
        let contextLimit = ContextPruner.effectiveContextLimit(for: effectiveSettings)
        let serversFP = serversFingerprint(servers)
        guard let existing = exactAnchors[conversation.id],
              existing.modelKey == mKey,
              existing.systemPromptHash == effectiveSettings.systemPrompt.hashValue,
              existing.serversFingerprint == serversFP,
              existing.contextWindowTokens == contextLimit else {
            return
        }
        exactAnchors[conversation.id] = ExactAnchor(
            messageFingerprint: messagesFingerprint(conversation.effectiveModelMessages),
            modelKey: existing.modelKey,
            systemPromptHash: existing.systemPromptHash,
            serversFingerprint: existing.serversFingerprint,
            workspaceVersion: LocalWorkspaceManager.workspaceVersion(for: conversation.id),
            promptTokens: existing.promptTokens,
            postStepDeltaTokens: existing.postStepDeltaTokens,
            systemAndToolsTokens: existing.systemAndToolsTokens,
            toolSchemaTokens: existing.toolSchemaTokens,
            inputBudgetTokens: existing.inputBudgetTokens,
            contextWindowTokens: existing.contextWindowTokens,
            didPrune: existing.didPrune
        )
    }

    func endLiveSession(conversationId: String) {
        liveBaselines.removeValue(forKey: conversationId)
        schedulePersist()
    }

    func remove(_ conversationId: String) {
        exactAnchors.removeValue(forKey: conversationId)
        liveBaselines.removeValue(forKey: conversationId)
        draftBases.removeValue(forKey: conversationId)
        guard entries.removeValue(forKey: conversationId) != nil else { return }
        schedulePersist()
    }

    private func setEntry(_ entry: Entry, for conversationId: String, persistChanges: Bool) {
        if entries[conversationId] != entry {
            entries[conversationId] = entry
        }
        if persistChanges {
            schedulePersist()
        }
    }

    private func schedulePersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    private func persistNow() {
        pendingPersistTask = nil
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: entriesStorageKey)
        }
        if let ratioData = try? JSONEncoder().encode(calibrationRatios) {
            UserDefaults.standard.set(ratioData, forKey: ratiosStorageKey)
        }
    }

    private func modelKey(for settings: OpenAISettings) -> String {
        "\(settings.activeProfileId)::\(settings.modelName)"
    }

    private func serversFingerprint(_ servers: [MCPServer]) -> String {
        var hasher = Hasher()
        let enabledServers = servers.filter { $0.isEnabled }
        hasher.combine(enabledServers.count)
        for server in enabledServers {
            hasher.combine(server.id)
            hasher.combine(server.name)
            let enabledTools = server.tools.filter { $0.isEnabled }
            hasher.combine(enabledTools.count)
            for tool in enabledTools {
                hasher.combine(tool.rawName)
                hasher.combine(tool.name)
                hasher.combine(tool.description)
                hasher.combine(tool.inputSchemaJSON.utf8.count)
            }
        }
        return String(hasher.finalize())
    }

    private func messagesFingerprint(_ messages: [ChatMessage]) -> Int {
        Self.computeMessagesFingerprint(messages)
    }

    nonisolated private static func computeMessagesFingerprint(_ messages: [ChatMessage]) -> Int {
        var hasher = Hasher()
        hasher.combine(messages.count)
        for msg in messages {
            hasher.combine(msg.id)
            hasher.combine(msg.role)
            hasher.combine(msg.content.utf8.count)
            hasher.combine(msg.content)
            hasher.combine(msg.toolCallId)
            hasher.combine(msg.attachments?.count ?? 0)
            if let atts = msg.attachments {
                for att in atts {
                    hasher.combine(att.id)
                    hasher.combine(att.workspacePath)
                    hasher.combine(att.textContent?.utf8.count ?? 0)
                }
            }
            if let calls = msg.toolCalls {
                hasher.combine(calls.count)
                for call in calls {
                    hasher.combine(call.id)
                    hasher.combine(call.name)
                    hasher.combine(call.arguments.utf8.count)
                }
            }
        }
        return hasher.finalize()
    }

    private func resolvedToolContext(
        conversationId: String,
        servers: [MCPServer],
        serversFP: String,
        inputBudget: Int,
        precomputedWorkspaceNotice: String? = nil
    ) -> (schemaTokens: Int, extraNotice: String?) {
        let workspaceNotice = precomputedWorkspaceNotice ?? LocalWorkspaceManager.shared.catalogNotice(for: conversationId, inputBudgetTokens: inputBudget)
        if let cached = cachedToolContext,
           cached.fingerprint == serversFP,
           cached.inputBudgetTokens == inputBudget {
            let combinedNotice = Self.combineSystemNotices(
                cached.extraSystemNotice,
                workspaceNotice,
                TaskPlanTools.systemNotice
            )
            return (cached.schemaTokens, combinedNotice)
        }

        let prepared = OpenAIService.shared.prepareTools(servers: servers)
        let availableTools = prepared.tools
        let builtInDefs = LocalWorkspaceTools.allDefinitions
            + [TaskPlanTools.definition]
            + RuntimeInspectionTools.allDefinitions
            + [SubtaskDelegationTools.definition, UserPromptTools.definition]
        let schemaTokens: Int
        let mcpNotice: String?

        if availableTools.isEmpty {
            schemaTokens = ContextPruner.toolSchemaTokens(builtInDefs)
            mcpNotice = nil
        } else {
            let useDiscovery = MCPToolDiscovery.shouldUseDiscovery(tools: availableTools, inputBudgetTokens: inputBudget)
            if useDiscovery {
                schemaTokens = ContextPruner.toolSchemaTokens(
                    builtInDefs + [MCPToolDiscovery.definition, MCPToolDiscovery.callToolDefinition]
                )
                mcpNotice = MCPToolDiscovery.catalogNotice(for: availableTools)
            } else {
                schemaTokens = ContextPruner.toolSchemaTokens(builtInDefs + availableTools.map(\.definition))
                mcpNotice = nil
            }
        }

        cachedToolContext = CachedToolContext(
            fingerprint: serversFP,
            inputBudgetTokens: inputBudget,
            schemaTokens: schemaTokens,
            extraSystemNotice: mcpNotice
        )
        return (schemaTokens, Self.combineSystemNotices(mcpNotice, workspaceNotice, TaskPlanTools.systemNotice))
    }

    private static func combineSystemNotices(_ notices: String?...) -> String? {
        let parts = notices
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
