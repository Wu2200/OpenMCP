import Combine
import SwiftUI
import UIKit

private struct ChatCellLayoutInvalidatorKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var chatCellLayoutInvalidator: () -> Void {
        get { self[ChatCellLayoutInvalidatorKey.self] }
        set { self[ChatCellLayoutInvalidatorKey.self] = newValue }
    }
}

enum ChatListRowItem: Identifiable, Equatable {
    case userTurn(
        turn: MessageDisplayTurn,
        isEditing: Bool,
        isGeneratingGlobal: Bool
    )
    case streamingProcess(
        turn: MessageDisplayTurn,
        statusText: String,
        thinkingStartTime: Date?,
        hasBodyText: Bool,
        liveReasoning: String,
        isStreamingReasoning: Bool,
        liveReasoningStartTime: Date?,
        liveReasoningDuration: TimeInterval?
    )
    case editingAssistantTurn(
        turn: MessageDisplayTurn
    )
    case assistantProcess(
        turnId: String,
        toolCalls: [ToolCallItem],
        reasoningContent: String,
        steps: [AssistantTurnStep],
        hasBodyText: Bool,
        createdAt: Date,
        totalDurationSeconds: TimeInterval?
    )
    case assistantProse(
        id: String,
        turnId: String,
        text: CachedNSAttributedText,
        topInset: CGFloat,
        bottomInset: CGFloat,
        isStreamingTrailing: Bool
    )
    case assistantBlockquote(
        id: String,
        turnId: String,
        text: CachedNSAttributedText,
        topInset: CGFloat,
        bottomInset: CGFloat,
        isStreamingTrailing: Bool
    )
    case assistantCode(
        id: String,
        turnId: String,
        language: String,
        code: String,
        topInset: CGFloat,
        bottomInset: CGFloat,
        isStreaming: Bool
    )
    case assistantTable(
        id: String,
        turnId: String,
        headers: [String],
        alignments: [HorizontalAlignment],
        rows: [[String]],
        topInset: CGFloat,
        bottomInset: CGFloat
    )
    case assistantDivider(
        id: String,
        turnId: String,
        topInset: CGFloat,
        bottomInset: CGFloat
    )
    case assistantActions(
        turn: MessageDisplayTurn,
        isGeneratingGlobal: Bool
    )
    case generatingStatus(statusText: String, startDate: Date)
    case errorBanner(message: String, canRetry: Bool)
    case compactionDivider(checkpoint: CompactionCheckpoint, isExpanded: Bool)
    case historyLoadMore(remainingCount: Int, isLoading: Bool)

    static let historyLoadMoreId = "__history_load_more__"

    var id: String {
        switch self {
        case .userTurn(let turn, _, _):
            return "turn_\(turn.id)"
        case .streamingProcess(let turn, _, _, _, _, _, _, _):
            return "sproc_\(turn.id)"
        case .editingAssistantTurn(let turn):
            return "edit_\(turn.id)"
        case .assistantProcess(let turnId, _, _, _, _, _, _):
            return "proc_\(turnId)"
        case .assistantProse(let id, _, _, _, _, _):
            return id
        case .assistantBlockquote(let id, _, _, _, _, _):
            return id
        case .assistantCode(let id, _, _, _, _, _, _):
            return id
        case .assistantTable(let id, _, _, _, _, _, _):
            return id
        case .assistantDivider(let id, _, _, _):
            return id
        case .assistantActions(let turn, _):
            return "act_\(turn.id)"
        case .generatingStatus:
            return "__generating_status__"
        case .errorBanner:
            return "__error_banner__"
        case .compactionDivider(let checkpoint, _):
            return "compaction_\(checkpoint.id)"
        case .historyLoadMore:
            return Self.historyLoadMoreId
        }
    }

    var turnId: String? {
        switch self {
        case .userTurn(let turn, _, _):
            return turn.id
        case .streamingProcess(let turn, _, _, _, _, _, _, _):
            return turn.id
        case .editingAssistantTurn(let turn):
            return turn.id
        case .assistantProcess(let turnId, _, _, _, _, _, _):
            return turnId
        case .assistantProse(_, let turnId, _, _, _, _):
            return turnId
        case .assistantBlockquote(_, let turnId, _, _, _, _):
            return turnId
        case .assistantCode(_, let turnId, _, _, _, _, _):
            return turnId
        case .assistantTable(_, let turnId, _, _, _, _, _):
            return turnId
        case .assistantDivider(_, let turnId, _, _):
            return turnId
        case .assistantActions(let turn, _):
            return turn.id
        case .generatingStatus, .errorBanner, .compactionDivider, .historyLoadMore:
            return nil
        }
    }
}

enum ChatListRowBuilder {
    private struct CacheKey: Equatable {
        let conversationId: String?
        let turnsRevision: Int
        let droppedTrailingEmpty: Bool
        let workspaceVersion: Int
        let backgroundHex: String
        let accentHex: String
        let isGenerating: Bool
        let editingTurnId: String?
        let statusText: String
        let thinkingStartTime: Date?
        let errorMessage: String?
        let compactionId: String?
        let compactionSummaryByteCount: Int
        let isCompactionExpanded: Bool
        let firstTurnId: String?
        let hiddenOlderTurnCount: Int
        let isLoadingOlderTurns: Bool
    }

    @MainActor private static var lastCacheKey: CacheKey? = nil
    @MainActor private static var lastCachedItems: [ChatListRowItem] = []

    @MainActor
    static func buildCached(
        turns: [MessageDisplayTurn],
        turnsRevision: Int,
        droppedTrailingEmpty: Bool,
        theme: AppThemePalette,
        isGenerating: Bool,
        editingTurnId: String?,
        statusText: String,
        thinkingStartTime: Date?,
        errorMessage: String?,
        conversationId: String? = nil,
        compactionCheckpoint: CompactionCheckpoint? = nil,
        isCompactionExpanded: Bool = false,
        hiddenOlderTurnCount: Int = 0,
        isLoadingOlderTurns: Bool = false
    ) -> [ChatListRowItem] {
        let key = CacheKey(
            conversationId: conversationId,
            turnsRevision: turnsRevision,
            droppedTrailingEmpty: droppedTrailingEmpty,
            workspaceVersion: LocalWorkspaceManager.workspaceVersion(for: conversationId),
            backgroundHex: theme.backgroundHex,
            accentHex: theme.accentHex,
            isGenerating: isGenerating,
            editingTurnId: editingTurnId,
            statusText: statusText,
            thinkingStartTime: thinkingStartTime,
            errorMessage: errorMessage,
            compactionId: compactionCheckpoint?.id,
            compactionSummaryByteCount: compactionCheckpoint?.summaryContent.utf8.count ?? 0,
            isCompactionExpanded: isCompactionExpanded,
            firstTurnId: turns.first?.id,
            hiddenOlderTurnCount: hiddenOlderTurnCount,
            isLoadingOlderTurns: isLoadingOlderTurns
        )
        if lastCacheKey == key {
            return lastCachedItems
        }
        let items = build(
            turns: turns,
            theme: theme,
            isGenerating: isGenerating,
            editingTurnId: editingTurnId,
            statusText: statusText,
            thinkingStartTime: thinkingStartTime,
            errorMessage: errorMessage,
            conversationId: conversationId,
            compactionCheckpoint: compactionCheckpoint,
            isCompactionExpanded: isCompactionExpanded,
            hiddenOlderTurnCount: hiddenOlderTurnCount,
            isLoadingOlderTurns: isLoadingOlderTurns
        )
        lastCacheKey = key
        lastCachedItems = items
        return items
    }

    static func build(
        turns: [MessageDisplayTurn],
        theme: AppThemePalette,
        isGenerating: Bool,
        editingTurnId: String?,
        statusText: String,
        thinkingStartTime: Date?,
        errorMessage: String?,
        conversationId: String? = nil,
        compactionCheckpoint: CompactionCheckpoint? = nil,
        isCompactionExpanded: Bool = false,
        hiddenOlderTurnCount: Int = 0,
        isLoadingOlderTurns: Bool = false
    ) -> [ChatListRowItem] {
        var items: [ChatListRowItem] = []
        items.reserveCapacity(turns.count * 3 + 4)

        if hiddenOlderTurnCount > 0 {
            items.append(.historyLoadMore(remainingCount: hiddenOlderTurnCount, isLoading: isLoadingOlderTurns))
        }

        func appendCheckpointIfNeeded(for turn: MessageDisplayTurn) {
            if let cp = compactionCheckpoint,
               turn.underlyingMessageIds.contains(cp.compactedThroughMessageId) {
                items.append(.compactionDivider(checkpoint: cp, isExpanded: isCompactionExpanded))
            }
        }

        for (index, turn) in turns.enumerated() {
            if turn.role == .user {
                items.append(
                    .userTurn(
                        turn: turn,
                        isEditing: editingTurnId == turn.id,
                        isGeneratingGlobal: isGenerating
                    )
                )
                appendCheckpointIfNeeded(for: turn)
                continue
            }

            if editingTurnId == turn.id {
                items.append(.editingAssistantTurn(turn: turn))
                appendCheckpointIfNeeded(for: turn)
                continue
            }

            let isLastAssistant = (index == turns.count - 1)
            if isGenerating && isLastAssistant {
                let hasBody = !turn.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                items.append(
                    .streamingProcess(
                        turn: turn,
                        statusText: statusText,
                        thinkingStartTime: thinkingStartTime,
                        hasBodyText: hasBody,
                        liveReasoning: turn.reasoningContent,
                        isStreamingReasoning: false,
                        liveReasoningStartTime: nil,
                        liveReasoningDuration: nil
                    )
                )
                appendCheckpointIfNeeded(for: turn)
                continue
            }

            let hasNonPlanTools = turn.toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
            let hasProcess = hasNonPlanTools || !turn.reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let trimmedText = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let segments = trimmedText.isEmpty ? [] : MarkdownRenderCache.shared.segments(for: turn.content, theme: theme, conversationId: conversationId)
            let showTopProcessBar = hasProcess || (!segments.isEmpty && turn.totalDurationSeconds != nil)

            if showTopProcessBar {
                items.append(
                    .assistantProcess(
                        turnId: turn.id,
                        toolCalls: turn.toolCalls,
                        reasoningContent: turn.reasoningContent,
                        steps: turn.steps,
                        hasBodyText: !segments.isEmpty,
                        createdAt: turn.createdAt,
                        totalDurationSeconds: turn.totalDurationSeconds
                    )
                )
            }

            for (segIdx, seg) in segments.enumerated() {
                let topInset: CGFloat = (segIdx == 0) ? (showTopProcessBar ? 2 : 3) : 4
                let bottomInset: CGFloat = (segIdx == segments.count - 1) ? 3 : 4
                let segRowId = "seg_\(turn.id)_\(seg.id)_\(segIdx)"

                switch seg {
                case .prose(_, let text):
                    items.append(
                        .assistantProse(
                            id: segRowId,
                            turnId: turn.id,
                            text: text,
                            topInset: topInset,
                            bottomInset: bottomInset,
                            isStreamingTrailing: false
                        )
                    )
                case .blockquote(_, let text):
                    items.append(
                        .assistantBlockquote(
                            id: segRowId,
                            turnId: turn.id,
                            text: text,
                            topInset: topInset,
                            bottomInset: bottomInset,
                            isStreamingTrailing: false
                        )
                    )
                case .codeBlock(_, let language, let code):
                    items.append(
                        .assistantCode(
                            id: segRowId,
                            turnId: turn.id,
                            language: language,
                            code: code,
                            topInset: topInset,
                            bottomInset: bottomInset,
                            isStreaming: false
                        )
                    )
                case .table(_, let headers, let alignments, let rows):
                    items.append(
                        .assistantTable(
                            id: segRowId,
                            turnId: turn.id,
                            headers: headers,
                            alignments: alignments,
                            rows: rows,
                            topInset: topInset,
                            bottomInset: bottomInset
                        )
                    )
                case .divider:
                    items.append(
                        .assistantDivider(
                            id: segRowId,
                            turnId: turn.id,
                            topInset: topInset,
                            bottomInset: bottomInset
                        )
                    )
                }
            }

            if hasProcess || !segments.isEmpty {
                items.append(
                    .assistantActions(
                        turn: turn,
                        isGeneratingGlobal: isGenerating
                    )
                )
            }
            appendCheckpointIfNeeded(for: turn)
        }

        if isGenerating && turns.last?.role != .assistant {
            items.append(
                .generatingStatus(
                    statusText: statusText,
                    startDate: thinkingStartTime ?? Date()
                )
            )
        }

        if let err = errorMessage {
            items.append(
                .errorBanner(
                    message: err,
                    canRetry: !turns.isEmpty
                )
            )
        }

        return items
    }
}

private enum ChatCellReuseKind {
    static let userTurn = "ChatCell_User"
    static let streamingAssistant = "ChatCell_Streaming"
    static let editingAssistant = "ChatCell_Editing"
    static let assistantProcess = "ChatCell_Process"
    static let assistantProse = "ChatCell_Prose"
    static let assistantBlockquote = "ChatCell_Blockquote"
    static let assistantCode = "ChatCell_Code"
    static let assistantTable = "ChatCell_Table"
    static let assistantDivider = "ChatCell_Divider"
    static let assistantActions = "ChatCell_Actions"
    static let generatingStatus = "ChatCell_Status"
    static let errorBanner = "ChatCell_Error"
    static let compactionDivider = "ChatCell_Compaction"
    static let historyLoadMore = "ChatCell_HistoryLoadMore"

    static func identifier(for item: ChatListRowItem) -> String {
        switch item {
        case .userTurn: return userTurn
        case .streamingProcess: return streamingAssistant
        case .editingAssistantTurn: return editingAssistant
        case .assistantProcess: return assistantProcess
        case .assistantProse: return assistantProse
        case .assistantBlockquote: return assistantBlockquote
        case .assistantCode: return assistantCode
        case .assistantTable: return assistantTable
        case .assistantDivider: return assistantDivider
        case .assistantActions: return assistantActions
        case .generatingStatus: return generatingStatus
        case .errorBanner: return errorBanner
        case .compactionDivider: return compactionDivider
        case .historyLoadMore: return historyLoadMore
        }
    }
}

@MainActor
final class ChatTableInspectorBridge {
    weak var controller: ChatMessagesTableViewController?

    func makeReport(conversationTitle: String) -> String {
        guard let vc = controller else {
            return "OpenMCP 对话布局诊断报告\n尚未挂载对话表格控制器。"
        }
        return vc.buildDiagnosticsReport()
    }
}

@MainActor
private final class ChatRowHeightCache {
    static let shared = ChatRowHeightCache()

    private var storage: [String: CGFloat] = [:]

    private func makeKey(conversationId: String, rowId: String, widthBucket: Int, stateKey: String) -> String {
        "\(conversationId)|\(rowId)|\(widthBucket)|\(stateKey)"
    }

    func height(conversationId: String, rowId: String, width: CGFloat, stateKey: String) -> CGFloat? {
        storage[makeKey(conversationId: conversationId, rowId: rowId, widthBucket: Int(round(width)), stateKey: stateKey)]
    }

    func store(_ height: CGFloat, conversationId: String, rowId: String, width: CGFloat, stateKey: String) {
        guard height > 4 else { return }
        if storage.count > 4_000 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[makeKey(conversationId: conversationId, rowId: rowId, widthBucket: Int(round(width)), stateKey: stateKey)] = height
    }

    static func estimate(for item: ChatListRowItem, rowWidth: CGFloat, foldState: TurnFoldState) -> CGFloat {
        switch item {
        case .generatingStatus:
            return 44
        case .historyLoadMore:
            return 44
        case .errorBanner(let msg, _):
            let lines = max(1, (msg.count + 24) / 25)
            return CGFloat(58 + lines * 18)
        case .userTurn(let turn, let isEditing, _):
            if isEditing {
                return 160
            }
            var total: CGFloat = 44
            for att in turn.attachments {
                total += (att.kind == .image) ? 176 : 82
            }
            let trimmed = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if ChatAttachment.shouldPackageAsLongText(trimmed) {
                    total += 82
                } else {
                    let charsPerLine = max(14, Int((rowWidth - 68) / 15.5))
                    let explicitNewlines = trimmed.utf8.filter { $0 == 0x0A }.count
                    let wrappedLines = max(1, (trimmed.count + charsPerLine - 1) / charsPerLine + explicitNewlines)
                    total += CGFloat(wrappedLines) * 21.5 + 20
                }
            }
            return max(74, total)

        case .streamingProcess(let turn, _, _, let hasBodyText, let liveReasoning, _, _, _):
            let trimmedR = liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            let nonPlanCount = turn.toolCalls.filter { !TaskPlanTools.isTaskPlanTool($0.name) }.count
            let hasProcess = nonPlanCount > 0 || !trimmedR.isEmpty
            if !hasProcess {
                return 30
            }
            if hasBodyText && !foldState.isProcessExpanded {
                return 30
            }
            var total: CGFloat = 37
            let entriesCount = nonPlanCount + max(trimmedR.isEmpty ? 0 : 1, turn.steps.filter { !$0.trimmedReasoning.isEmpty }.count)
            total += CGFloat(min(4, entriesCount)) * 28
            return total

        case .editingAssistantTurn:
            return 180

        case .assistantProcess(_, let toolCalls, let reasoningContent, let steps, _, _, _):
            let hasReasoning = !reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let nonPlanCount = toolCalls.filter { !TaskPlanTools.isTaskPlanTool($0.name) }.count
            if nonPlanCount == 0 && !hasReasoning {
                return 24
            }
            if !foldState.isProcessExpanded {
                return 30
            }
            if nonPlanCount == 0 && hasReasoning && steps.filter({ !$0.trimmedReasoning.isEmpty }).count <= 1 {
                return 36 + min(480, max(60, CGFloat(reasoningContent.count) * 0.25))
            }
            let reasoningStepCount = max(hasReasoning ? 1 : 0, steps.filter { !$0.trimmedReasoning.isEmpty }.count)
            let totalEntries = nonPlanCount + reasoningStepCount
            let displayedEntries = foldState.isShowingAllToolCalls ? totalEntries : min(4, totalEntries)
            var total: CGFloat = 36 + CGFloat(displayedEntries) * 28
            if totalEntries > 4 {
                total += 22
            }
            total += CGFloat(foldState.expandedToolCallIndices.count) * 115
            total += CGFloat(foldState.expandedReasoningIds.count) * 120
            return total

        case .assistantProse(_, _, let text, let topInset, let bottomInset, _):
            let proseWidth = max(40, rowWidth - 3)
            let h = MarkdownTextMeasurer.shared.cachedHeight(renderKey: text.key, width: proseWidth)
                ?? MarkdownTextMeasurer.estimatedHeight(for: text.sourceText, width: proseWidth, fontSize: 15, lineSpacing: 3.5, isBlockquote: false)
            return h + topInset + bottomInset

        case .assistantBlockquote(_, _, let text, let topInset, let bottomInset, _):
            let bqWidth = max(40, rowWidth - 25)
            let h = MarkdownTextMeasurer.shared.cachedHeight(renderKey: text.key, width: bqWidth)
                ?? MarkdownTextMeasurer.estimatedHeight(for: text.sourceText, width: bqWidth, fontSize: 14, lineSpacing: 3.5, isBlockquote: true)
            return h + 14 + topInset + bottomInset

        case .assistantCode(_, _, _, let code, let topInset, let bottomInset, _):
            var lineCount = 1
            for byte in code.utf8 where byte == 0x0A {
                lineCount += 1
            }
            let collapsible = lineCount > 8 || code.count > 360
            let bodyHeight: CGFloat = collapsible ? 186 : CGFloat(lineCount) * 18.0 + 22
            return 34 + bodyHeight + (collapsible ? 34 : 0) + topInset + bottomInset

        case .assistantTable(_, _, _, _, let rows, let topInset, let bottomInset):
            return CGFloat(rows.count + 1) * 36 + topInset + bottomInset

        case .assistantDivider(_, _, let topInset, let bottomInset):
            return 5 + topInset + bottomInset

        case .assistantActions:
            return 34

        case .compactionDivider(_, let isExpanded):
            return isExpanded ? 240 : 40
        }
    }
}

private final class StreamingTextRevealDriver: NSObject {
    private struct Span {
        let start: Int
        let end: Int
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
    }

    private static let fadeDuration: CFTimeInterval = 0.18
    private static let staggerStep: CFTimeInterval = 0.012
    private static let minAlpha: CGFloat = 0.35

    weak var textView: UITextView?
    private var baseAttr: NSAttributedString?
    private var previousPlain: NSString = ""
    private var spans: [Span] = []
    private var dirtyStart: Int = Int.max
    private var displayLink: CADisplayLink?
    private var currentKey: String = ""
    private var wasStreamingTrailing: Bool = false

    deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    func reset() {
        stopDisplayLink()
        spans.removeAll()
        dirtyStart = Int.max
        baseAttr = nil
        previousPlain = ""
        currentKey = ""
        wasStreamingTrailing = false
    }

    func apply(text: CachedNSAttributedText, isStreamingTrailing: Bool) {
        guard let tv = textView else { return }
        let keyChanged = (currentKey != text.key)
        if !keyChanged && wasStreamingTrailing == isStreamingTrailing {
            return
        }
        currentKey = text.key
        wasStreamingTrailing = isStreamingTrailing

        let target = text.attr
        if !isStreamingTrailing {
            stopDisplayLink()
            spans.removeAll()
            dirtyStart = Int.max
            baseAttr = nil
            previousPlain = ""
            tv.selectedTextRange = nil
            tv.contentOffset = .zero
            tv.attributedText = target
            tv.invalidateIntrinsicContentSize()
            return
        }

        let newStr = target.string as NSString
        let newLen = newStr.length
        if keyChanged {
            let oldLen = previousPlain.length
            if newLen > 1_200 {
                spans.removeAll()
                dirtyStart = Int.max
            } else if oldLen == 0 && newLen > 0 {
                if newLen <= 80 {
                    appendSpans(from: max(0, newLen - min(24, newLen)), to: newLen)
                }
            } else if newLen > oldLen && newStr.hasPrefix(previousPlain as String) {
                appendSpans(from: oldLen, to: newLen)
            } else if newLen < oldLen {
                spans.removeAll()
                dirtyStart = Int.max
            }
        }

        baseAttr = target
        previousPlain = newStr

        if spans.isEmpty {
            stopDisplayLink()
            dirtyStart = Int.max
            tv.selectedTextRange = nil
            tv.contentOffset = .zero
            tv.attributedText = target
            tv.invalidateIntrinsicContentSize()
        } else {
            tv.selectedTextRange = nil
            tv.contentOffset = .zero
            tv.attributedText = renderedAttributedString(base: target, at: CACurrentMediaTime())
            tv.invalidateIntrinsicContentSize()
            startDisplayLinkIfNeeded()
        }
    }

    private func appendSpans(from start: Int, to end: Int) {
        let delta = end - start
        guard delta > 0 else { return }
        let now = CACurrentMediaTime()
        spans.removeAll { now >= $0.startTime + $0.duration }

        let sliceCount: Int
        if delta >= 12 {
            sliceCount = 3
        } else if delta >= 4 {
            sliceCount = 2
        } else {
            sliceCount = 1
        }

        let baseSize = delta / sliceCount
        let remainder = delta % sliceCount
        var cursor = start
        for idx in 0..<sliceCount {
            let len = baseSize + (idx < remainder ? 1 : 0)
            guard len > 0 else { continue }
            let segStart = now + Double(idx) * Self.staggerStep
            spans.append(Span(start: cursor, end: cursor + len, startTime: segStart, duration: Self.fadeDuration))
            dirtyStart = min(dirtyStart, cursor)
            cursor += len
        }
        if spans.count > 16 {
            spans = Array(spans.suffix(16))
        }
    }

    private func renderedAttributedString(base: NSAttributedString, at now: CFTimeInterval) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: base)
        let totalLen = mutable.length
        guard totalLen > 0 else { return mutable }

        for span in spans {
            let s = max(0, min(span.start, totalLen))
            let e = max(s, min(span.end, totalLen))
            guard e > s else { continue }
            let rawProgress = max(0.0, min(1.0, (now - span.startTime) / span.duration))
            guard rawProgress < 1.0 else { continue }
            let inv = 1.0 - rawProgress
            let eased = 1.0 - inv * inv
            let alpha = Self.minAlpha + (1.0 - Self.minAlpha) * CGFloat(eased)
            applyAlpha(alpha, fromBase: base, toStorage: mutable, range: NSRange(location: s, length: e - s))
        }
        return mutable
    }

    private func applyAlpha(_ alpha: CGFloat, fromBase base: NSAttributedString, toStorage target: NSMutableAttributedString, range: NSRange) {
        base.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
            if let fg = attrs[.foregroundColor] as? UIColor {
                target.addAttribute(.foregroundColor, value: fg.withAlphaComponent(fg.cgColor.alpha * alpha), range: subRange)
            }
            if let bg = attrs[.backgroundColor] as? UIColor {
                target.addAttribute(.backgroundColor, value: bg.withAlphaComponent(bg.cgColor.alpha * alpha), range: subRange)
            }
            if let pillBg = attrs[.inlineCodePillColor] as? UIColor {
                target.addAttribute(.inlineCodePillColor, value: pillBg.withAlphaComponent(pillBg.cgColor.alpha * alpha), range: subRange)
            }
            if let pillBorder = attrs[.inlineCodePillBorderColor] as? UIColor {
                target.addAttribute(.inlineCodePillBorderColor, value: pillBorder.withAlphaComponent(pillBorder.cgColor.alpha * alpha), range: subRange)
            }
        }
    }

    private func restoreAttributes(fromBase base: NSAttributedString, toStorage target: NSMutableAttributedString, range: NSRange) {
        base.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
            if let fg = attrs[.foregroundColor] as? UIColor {
                target.addAttribute(.foregroundColor, value: fg, range: subRange)
            }
            if let bg = attrs[.backgroundColor] as? UIColor {
                target.addAttribute(.backgroundColor, value: bg, range: subRange)
            } else {
                target.removeAttribute(.backgroundColor, range: subRange)
            }
            if let pillBg = attrs[.inlineCodePillColor] as? UIColor {
                target.addAttribute(.inlineCodePillColor, value: pillBg, range: subRange)
            } else {
                target.removeAttribute(.inlineCodePillColor, range: subRange)
            }
            if let pillBorder = attrs[.inlineCodePillBorderColor] as? UIColor {
                target.addAttribute(.inlineCodePillBorderColor, value: pillBorder, range: subRange)
            } else {
                target.removeAttribute(.inlineCodePillBorderColor, range: subRange)
            }
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleTick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleTick() {
        guard let tv = textView, let base = baseAttr else {
            stopDisplayLink()
            return
        }
        let now = CACurrentMediaTime()
        spans.removeAll { now >= $0.startTime + $0.duration }

        let storage = tv.textStorage
        let totalLen = min(storage.length, base.length)
        guard totalLen > 0 else {
            if spans.isEmpty {
                dirtyStart = Int.max
                stopDisplayLink()
            }
            return
        }

        let startLoc = max(0, min(dirtyStart, totalLen))
        if startLoc < totalLen {
            storage.beginEditing()
            let dirtyRange = NSRange(location: startLoc, length: totalLen - startLoc)
            restoreAttributes(fromBase: base, toStorage: storage, range: dirtyRange)
            for span in spans {
                let s = max(0, min(span.start, totalLen))
                let e = max(s, min(span.end, totalLen))
                guard e > s else { continue }
                let rawProgress = max(0.0, min(1.0, (now - span.startTime) / span.duration))
                guard rawProgress < 1.0 else { continue }
                let inv = 1.0 - rawProgress
                let eased = 1.0 - inv * inv
                let alpha = Self.minAlpha + (1.0 - Self.minAlpha) * CGFloat(eased)
                applyAlpha(alpha, fromBase: base, toStorage: storage, range: NSRange(location: s, length: e - s))
            }
            storage.endEditing()
        }

        if spans.isEmpty {
            dirtyStart = Int.max
            stopDisplayLink()
        }
    }
}

private final class ChatProseTableViewCell: UITableViewCell, UITextViewDelegate {
    private let textView = SelectableUITextView()
    private let revealDriver = StreamingTextRevealDriver()
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    var onOpenWorkspaceFile: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.contentInsetAdjustmentBehavior = .never
        textView.contentInset = .zero
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 3, left: 2.5, bottom: 2, right: 2.5)
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.clipsToBounds = false
        textView.delaysContentTouches = false
        textView.delegate = self
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        revealDriver.textView = textView

        contentView.addSubview(textView)
        topConstraint = textView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
        bottomConstraint = textView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
        bottomConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            topConstraint,
            textView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 11.5),
            textView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -11.5),
            bottomConstraint
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        revealDriver.reset()
        onOpenWorkspaceFile = nil
        textView.selectedTextRange = nil
        textView.contentOffset = .zero
    }

    func configure(text: CachedNSAttributedText, theme: AppThemePalette, topInset: CGFloat, bottomInset: CGFloat, isStreamingTrailing: Bool, onOpenWorkspaceFile: ((String) -> Void)?) {
        self.onOpenWorkspaceFile = onOpenWorkspaceFile
        if abs(topConstraint.constant - topInset) > 0.2 {
            topConstraint.constant = topInset
        }
        if abs(bottomConstraint.constant + bottomInset) > 0.2 {
            bottomConstraint.constant = -bottomInset
        }
        textView.contentOffset = .zero
        let accent = UIColor(theme.accent)
        textView.tintColor = accent
        textView.linkTextAttributes = [
            .foregroundColor: accent
        ]
        revealDriver.apply(text: text, isStreamingTrailing: isStreamingTrailing)
    }

    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if let path = WorkspaceLinkCodec.relativePath(from: URL) {
            onOpenWorkspaceFile?(path)
            return false
        }
        return true
    }
}

private final class ChatBlockquoteTableViewCell: UITableViewCell, UITextViewDelegate {
    private let cardView = UIView()
    private let accentBar = UIView()
    private let textView = SelectableUITextView()
    private let revealDriver = StreamingTextRevealDriver()
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!
    var onOpenWorkspaceFile: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.layer.cornerRadius = 8
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true

        accentBar.translatesAutoresizingMaskIntoConstraints = false
        accentBar.layer.cornerRadius = 1.75

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.contentInsetAdjustmentBehavior = .never
        textView.contentInset = .zero
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 3, left: 2.5, bottom: 2, right: 2.5)
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.clipsToBounds = false
        textView.delaysContentTouches = false
        textView.delegate = self
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        revealDriver.textView = textView

        contentView.addSubview(cardView)
        cardView.addSubview(accentBar)
        cardView.addSubview(textView)

        topConstraint = cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4)
        bottomConstraint = cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
        bottomConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            topConstraint,
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            bottomConstraint,

            accentBar.topAnchor.constraint(equalTo: cardView.topAnchor),
            accentBar.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
            accentBar.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            accentBar.widthAnchor.constraint(equalToConstant: 3.5),

            textView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 7),
            textView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -7),
            textView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 9.5),
            textView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -7.5)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        revealDriver.reset()
        onOpenWorkspaceFile = nil
        textView.selectedTextRange = nil
        textView.contentOffset = .zero
    }

    func configure(text: CachedNSAttributedText, theme: AppThemePalette, topInset: CGFloat, bottomInset: CGFloat, isStreamingTrailing: Bool, onOpenWorkspaceFile: ((String) -> Void)?) {
        self.onOpenWorkspaceFile = onOpenWorkspaceFile
        if abs(topConstraint.constant - topInset) > 0.2 {
            topConstraint.constant = topInset
        }
        if abs(bottomConstraint.constant + bottomInset) > 0.2 {
            bottomConstraint.constant = -bottomInset
        }
        textView.contentOffset = .zero
        let accent = UIColor(theme.accent)
        cardView.backgroundColor = UIColor(theme.elevatedBackground).withAlphaComponent(0.6)
        accentBar.backgroundColor = accent.withAlphaComponent(0.8)
        textView.tintColor = accent
        textView.linkTextAttributes = [
            .foregroundColor: accent
        ]
        revealDriver.apply(text: text, isStreamingTrailing: isStreamingTrailing)
    }

    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if let path = WorkspaceLinkCodec.relativePath(from: URL) {
            onOpenWorkspaceFile?(path)
            return false
        }
        return true
    }
}

private final class ChatDividerTableViewCell: UITableViewCell {
    private let lineView = UIView()
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        lineView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(lineView)

        topConstraint = lineView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6)
        bottomConstraint = lineView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottomConstraint.priority = UILayoutPriority(750)

        NSLayoutConstraint.activate([
            topConstraint,
            lineView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            lineView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            lineView.heightAnchor.constraint(equalToConstant: 1),
            bottomConstraint
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(theme: AppThemePalette, topInset: CGFloat, bottomInset: CGFloat) {
        topConstraint.constant = topInset + 2
        bottomConstraint.constant = -(bottomInset + 2)
        lineView.backgroundColor = UIColor(theme.border)
    }
}

private struct ChatRowHostedView: View {
    let conversationId: String
    let item: ChatListRowItem
    let theme: AppThemePalette
    let rowAvailableWidth: CGFloat
    let streamingState: StreamingTurnState
    let foldState: TurnFoldState
    let onEditBegin: (MessageDisplayTurn) -> Void
    let onEditEnd: (MessageDisplayTurn) -> Void
    let onEditSave: (MessageDisplayTurn, String) -> Void
    let onEditAndResend: (MessageDisplayTurn, String) -> Void
    let onRetryTurn: (MessageDisplayTurn) -> Void
    let onForkTurn: (MessageDisplayTurn) -> Void
    let onDeleteTurn: (MessageDisplayTurn) -> Void
    let onRetryLastFromError: () -> Void
    let onToggleProcess: (String) -> Void
    let onDismissLivePreview: (String) -> Void
    let onToggleShowAllTools: (String) -> Void
    let onToggleToolCall: (String, Int) -> Void
    let onToggleReasoning: (String, String) -> Void
    let onInspectLiveToolCall: (String, Int) -> Void
    let onInspectLiveReasoning: (String, String) -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void
    let onOpenWorkspaceFile: (String) -> Void
    let onToggleCompactionExpanded: () -> Void
    let onLoadMoreHistory: () -> Void
    let onIntrinsicLayoutInvalidated: () -> Void

    private var innerAssistantWidth: CGFloat {
        max(220, rowAvailableWidth - 8)
    }

    var body: some View {
        Group {
            switch item {
            case .userTurn(let turn, let isEditing, let isGeneratingGlobal):
                UserMessageRowView(
                    turn: turn,
                    theme: theme,
                    availableWidth: rowAvailableWidth,
                    isEditing: isEditing,
                    isGenerating: isGeneratingGlobal,
                    onEditBegin: { onEditBegin(turn) },
                    onEditEnd: { onEditEnd(turn) },
                    onEditSave: { text in onEditSave(turn, text) },
                    onEditAndResend: { text in onEditAndResend(turn, text) },
                    onRetry: { onRetryTurn(turn) },
                    onFork: { onForkTurn(turn) },
                    onDelete: { onDeleteTurn(turn) }
                )

            case .streamingProcess(let turn, let statusText, let thinkingStartTime, let hasBodyText, let liveReasoning, let isStreamingReasoning, let liveReasoningStartTime, _):
                let trimmedR = liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasNonPlanTools = turn.toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
                let hasProcess = hasNonPlanTools || !trimmedR.isEmpty
                if !hasBodyText && !hasProcess {
                    ThinkingStatusView(
                        statusText: statusText,
                        startDate: thinkingStartTime ?? turn.createdAt,
                        theme: theme,
                        width: innerAssistantWidth,
                        isPaused: false
                    )
                    .frame(width: rowAvailableWidth, alignment: .center)
                } else {
                    AssistantProcessFoldView(
                        toolCalls: turn.toolCalls,
                        reasoningText: liveReasoning,
                        steps: turn.steps,
                        isStreamingReasoning: isStreamingReasoning,
                        liveReasoningStartDate: liveReasoningStartTime,
                        isLiveGenerating: true,
                        liveStatusText: statusText,
                        hasBodyText: hasBodyText,
                        totalDurationSeconds: nil,
                        startDate: thinkingStartTime ?? turn.createdAt,
                        theme: theme,
                        width: innerAssistantWidth,
                        isExpanded: foldState.isProcessExpanded,
                        isLivePreviewDismissed: foldState.isLivePreviewDismissed,
                        isShowingAllCalls: foldState.isShowingAllToolCalls,
                        expandedCallIndices: foldState.expandedToolCallIndices,
                        expandedReasoningIds: foldState.expandedReasoningIds,
                        onToggleExpanded: { onToggleProcess(turn.id) },
                        onDismissLivePreview: { onDismissLivePreview(turn.id) },
                        onToggleShowAll: { onToggleShowAllTools(turn.id) },
                        onToggleCall: { idx in onToggleToolCall(turn.id, idx) },
                        onToggleReasoning: { rid in onToggleReasoning(turn.id, rid) },
                        onInspectToolCall: { idx in onInspectLiveToolCall(turn.id, idx) },
                        onInspectReasoning: { rid in onInspectLiveReasoning(turn.id, rid) }
                    )
                    .equatable()
                    .frame(width: rowAvailableWidth, alignment: .center)
                }

            case .editingAssistantTurn(let turn):
                TurnEditEditorView(
                    initialText: MessageBubbleView.editableRawText(for: turn),
                    allowResend: false,
                    theme: theme,
                    onCancel: { onEditEnd(turn) },
                    onSave: { newText in onEditSave(turn, newText) },
                    onSaveAndResend: { _ in }
                )
                .frame(width: innerAssistantWidth)
                .frame(width: rowAvailableWidth, alignment: .leading)

            case .assistantProcess(let turnId, let toolCalls, let reasoningContent, let steps, let hasBodyText, let createdAt, let totalDurationSeconds):
                AssistantProcessFoldView(
                    toolCalls: toolCalls,
                    reasoningText: reasoningContent,
                    steps: steps,
                    isStreamingReasoning: false,
                    isLiveGenerating: false,
                    hasBodyText: hasBodyText,
                    totalDurationSeconds: totalDurationSeconds,
                    startDate: createdAt,
                    theme: theme,
                    width: innerAssistantWidth,
                    isExpanded: foldState.isProcessExpanded,
                    isShowingAllCalls: foldState.isShowingAllToolCalls,
                    expandedCallIndices: foldState.expandedToolCallIndices,
                    expandedReasoningIds: foldState.expandedReasoningIds,
                    onToggleExpanded: { onToggleProcess(turnId) },
                    onToggleShowAll: { onToggleShowAllTools(turnId) },
                    onToggleCall: { idx in onToggleToolCall(turnId, idx) },
                    onToggleReasoning: { rid in onToggleReasoning(turnId, rid) }
                )
                .equatable()
                .frame(width: rowAvailableWidth, alignment: .center)

            case .assistantCode(_, _, let language, let code, _, _, let isStreaming):
                CodeBlockCard(
                    language: language,
                    code: code,
                    theme: theme,
                    cardWidth: innerAssistantWidth,
                    isStreaming: isStreaming
                )
                .frame(width: rowAvailableWidth, alignment: .center)

            case .assistantTable(_, _, let headers, let alignments, let rows, _, _):
                MarkdownTableView(
                    headers: headers,
                    alignments: alignments,
                    rows: rows,
                    theme: theme,
                    tableMaxWidth: innerAssistantWidth
                )
                .frame(width: innerAssistantWidth, alignment: .leading)
                .frame(width: rowAvailableWidth, alignment: .center)

            case .assistantActions(let turn, let isGeneratingGlobal):
                TurnActionButtonsView(
                    turnId: turn.id,
                    copyText: MessageBubbleView.editableRawText(for: turn),
                    theme: theme,
                    isGenerating: isGeneratingGlobal,
                    onRetry: { onRetryTurn(turn) },
                    onEdit: { onEditBegin(turn) },
                    onFork: { onForkTurn(turn) },
                    onDelete: { onDeleteTurn(turn) }
                )
                .equatable()
                .frame(width: innerAssistantWidth, alignment: .leading)
                .frame(width: rowAvailableWidth, alignment: .center)

            case .generatingStatus(let statusText, let startDate):
                ThinkingStatusView(
                    statusText: statusText,
                    startDate: startDate,
                    theme: theme,
                    width: innerAssistantWidth,
                    isPaused: false
                )
                .padding(.vertical, 4)
                .frame(width: rowAvailableWidth, alignment: .center)

            case .errorBanner(let message, let canRetry):
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundColor(.red)
                        .font(.system(size: 15))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message)
                            .font(.system(size: 13))
                            .foregroundColor(theme.primaryText)

                        if canRetry {
                            Button(action: onRetryLastFromError) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise")
                                    Text("立即重试")
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(theme.accent)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.red.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.red.opacity(0.25), lineWidth: 1)
                )
                .frame(width: rowAvailableWidth, alignment: .leading)

            case .compactionDivider(let checkpoint, let isExpanded):
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onToggleCompactionExpanded) {
                        HStack(spacing: 8) {
                            Rectangle()
                                .fill(theme.border)
                                .frame(height: 0.75)

                            HStack(spacing: 5) {
                                Image(systemName: "rectangle.compress.vertical")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("以上 \(checkpoint.compactedMessageCount) 条历史已压缩为摘要 · \(isExpanded ? "收起" : "查看")")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundColor(theme.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(theme.elevatedBackground)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(theme.border.opacity(0.8), lineWidth: 0.75)
                            )
                            .fixedSize()

                            Rectangle()
                                .fill(theme.border)
                                .frame(height: 0.75)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("结构化上下文交接摘要")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(theme.accent)
                            Text(checkpoint.summaryContent)
                                .font(.system(size: 12))
                                .foregroundColor(theme.primaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )
                    }
                }
                .frame(width: rowAvailableWidth, alignment: .center)

            case .historyLoadMore(let remainingCount, let isLoading):
                Button(action: onLoadMoreHistory) {
                    HStack(spacing: 6) {
                        if isLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(theme.accent)
                            Text("正在加载更早对话…")
                                .font(.system(size: 12, weight: .medium))
                        } else {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("上滑或点击加载更早 \(remainingCount) 条对话")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .foregroundColor(theme.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(theme.elevatedBackground)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(theme.border.opacity(0.85), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .padding(.vertical, 4)
                .frame(width: rowAvailableWidth, alignment: .center)

            case .assistantProse, .assistantBlockquote, .assistantDivider:
                EmptyView()
            }
        }
        .transaction { transaction in
            transaction.animation = nil
        }
        .environment(\.chatCellLayoutInvalidator, onIntrinsicLayoutInvalidated)
        .environment(\.chatAttachmentPreviewer, onPreviewAttachment)
        .environment(\.workspaceFileOpener, onOpenWorkspaceFile)
        .environment(\.chatConversationId, conversationId)
    }
}

private final class SizingHostingController<Content: View>: UIHostingController<Content> {
    var onIdealHeightChanged: ((CGFloat) -> Void)?
    var shouldMeasureInLayoutSubviews: Bool = true
    private var lastReportedIdealHeight: CGFloat = 0

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard shouldMeasureInLayoutSubviews else { return }
        let width = view.bounds.width
        guard width > 24 else { return }
        let idealHeight = ceil(sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height)
        if abs(idealHeight - lastReportedIdealHeight) > 0.5 {
            lastReportedIdealHeight = idealHeight
            onIdealHeightChanged?(idealHeight)
        }
    }

    func syncMeasuredHeight(_ height: CGFloat) {
        lastReportedIdealHeight = height
    }

    func resetMeasuredHeight() {
        lastReportedIdealHeight = 0
    }
}

private final class ChatHostingTableViewCell: UITableViewCell {
    private var hostingController: SizingHostingController<ChatRowHostedView>?
    private var topConstraint: NSLayoutConstraint?
    private var bottomConstraint: NSLayoutConstraint?
    private(set) var currentRowId: String = ""
    private(set) var currentStateKey: String = ""
    private(set) var isActiveGeneratingRow: Bool = false
    private(set) var verticalInsetsSum: CGFloat = 12
    private var cachedRowAvailableWidth: CGFloat = max(260, UIScreen.main.bounds.width - 20)
    private(set) var cachedMeasuredHeight: CGFloat? = nil
    private var cachedMeasuredKey: String = ""
    var onCellIdealHeightChanged: ((ChatHostingTableViewCell, CGFloat) -> Void)?
    var onMeasuredHeight: ((String, String, CGFloat) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hostingController?.resetMeasuredHeight()
        cachedMeasuredHeight = nil
        cachedMeasuredKey = ""
        isActiveGeneratingRow = false
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
        guard let hc = hostingController else {
            return super.systemLayoutSizeFitting(
                targetSize,
                withHorizontalFittingPriority: horizontalFittingPriority,
                verticalFittingPriority: verticalFittingPriority
            )
        }
        let effectiveCellWidth = targetSize.width > 40 ? targetSize.width : (cachedRowAvailableWidth + 20)
        let availableW = max(260, effectiveCellWidth - 20)
        let key = "\(currentRowId)|\(currentStateKey)|\(Int(round(availableW)))"
        if let cached = cachedMeasuredHeight, cachedMeasuredKey == key {
            return CGSize(width: effectiveCellWidth, height: cached)
        }
        let fitted = hc.sizeThatFits(in: CGSize(width: availableW, height: CGFloat.greatestFiniteMagnitude))
        let h = max(16, ceil(fitted.height) + verticalInsetsSum)
        cachedMeasuredHeight = h
        cachedMeasuredKey = key
        hc.syncMeasuredHeight(max(0, h - verticalInsetsSum))
        if !isActiveGeneratingRow {
            hc.shouldMeasureInLayoutSubviews = false
            onMeasuredHeight?(currentRowId, currentStateKey, h)
        }
        return CGSize(width: effectiveCellWidth, height: h)
    }

    func measuredCellHeight(availableWidth: CGFloat) -> CGFloat {
        guard let hc = hostingController else { return bounds.height }
        let fitted = hc.sizeThatFits(in: CGSize(width: max(260, availableWidth), height: CGFloat.greatestFiniteMagnitude))
        let h = max(16, ceil(fitted.height) + verticalInsetsSum)
        cachedMeasuredHeight = h
        cachedMeasuredKey = "\(currentRowId)|\(currentStateKey)|\(Int(round(availableWidth)))"
        hc.syncMeasuredHeight(max(0, h - verticalInsetsSum))
        return h
    }

    func invalidateActiveMeasurement() {
        cachedMeasuredHeight = nil
        cachedMeasuredKey = ""
    }

    func markNeedsRemeasure() {
        cachedMeasuredHeight = nil
        cachedMeasuredKey = ""
        hostingController?.shouldMeasureInLayoutSubviews = true
    }

    func updateCachedIdealHeight(_ cellHeight: CGFloat, availableWidth: CGFloat) {
        cachedMeasuredHeight = cellHeight
        cachedMeasuredKey = "\(currentRowId)|\(currentStateKey)|\(Int(round(availableWidth)))"
    }

    func forceSyncLayout(availableWidth: CGFloat) {
        cachedRowAvailableWidth = availableWidth
        cachedMeasuredHeight = nil
        cachedMeasuredKey = ""
        guard let view = hostingController?.view else { return }
        view.invalidateIntrinsicContentSize()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.setNeedsDisplay()
    }

    func configure(
        rootView: ChatRowHostedView,
        rowId: String,
        stateKey: String,
        isActiveGeneratingRow: Bool,
        premeasuredHeight: CGFloat?,
        rowAvailableWidth: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        parentController: UIViewController
    ) {
        let rowChanged = (currentRowId != rowId)
        let stateChanged = (currentStateKey != stateKey)
        currentRowId = rowId
        currentStateKey = stateKey
        self.isActiveGeneratingRow = isActiveGeneratingRow
        cachedRowAvailableWidth = rowAvailableWidth
        verticalInsetsSum = topInset + bottomInset

        topConstraint?.constant = topInset
        bottomConstraint?.constant = -bottomInset

        let key = "\(rowId)|\(stateKey)|\(Int(round(rowAvailableWidth)))"
        if !isActiveGeneratingRow, let premeasuredHeight {
            cachedMeasuredHeight = premeasuredHeight
            cachedMeasuredKey = key
        } else if rowChanged || stateChanged || isActiveGeneratingRow {
            cachedMeasuredHeight = nil
            cachedMeasuredKey = ""
        }

        if let hc = hostingController {
            if hc.parent !== parentController {
                parentController.addChild(hc)
                hc.didMove(toParent: parentController)
            }
            hc.sizingOptions = isActiveGeneratingRow ? [] : [.intrinsicContentSize]
            hc.shouldMeasureInLayoutSubviews = (premeasuredHeight == nil) && !isActiveGeneratingRow
            if !isActiveGeneratingRow, let premeasuredHeight {
                hc.syncMeasuredHeight(max(0, premeasuredHeight - verticalInsetsSum))
            } else if rowChanged {
                hc.resetMeasuredHeight()
            }
            hc.rootView = rootView
            if premeasuredHeight == nil {
                hc.view.invalidateIntrinsicContentSize()
            }
            if rowChanged || stateChanged || isActiveGeneratingRow || premeasuredHeight == nil {
                hc.view.setNeedsLayout()
            }
        } else {
            let hc = SizingHostingController(rootView: rootView)
            hc.sizingOptions = isActiveGeneratingRow ? [] : [.intrinsicContentSize]
            hc.shouldMeasureInLayoutSubviews = (premeasuredHeight == nil) && !isActiveGeneratingRow
            if !isActiveGeneratingRow, let premeasuredHeight {
                hc.syncMeasuredHeight(max(0, premeasuredHeight - verticalInsetsSum))
            }
            hc.view.backgroundColor = .clear
            hc.view.clipsToBounds = false
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            hc.view.setContentHuggingPriority(.required, for: .vertical)
            hc.view.setContentCompressionResistancePriority(.required, for: .vertical)

            parentController.addChild(hc)
            contentView.addSubview(hc.view)

            let top = hc.view.topAnchor.constraint(equalTo: contentView.topAnchor, constant: topInset)
            let bottom = hc.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -bottomInset)
            bottom.priority = UILayoutPriority(750)
            topConstraint = top
            bottomConstraint = bottom

            NSLayoutConstraint.activate([
                top,
                hc.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
                hc.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
                bottom
            ])

            hc.didMove(toParent: parentController)
            hc.onIdealHeightChanged = { [weak self] idealHeight in
                guard let self else { return }
                self.onCellIdealHeightChanged?(self, idealHeight + self.verticalInsetsSum)
            }
            hostingController = hc
        }
    }
}

struct ChatMessagesTableView: UIViewControllerRepresentable {
    let conversationId: String
    let rows: [ChatListRowItem]
    let theme: AppThemePalette
    let isGenerating: Bool
    let autoFollowOutput: Bool
    let editingTurnId: String?
    let isKeyboardActive: Bool
    let scrollToBottomTrigger: Int
    let streamingState: StreamingTurnState
    let inspectorBridge: ChatTableInspectorBridge
    let onAutoFollowChanged: (Bool) -> Void
    let onUserScrollingChanged: (Bool) -> Void
    let onEditBegin: (MessageDisplayTurn) -> Void
    let onEditEnd: (MessageDisplayTurn) -> Void
    let onEditSave: (MessageDisplayTurn, String) -> Void
    let onEditAndResend: (MessageDisplayTurn, String) -> Void
    let onRetryTurn: (MessageDisplayTurn) -> Void
    let onForkTurn: (MessageDisplayTurn) -> Void
    let onDeleteTurn: (MessageDisplayTurn) -> Void
    let onRetryLastFromError: () -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void
    let onOpenWorkspaceFile: (String) -> Void
    let onToggleCompactionExpanded: () -> Void
    let onDismissKeyboard: () -> Void
    var onInitialPlacementReady: (() -> Void)? = nil
    var hasMoreHistory: Bool = false
    var onLoadMoreHistory: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> ChatMessagesTableViewController {
        let vc = ChatMessagesTableViewController()
        inspectorBridge.controller = vc
        vc.applyProps(self, isInitialMount: true)
        return vc
    }

    func updateUIViewController(_ uiViewController: ChatMessagesTableViewController, context: Context) {
        inspectorBridge.controller = uiViewController
        uiViewController.enqueuePropsUpdate(self)
    }
}

@MainActor
final class ChatMessagesTableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching, UIGestureRecognizerDelegate {
    private static let markdownPrewarmQueue = DispatchQueue(label: "openmcp.markdown.prewarm", qos: .utility)

    private let tableView = UITableView(frame: .zero, style: .plain)

    private var conversationId: String = ""
    private var baseRows: [ChatListRowItem] = []
    private var rows: [ChatListRowItem] = []
    private var theme: AppThemePalette = SoftThemePreset.warmOat.palette
    private var isGenerating: Bool = false
    private var autoFollowOutput: Bool = false
    private var editingTurnId: String? = nil
    private var isKeyboardActive: Bool = false
    private var isKeyboardVisible: Bool = false
    private var lastScrollToBottomTrigger: Int = 0
    private var streamingState: StreamingTurnState?
    private var foldStatesByConversation: [String: [String: TurnFoldState]] = [:]
    private var prewarmedRowIds: Set<String> = []

    private var onAutoFollowChanged: ((Bool) -> Void)?
    private var onUserScrollingChanged: ((Bool) -> Void)?
    private var onEditBegin: ((MessageDisplayTurn) -> Void)?
    private var onEditEnd: ((MessageDisplayTurn) -> Void)?
    private var onEditSave: ((MessageDisplayTurn, String) -> Void)?
    private var onEditAndResend: ((MessageDisplayTurn, String) -> Void)?
    private var onRetryTurn: ((MessageDisplayTurn) -> Void)?
    private var onForkTurn: ((MessageDisplayTurn) -> Void)?
    private var onDeleteTurn: ((MessageDisplayTurn) -> Void)?
    private var onRetryLastFromError: (() -> Void)?
    private var onPreviewAttachment: ((ChatAttachment) -> Void)?
    private var onOpenWorkspaceFile: ((String) -> Void)?
    private var onToggleCompactionExpanded: (() -> Void)?
    private var onDismissKeyboard: (() -> Void)?
    private var onInitialPlacementReady: (() -> Void)?
    private var hasMoreHistory: Bool = false
    private var onLoadMoreHistory: (() -> Void)?
    private var isRequestingMoreHistory: Bool = false

    private var didPerformInitialPlacement: Bool = false
    private var hasNotifiedInitialPlacement: Bool = false
    private var initialAutoFollowRequested: Bool = false
    private var lastKnownBoundsSize: CGSize = .zero
    private var isProgrammaticOffsetChange: Bool = false
    private var isAnimatingToBottom: Bool = false
    private var isApplyingBatchLayout: Bool = false
    private var hasScheduledHeightPass: Bool = false
    private var hasPendingDeferredHeightRefresh: Bool = false
    private var keyboardObservers: [NSObjectProtocol] = []
    private var streamingCancellables: Set<AnyCancellable> = []
    private weak var observedStreamingState: StreamingTurnState?
    private var lastReportedUserScrolling: Bool = false
    private var dragStartOffsetY: CGFloat = 0
    private var pendingPropsUpdate: ChatMessagesTableView?
    private var hasScheduledPropsUpdate: Bool = false
    private var hasScheduledStreamingFollow: Bool = false
    private var autoScrollDisplayLink: CADisplayLink? = nil
    private var lastStreamingBatchLayoutTime: CFTimeInterval = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.showsVerticalScrollIndicator = true
        tableView.delaysContentTouches = false
        tableView.canCancelContentTouches = true
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: 56, right: 0)
        tableView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 4, left: 0, bottom: 16, right: 0)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.sectionHeaderTopPadding = 0
        tableView.keyboardDismissMode = .interactive
        tableView.dataSource = self
        tableView.delegate = self
        tableView.prefetchDataSource = self

        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.userTurn)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.streamingAssistant)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.editingAssistant)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantProcess)
        tableView.register(ChatProseTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantProse)
        tableView.register(ChatBlockquoteTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantBlockquote)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantCode)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantTable)
        tableView.register(ChatDividerTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantDivider)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantActions)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.generatingStatus)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.errorBanner)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.compactionDivider)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.historyLoadMore)

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTableViewTap(_:)))
        tapRecognizer.cancelsTouchesInView = false
        tapRecognizer.delaysTouchesBegan = false
        tapRecognizer.delaysTouchesEnded = false
        tapRecognizer.delegate = self
        tableView.addGestureRecognizer(tapRecognizer)

        let nc = NotificationCenter.default
        let willShowObs = nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isKeyboardVisible = true
            }
        }
        let showObs = nc.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isKeyboardVisible = true
                self?.handleKeyboardDidShow()
            }
        }
        let willHideObs = nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isKeyboardVisible = false
            }
        }
        keyboardObservers = [willShowObs, showObs, willHideObs]
    }

    deinit {
        autoScrollDisplayLink?.invalidate()
        autoScrollDisplayLink = nil
        for obs in keyboardObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func bindStreamingStateIfNeeded(_ streaming: StreamingTurnState) {
        guard observedStreamingState !== streaming else { return }
        observedStreamingState = streaming
        streamingCancellables.removeAll()

        Publishers.Merge(
            streaming.$displayedText.dropFirst().map { _ in () },
            streaming.$displayedReasoning.dropFirst().map { _ in () }
        )
        .sink { [weak self] in
            self?.scheduleStreamingAutoFollowPass()
        }
        .store(in: &streamingCancellables)
    }

    private func updateAutoScrollDisplayLinkState() {
        let shouldRun = isGenerating && autoFollowOutput && !isUserInteracting && didPerformInitialPlacement && tableView.window != nil && !rows.isEmpty
        if shouldRun {
            if autoScrollDisplayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(handleAutoScrollTick))
                link.add(to: .main, forMode: .common)
                autoScrollDisplayLink = link
            }
        } else {
            stopAutoScrollDisplayLink()
        }
    }

    private func stopAutoScrollDisplayLink() {
        autoScrollDisplayLink?.invalidate()
        autoScrollDisplayLink = nil
    }

    @objc private func handleAutoScrollTick() {
        guard isGenerating, autoFollowOutput, !isUserInteracting, tableView.window != nil, !rows.isEmpty else {
            stopAutoScrollDisplayLink()
            return
        }

        let targetY = exactBottomOffset()
        let currentY = tableView.contentOffset.y
        let gap = targetY - currentY
        guard gap > 0.5 else { return }

        if gap > 800 {
            setContentOffsetProgrammatically(targetY - 140)
        } else {
            let step = min(gap, max(2.0, gap * 0.34))
            setContentOffsetProgrammatically(currentY + step)
        }
    }

    private func scheduleStreamingAutoFollowPass() {
        guard isGenerating else { return }
        guard didPerformInitialPlacement, tableView.window != nil else { return }
        if autoFollowOutput && !isUserInteracting {
            updateAutoScrollDisplayLinkState()
        }
        guard !hasScheduledStreamingFollow else { return }
        hasScheduledStreamingFollow = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasScheduledStreamingFollow = false
            guard self.isGenerating else { return }
            self.performStreamingFollowSync()
        }
    }

    private func performStreamingFollowSync() {
        guard didPerformInitialPlacement, tableView.window != nil else { return }
        let expanded = expandStreamingRows(from: baseRows)
        if expanded != rows {
            applyRowDiff(from: rows, to: expanded)
        }
        updateAutoScrollDisplayLinkState()
    }

    private static func mergedContent(turn: MessageDisplayTurn, activeId: String?, liveText: String) -> String {
        let liveTrimmed = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !turn.steps.isEmpty else {
            return liveTrimmed.isEmpty ? turn.content : liveText
        }
        var parts: [String] = []
        var matchedActive = false
        for step in turn.steps {
            if step.id == activeId {
                matchedActive = true
                let chosen = liveTrimmed.isEmpty ? step.content : liveText
                if !chosen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(chosen)
                }
            } else if !step.trimmedContent.isEmpty {
                parts.append(step.content)
            }
        }
        if !matchedActive && !liveTrimmed.isEmpty {
            parts.append(liveText)
        }
        return parts.joined(separator: "\n\n")
    }

    private static func mergedReasoning(turn: MessageDisplayTurn, activeId: String?, liveReasoning: String) -> String {
        let liveTrimmed = liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !turn.steps.isEmpty else {
            return liveTrimmed.isEmpty ? turn.reasoningContent : liveTrimmed
        }
        var parts: [String] = []
        var matchedActive = false
        for step in turn.steps {
            if step.id == activeId {
                matchedActive = true
                let chosen = liveTrimmed.isEmpty ? step.trimmedReasoning : liveTrimmed
                if !chosen.isEmpty {
                    parts.append(chosen)
                }
            } else if !step.trimmedReasoning.isEmpty {
                parts.append(step.trimmedReasoning)
            }
        }
        if !matchedActive && !liveTrimmed.isEmpty {
            parts.append(liveTrimmed)
        }
        return parts.joined(separator: "\n\n")
    }

    private static func liveSteps(
        turn: MessageDisplayTurn,
        activeId: String?,
        liveReasoning: String,
        liveReasoningDuration: TimeInterval?
    ) -> [AssistantTurnStep] {
        let liveTrimmed = liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        if turn.steps.isEmpty {
            if liveTrimmed.isEmpty && turn.toolCalls.isEmpty {
                return []
            }
            return [
                AssistantTurnStep(
                    id: activeId ?? turn.id,
                    content: "",
                    reasoningContent: liveReasoning,
                    reasoningDurationSeconds: liveReasoningDuration,
                    toolCalls: turn.toolCalls
                )
            ]
        }
        var matchedActive = false
        var result = turn.steps.map { step -> AssistantTurnStep in
            if step.id == activeId {
                matchedActive = true
                var updated = step
                if !liveTrimmed.isEmpty {
                    updated.reasoningContent = liveReasoning
                }
                if let dur = liveReasoningDuration {
                    updated.reasoningDurationSeconds = dur
                }
                return updated
            }
            return step
        }
        if !matchedActive && !liveTrimmed.isEmpty {
            result.append(
                AssistantTurnStep(
                    id: activeId ?? "live_\(turn.steps.count)",
                    content: "",
                    reasoningContent: liveReasoning,
                    reasoningDurationSeconds: liveReasoningDuration,
                    toolCalls: []
                )
            )
        }
        return result
    }

    private func expandStreamingRows(from sourceRows: [ChatListRowItem]) -> [ChatListRowItem] {
        guard isGenerating, let streaming = streamingState else {
            return sourceRows
        }
        guard sourceRows.contains(where: {
            if case .streamingProcess = $0 { return true }
            return false
        }) else {
            return sourceRows
        }

        var result: [ChatListRowItem] = []
        result.reserveCapacity(sourceRows.count + 8)

        for item in sourceRows {
            guard case .streamingProcess(let turn, let statusText, let thinkingStartTime, _, _, _, _, _) = item else {
                result.append(item)
                continue
            }

            let activeId = streaming.activeMessageId
            let currentText = Self.mergedContent(turn: turn, activeId: activeId, liveText: streaming.displayedText)
            let currentReasoning = Self.mergedReasoning(turn: turn, activeId: activeId, liveReasoning: streaming.displayedReasoning)
            let currentSteps = Self.liveSteps(
                turn: turn,
                activeId: activeId,
                liveReasoning: streaming.displayedReasoning,
                liveReasoningDuration: streaming.currentStepReasoningDuration
            )
            let trimmedText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedReasoning = currentReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasBodyText = !trimmedText.isEmpty
            let isCurrentlyStreamingReasoning = streaming.isStreamingReasoning || (trimmedText.isEmpty && !trimmedReasoning.isEmpty)

            var updatedTurn = turn
            updatedTurn.steps = currentSteps

            result.append(
                .streamingProcess(
                    turn: updatedTurn,
                    statusText: statusText,
                    thinkingStartTime: thinkingStartTime,
                    hasBodyText: hasBodyText,
                    liveReasoning: currentReasoning,
                    isStreamingReasoning: isCurrentlyStreamingReasoning,
                    liveReasoningStartTime: isCurrentlyStreamingReasoning ? streaming.activeReasoningStartTime : nil,
                    liveReasoningDuration: streaming.currentStepReasoningDuration
                )
            )

            if hasBodyText {
                let segments = MarkdownRenderCache.shared.streamingSegments(for: currentText, theme: theme, conversationId: conversationId)
                for (segIdx, seg) in segments.enumerated() {
                    let isLastSeg = (segIdx == segments.count - 1)
                    let topInset: CGFloat = (segIdx == 0) ? 2 : 4
                    let bottomInset: CGFloat = isLastSeg ? 6 : 4
                    let segRowId = "sseg_\(turn.id)_\(seg.kindTag)_\(seg.id)"

                    switch seg {
                    case .prose(_, let text):
                        result.append(
                            .assistantProse(
                                id: segRowId,
                                turnId: turn.id,
                                text: text,
                                topInset: topInset,
                                bottomInset: bottomInset,
                                isStreamingTrailing: isLastSeg
                            )
                        )
                    case .blockquote(_, let text):
                        result.append(
                            .assistantBlockquote(
                                id: segRowId,
                                turnId: turn.id,
                                text: text,
                                topInset: topInset,
                                bottomInset: bottomInset,
                                isStreamingTrailing: isLastSeg
                            )
                        )
                    case .codeBlock(_, let language, let code):
                        result.append(
                            .assistantCode(
                                id: segRowId,
                                turnId: turn.id,
                                language: language,
                                code: code,
                                topInset: topInset,
                                bottomInset: bottomInset,
                                isStreaming: isLastSeg
                            )
                        )
                    case .table(_, let headers, let alignments, let rows):
                        result.append(
                            .assistantTable(
                                id: segRowId,
                                turnId: turn.id,
                                headers: headers,
                                alignments: alignments,
                                rows: rows,
                                topInset: topInset,
                                bottomInset: bottomInset
                            )
                        )
                    case .divider:
                        result.append(
                            .assistantDivider(
                                id: segRowId,
                                turnId: turn.id,
                                topInset: topInset,
                                bottomInset: bottomInset
                            )
                        )
                    }
                }
            }
        }
        return result
    }

    private func prewarmMarkdownRows(_ indices: [Int]) {
        let currentTheme = theme
        var tablePayloads: [(headers: [String], rows: [[String]])] = []
        for idx in indices where idx >= 0 && idx < rows.count {
            let item = rows[idx]
            if case .assistantTable(let id, _, let headers, _, let tableRows, _, _) = item,
               prewarmedRowIds.insert(id).inserted {
                tablePayloads.append((headers, tableRows))
            }
        }
        guard !tablePayloads.isEmpty else { return }
        let convId = conversationId
        Self.markdownPrewarmQueue.async {
            for payload in tablePayloads {
                for h in payload.headers where MarkdownParser.mayNeedRichInlineParsing(h, conversationId: convId) {
                    _ = MarkdownRenderCache.shared.nsCellText(h, isHeader: true, alignment: .leading, theme: currentTheme, conversationId: convId)
                }
                for row in payload.rows {
                    for cell in row where MarkdownParser.mayNeedRichInlineParsing(cell, conversationId: convId) {
                        _ = MarkdownRenderCache.shared.nsCellText(cell, isHeader: false, alignment: .leading, theme: currentTheme, conversationId: convId)
                    }
                }
            }
        }
    }

    private func foldState(for turnId: String) -> TurnFoldState {
        foldStatesByConversation[conversationId]?[turnId] ?? TurnFoldState()
    }

    private func stateKey(for item: ChatListRowItem) -> String {
        switch item {
        case .userTurn(_, let isEditing, _):
            return isEditing ? "1" : "0"
        case .streamingProcess(let turn, let statusText, _, let hasBodyText, let liveReasoning, let isStreamingReasoning, _, _):
            let durBucket = turn.steps.compactMap(\.reasoningDurationSeconds).map { Int(round($0 * 10)) }.reduce(0, +)
            let nonPlanCount = turn.toolCalls.filter { !TaskPlanTools.isTaskPlanTool($0.name) }.count
            return "\(foldState(for: turn.id).cacheFingerprint)|\(hasBodyText ? 1 : 0)|\(isStreamingReasoning ? 1 : 0)|\(liveReasoning.utf8.count)|\(nonPlanCount)|\(durBucket)|\(statusText)"
        case .editingAssistantTurn:
            return "edit"
        case .assistantProcess(let turnId, _, _, _, let hasBodyText, _, let totalDurationSeconds):
            let dur = totalDurationSeconds.map { Int(round($0 * 10)) } ?? -1
            return "\(foldState(for: turnId).cacheFingerprint)|\(hasBodyText ? 1 : 0)|\(dur)"
        case .assistantProse(_, _, let text, let topInset, let bottomInset, _):
            return "\(text.key)|\(Int(topInset))|\(Int(bottomInset))"
        case .assistantBlockquote(_, _, let text, let topInset, let bottomInset, _):
            return "\(text.key)|\(Int(topInset))|\(Int(bottomInset))"
        case .assistantCode(let id, _, _, let code, let topInset, let bottomInset, let isStreaming):
            return "\(id)|\(code.utf8.count)|\(Int(topInset))|\(Int(bottomInset))|\(isStreaming ? 1 : 0)"
        case .assistantTable(let id, _, _, _, let rows, let topInset, let bottomInset):
            return "\(id)|\(rows.count)|\(Int(topInset))|\(Int(bottomInset))"
        case .assistantDivider(let id, _, let topInset, let bottomInset):
            return "\(id)|\(Int(topInset))|\(Int(bottomInset))"
        case .assistantActions(let turn, _):
            return MessageBubbleView.editableRawText(for: turn).isEmpty ? "0" : "1"
        case .generatingStatus, .errorBanner:
            return "0"
        case .compactionDivider(let checkpoint, let isExpanded):
            return "\(checkpoint.id)|\(checkpoint.summaryContent.utf8.count)|\(isExpanded ? 1 : 0)"
        case .historyLoadMore(let remainingCount, let isLoading):
            return "\(remainingCount)|\(isLoading ? 1 : 0)"
        }
    }

    private func verticalInsets(for item: ChatListRowItem) -> (top: CGFloat, bottom: CGFloat) {
        switch item {
        case .assistantProcess, .streamingProcess:
            return (4, 2)
        case .assistantProse(_, _, _, let top, let bottom, _),
             .assistantBlockquote(_, _, _, let top, let bottom, _),
             .assistantCode(_, _, _, _, let top, let bottom, _),
             .assistantTable(_, _, _, _, _, let top, let bottom),
             .assistantDivider(_, _, let top, let bottom):
            return (top, bottom)
        case .assistantActions:
            return (2, 6)
        case .userTurn, .editingAssistantTurn, .generatingStatus, .errorBanner, .compactionDivider, .historyLoadMore:
            return (6, 6)
        }
    }

    private func mutateFoldState(for turnId: String, mutate: (inout TurnFoldState) -> Void) {
        var convMap = foldStatesByConversation[conversationId] ?? [:]
        var current = convMap[turnId] ?? TurnFoldState()
        mutate(&current)
        convMap[turnId] = current
        foldStatesByConversation[conversationId] = convMap
    }

    private func performFoldUpdate(forTurnId turnId: String, mutate: (inout TurnFoldState) -> Void) {
        mutateFoldState(for: turnId, mutate: mutate)

        guard let rowIndex = rows.firstIndex(where: { row in
            switch row {
            case .assistantProcess(let tid, _, _, _, _, _, _): return tid == turnId
            case .streamingProcess(let turn, _, _, _, _, _, _, _): return turn.id == turnId
            default: return false
            }
        }) else { return }

        let indexPath = IndexPath(row: rowIndex, section: 0)
        let item = rows[rowIndex]

        guard didPerformInitialPlacement, tableView.window != nil else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            let oldRowRect = tableView.rectForRow(at: indexPath)
            let oldScreenTop = oldRowRect.minY - tableView.contentOffset.y

            isApplyingBatchLayout = true
            defer { isApplyingBatchLayout = false }

            if let cell = tableView.cellForRow(at: indexPath) as? ChatHostingTableViewCell {
                configureHostingCell(cell, with: item)
                cell.forceSyncLayout(availableWidth: rowAvailableWidth)
                let measured = cell.measuredCellHeight(availableWidth: rowAvailableWidth)
                if !cell.isActiveGeneratingRow {
                    ChatRowHeightCache.shared.store(
                        measured,
                        conversationId: conversationId,
                        rowId: item.id,
                        width: rowAvailableWidth,
                        stateKey: stateKey(for: item)
                    )
                }
            }

            tableView.beginUpdates()
            tableView.endUpdates()
            tableView.layoutIfNeeded()

            let newRowRect = tableView.rectForRow(at: indexPath)
            let targetY = newRowRect.minY - oldScreenTop
            let minOffset = -tableView.adjustedContentInset.top
            let maxOffset = exactBottomOffset()
            setContentOffsetProgrammatically(max(minOffset, min(maxOffset, targetY)))
        }
        CATransaction.commit()
    }

    private func handleKeyboardDidShow() {
        if let editingId = editingTurnId,
           let rowIdx = rows.firstIndex(where: { $0.turnId == editingId }) {
            let ip = IndexPath(row: rowIdx, section: 0)
            tableView.scrollToRow(at: ip, at: .middle, animated: true)
        } else if autoFollowOutput && !isUserInteracting {
            scrollToBottomImmediate()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = tableView.bounds.size
        guard size.width > 40 && size.height > 40 else { return }

        let widthChanged = abs(size.width - lastKnownBoundsSize.width) > 0.5
        let heightChanged = abs(size.height - lastKnownBoundsSize.height) > 0.5
        lastKnownBoundsSize = size

        if !didPerformInitialPlacement {
            didPerformInitialPlacement = true
            performInitialPlacement()
            return
        }

        if widthChanged {
            UIView.performWithoutAnimation {
                isApplyingBatchLayout = true
                defer { isApplyingBatchLayout = false }
                for cell in tableView.visibleCells {
                    if let ip = tableView.indexPath(for: cell), ip.row < rows.count {
                        configureAnyCell(cell, with: rows[ip.row])
                    }
                }
                tableView.beginUpdates()
                tableView.endUpdates()
                if autoFollowOutput && !isUserInteracting {
                    scrollToBottomImmediate()
                }
            }
        } else if heightChanged && autoFollowOutput && !isUserInteracting && !isAnimatingToBottom && editingTurnId == nil {
            UIView.performWithoutAnimation {
                scrollToBottomImmediate()
            }
        }
    }

    func enqueuePropsUpdate(_ props: ChatMessagesTableView) {
        pendingPropsUpdate = props
        guard !hasScheduledPropsUpdate else { return }
        hasScheduledPropsUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let props = self.pendingPropsUpdate else { return }
            self.pendingPropsUpdate = nil
            self.hasScheduledPropsUpdate = false
            self.applyProps(props, isInitialMount: false)
        }
    }

    func applyProps(_ props: ChatMessagesTableView, isInitialMount: Bool) {
        let conversationSwitched = (!isInitialMount && self.conversationId != props.conversationId)
        let previousRows = self.rows
        let triggerChanged = (!isInitialMount && props.scrollToBottomTrigger != self.lastScrollToBottomTrigger)

        self.conversationId = props.conversationId
        self.theme = props.theme
        self.isGenerating = props.isGenerating
        if isInitialMount || conversationSwitched {
            self.initialAutoFollowRequested = props.autoFollowOutput
            self.autoFollowOutput = props.autoFollowOutput
        } else if triggerChanged {
            self.autoFollowOutput = props.autoFollowOutput
        }
        self.editingTurnId = props.editingTurnId
        self.isKeyboardActive = props.isKeyboardActive
        self.lastScrollToBottomTrigger = props.scrollToBottomTrigger
        self.streamingState = props.streamingState
        bindStreamingStateIfNeeded(props.streamingState)
        updateAutoScrollDisplayLinkState()

        self.onAutoFollowChanged = props.onAutoFollowChanged
        self.onUserScrollingChanged = props.onUserScrollingChanged
        self.onEditBegin = props.onEditBegin
        self.onEditEnd = props.onEditEnd
        self.onEditSave = props.onEditSave
        self.onEditAndResend = props.onEditAndResend
        self.onRetryTurn = props.onRetryTurn
        self.onForkTurn = props.onForkTurn
        self.onDeleteTurn = props.onDeleteTurn
        self.onRetryLastFromError = props.onRetryLastFromError
        self.onPreviewAttachment = props.onPreviewAttachment
        self.onOpenWorkspaceFile = props.onOpenWorkspaceFile
        self.onToggleCompactionExpanded = props.onToggleCompactionExpanded
        self.onDismissKeyboard = props.onDismissKeyboard
        self.onInitialPlacementReady = props.onInitialPlacementReady
        let previousHasMore = self.hasMoreHistory
        self.hasMoreHistory = props.hasMoreHistory
        self.onLoadMoreHistory = props.onLoadMoreHistory

        tableView.keyboardDismissMode = (props.editingTurnId == nil) ? .interactive : .none

        if isInitialMount {
            self.baseRows = props.rows
            self.rows = expandStreamingRows(from: props.rows)
            return
        }

        if conversationSwitched {
            self.prewarmedRowIds.removeAll(keepingCapacity: true)
            self.isRequestingMoreHistory = false
            self.baseRows = props.rows
            self.rows = expandStreamingRows(from: props.rows)
            didPerformInitialPlacement = false
            hasNotifiedInitialPlacement = false
            if tableView.bounds.width > 40 && tableView.bounds.height > 40 {
                didPerformInitialPlacement = true
                performInitialPlacement()
            } else {
                tableView.reloadData()
            }
            return
        }

        self.baseRows = props.rows
        let nextRows = expandStreamingRows(from: props.rows)
        if nextRows.count != previousRows.count || previousHasMore != props.hasMoreHistory {
            self.isRequestingMoreHistory = false
        }
        applyRowDiff(from: previousRows, to: nextRows)

        if triggerChanged {
            scrollToBottomRequestedByUser()
        }
    }

    private func applyRowDiff(from oldRows: [ChatListRowItem], to newRows: [ChatListRowItem]) {
        guard oldRows != newRows else { return }
        self.rows = newRows

        guard didPerformInitialPlacement, tableView.window != nil else {
            tableView.reloadData()
            return
        }

        let oldIds = oldRows.map(\.id)
        let newIds = newRows.map(\.id)

        if oldIds == newIds {
            var needsHeightBatch = false
            UIView.performWithoutAnimation {
                isApplyingBatchLayout = true
                for i in newRows.indices where oldRows[i] != newRows[i] {
                    let ip = IndexPath(row: i, section: 0)
                    if let cell = tableView.cellForRow(at: ip) {
                        configureAnyCell(cell, with: newRows[i])
                        if let hostingCell = cell as? ChatHostingTableViewCell {
                            let newH = hostingCell.measuredCellHeight(availableWidth: rowAvailableWidth)
                            if abs(hostingCell.bounds.height - newH) > 1.0 {
                                hostingCell.forceSyncLayout(availableWidth: rowAvailableWidth)
                                needsHeightBatch = true
                            }
                        } else if abs(cell.bounds.height - exactCellHeight(for: newRows[i])) > 0.5 {
                            needsHeightBatch = true
                        }
                    } else if abs(exactCellHeight(for: oldRows[i]) - exactCellHeight(for: newRows[i])) > 0.5 {
                        needsHeightBatch = true
                    }
                }
                isApplyingBatchLayout = false
            }
            if needsHeightBatch {
                performSeamlessCellHeightBatchUpdate(forceRevealLastRow: false)
            }
            return
        }

        if newIds.count > oldIds.count && Array(newIds.prefix(oldIds.count)) == oldIds {
            let insertedPaths = (oldIds.count..<newIds.count).map { IndexPath(row: $0, section: 0) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                isApplyingBatchLayout = true
                defer { isApplyingBatchLayout = false }
                tableView.beginUpdates()
                for i in 0..<oldIds.count where oldRows[i] != newRows[i] {
                    let ip = IndexPath(row: i, section: 0)
                    if let cell = tableView.cellForRow(at: ip) {
                        configureAnyCell(cell, with: newRows[i])
                        if let hostingCell = cell as? ChatHostingTableViewCell {
                            hostingCell.forceSyncLayout(availableWidth: rowAvailableWidth)
                        }
                    }
                }
                tableView.insertRows(at: insertedPaths, with: .none)
                tableView.endUpdates()
                tableView.layoutIfNeeded()
                if !isGenerating && autoFollowOutput && !isUserInteracting {
                    scrollToBottomImmediate()
                }
            }
            CATransaction.commit()
            updateAutoScrollDisplayLinkState()
            return
        }

        let anchorIP = firstVisibleAnchorIndexPath()
        let anchorItemId = anchorIP.flatMap { $0.row < oldRows.count ? oldRows[$0.row].id : nil }
        let anchorTurnId = anchorIP.flatMap { $0.row < oldRows.count ? oldRows[$0.row].turnId : nil }
        let anchorOldScreenTop = anchorIP.map { tableView.rectForRow(at: $0).minY - tableView.contentOffset.y }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            isApplyingBatchLayout = true
            defer { isApplyingBatchLayout = false }
            tableView.reloadData()
            tableView.layoutIfNeeded()

            if autoFollowOutput && !isUserInteracting && !newRows.isEmpty {
                scrollToBottomImmediate()
            } else if let oldScreenTop = anchorOldScreenTop,
                      let targetRow = (anchorItemId.flatMap { id in newRows.firstIndex(where: { $0.id == id }) }
                                       ?? anchorTurnId.flatMap { tid in newRows.firstIndex(where: { $0.turnId == tid }) }) {
                let targetIp = IndexPath(row: targetRow, section: 0)
                if tableView.indexPathsForVisibleRows?.contains(targetIp) != true {
                    isProgrammaticOffsetChange = true
                    tableView.scrollToRow(at: targetIp, at: .top, animated: false)
                    tableView.layoutIfNeeded()
                    isProgrammaticOffsetChange = false
                }
                let newMinY = tableView.rectForRow(at: targetIp).minY
                let targetY = newMinY - oldScreenTop
                let minOffset = -tableView.adjustedContentInset.top
                let maxOffset = exactBottomOffset()
                setContentOffsetProgrammatically(max(minOffset, min(maxOffset, targetY)))
            } else {
                clampOffsetIfNeeded()
            }
        }
        CATransaction.commit()
    }

    private func notifyInitialPlacementReady() {
        guard !hasNotifiedInitialPlacement else { return }
        hasNotifiedInitialPlacement = true
        let callback = onInitialPlacementReady
        DispatchQueue.main.async {
            callback?()
        }
    }

    private func performInitialPlacement() {
        guard !rows.isEmpty else {
            tableView.reloadData()
            notifyInitialPlacementReady()
            return
        }

        let latestUserRow = rows.lastIndex(where: { item in
            if case .userTurn = item {
                return true
            }
            return false
        })

        let shouldPlaceAtBottom = (initialAutoFollowRequested && isGenerating) || (latestUserRow == nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            isApplyingBatchLayout = true
            defer { isApplyingBatchLayout = false }
            tableView.reloadData()

            if shouldPlaceAtBottom {
                let lastIp = IndexPath(row: rows.count - 1, section: 0)
                tableView.scrollToRow(at: lastIp, at: .bottom, animated: false)
                tableView.layoutIfNeeded()
                tableView.scrollToRow(at: lastIp, at: .bottom, animated: false)
                tableView.layoutIfNeeded()
                scrollToBottomImmediate()
            } else if let targetRow = latestUserRow {
                let targetIp = IndexPath(row: targetRow, section: 0)
                tableView.scrollToRow(at: targetIp, at: .top, animated: false)
                tableView.layoutIfNeeded()
                tableView.scrollToRow(at: targetIp, at: .top, animated: false)
                tableView.layoutIfNeeded()
                let rowMinY = tableView.rectForRow(at: targetIp).minY
                let minOffset = -tableView.adjustedContentInset.top
                let maxOffset = exactBottomOffset()
                let desiredY = max(minOffset, min(maxOffset, rowMinY - tableView.adjustedContentInset.top - 4))
                setContentOffsetProgrammatically(desiredY)
            }
        }
        CATransaction.commit()

        let atBottom = (exactBottomOffset() - tableView.contentOffset.y) <= 24
        let nextAutoFollow = shouldPlaceAtBottom ? true : atBottom
        if autoFollowOutput != nextAutoFollow {
            autoFollowOutput = nextAutoFollow
        }
        onAutoFollowChanged?(nextAutoFollow)
        updateAutoScrollDisplayLinkState()

        if let targetRow = latestUserRow, !shouldPlaceAtBottom {
            let startIdx = max(0, targetRow - 12)
            let endIdx = min(rows.count, targetRow + 20)
            prewarmMarkdownRows(Array(startIdx..<endIdx))
        } else {
            let startIdx = max(0, rows.count - 24)
            prewarmMarkdownRows(Array(startIdx..<rows.count).reversed())
        }
        notifyInitialPlacementReady()
    }

    private var tableBoundsWidth: CGFloat {
        tableView.bounds.width > 40 ? tableView.bounds.width : UIScreen.main.bounds.width
    }

    private var rowAvailableWidth: CGFloat {
        max(260, tableBoundsWidth - 20)
    }

    private var proseTextWidth: CGFloat {
        max(40, tableBoundsWidth - 23)
    }

    private var blockquoteTextWidth: CGFloat {
        max(40, tableBoundsWidth - 45)
    }

    private var isUserInteracting: Bool {
        tableView.isTracking || tableView.isDragging || tableView.isDecelerating
    }

    private func exactBottomOffset() -> CGFloat {
        let minOffset = -tableView.adjustedContentInset.top
        let maxOffset = tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom
        return max(minOffset, maxOffset)
    }

    private func clampOffsetIfNeeded() {
        let minOffset = -tableView.adjustedContentInset.top
        let maxOffset = exactBottomOffset()
        if tableView.contentOffset.y > maxOffset + 0.5 {
            setContentOffsetProgrammatically(maxOffset)
        } else if tableView.contentOffset.y < minOffset - 0.5 {
            setContentOffsetProgrammatically(minOffset)
        }
    }

    private func setContentOffsetProgrammatically(_ targetY: CGFloat) {
        guard abs(tableView.contentOffset.y - targetY) > 0.5 else { return }
        isProgrammaticOffsetChange = true
        tableView.contentOffset = CGPoint(x: 0, y: targetY)
        isProgrammaticOffsetChange = false
    }

    private func firstVisibleAnchorIndexPath() -> IndexPath? {
        let visible = (tableView.indexPathsForVisibleRows ?? []).sorted()
        guard !visible.isEmpty else { return nil }
        let topEdge = tableView.contentOffset.y + tableView.adjustedContentInset.top
        let realVisible = visible.filter { ip in
            ip.row < rows.count && rows[ip.row].id != ChatListRowItem.historyLoadMoreId
        }
        let candidates = realVisible.isEmpty ? visible : realVisible
        if let firstIntersecting = candidates.first(where: { tableView.rectForRow(at: $0).maxY > topEdge + 1 }) {
            return firstIntersecting
        }
        return candidates.first
    }

    private func scrollToBottomImmediate() {
        guard !rows.isEmpty, tableView.bounds.height > 20 else { return }
        let lastIp = IndexPath(row: rows.count - 1, section: 0)
        if tableView.indexPathsForVisibleRows?.contains(lastIp) != true {
            isProgrammaticOffsetChange = true
            tableView.scrollToRow(at: lastIp, at: .bottom, animated: false)
            tableView.layoutIfNeeded()
            isProgrammaticOffsetChange = false
        }
        setContentOffsetProgrammatically(exactBottomOffset())
    }

    private func scrollToBottomRequestedByUser() {
        guard !rows.isEmpty, tableView.bounds.height > 20 else { return }
        autoFollowOutput = true
        reportUserScrolling(false)

        let lastIp = IndexPath(row: rows.count - 1, section: 0)
        let currentY = tableView.contentOffset.y
        let estimatedTargetY = exactBottomOffset()

        if abs(estimatedTargetY - currentY) <= 2 && tableView.indexPathsForVisibleRows?.contains(lastIp) == true {
            isAnimatingToBottom = false
            return
        }

        if abs(estimatedTargetY - currentY) <= 120 {
            isAnimatingToBottom = false
            UIView.performWithoutAnimation {
                tableView.layoutIfNeeded()
                scrollToBottomImmediate()
            }
            return
        }

        if estimatedTargetY - currentY > tableView.bounds.height * 2.0 {
            UIView.performWithoutAnimation {
                let jumpRow = max(0, rows.count - 3)
                tableView.scrollToRow(at: IndexPath(row: jumpRow, section: 0), at: .bottom, animated: false)
                tableView.layoutIfNeeded()
            }
        }

        isAnimatingToBottom = true
        tableView.scrollToRow(at: lastIp, at: .bottom, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self else { return }
            self.isAnimatingToBottom = false
            if self.autoFollowOutput && !self.isUserInteracting {
                UIView.performWithoutAnimation {
                    self.tableView.layoutIfNeeded()
                    self.scrollToBottomImmediate()
                }
            }
        }
    }

    private func scheduleCellHeightPass(forceImmediate: Bool = false) {
        guard didPerformInitialPlacement, tableView.window != nil else { return }

        if !forceImmediate && (tableView.isDragging || tableView.isDecelerating) {
            hasPendingDeferredHeightRefresh = true
            return
        }

        guard !hasScheduledHeightPass else { return }
        hasScheduledHeightPass = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasScheduledHeightPass = false
            if !forceImmediate && (self.tableView.isDragging || self.tableView.isDecelerating) {
                self.hasPendingDeferredHeightRefresh = true
                return
            }
            self.hasPendingDeferredHeightRefresh = false
            self.performSeamlessCellHeightBatchUpdate(forceRevealLastRow: false)
        }
    }

    private func performSeamlessCellHeightBatchUpdate(forceRevealLastRow: Bool) {
        guard didPerformInitialPlacement, tableView.window != nil, !rows.isEmpty else { return }

        if isGenerating && autoFollowOutput && !isUserInteracting {
            isAnimatingToBottom = false
        }
        let shouldPinBottom = (isGenerating && autoFollowOutput && !isUserInteracting) || forceRevealLastRow

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            isApplyingBatchLayout = true
            defer { isApplyingBatchLayout = false }

            let anchorIP = shouldPinBottom ? nil : firstVisibleAnchorIndexPath()
            let anchorOldScreenTop = anchorIP.map { tableView.rectForRow(at: $0).minY - tableView.contentOffset.y }

            tableView.beginUpdates()
            tableView.endUpdates()
            tableView.layoutIfNeeded()

            for cell in tableView.visibleCells {
                if let chatCell = cell as? ChatHostingTableViewCell, !chatCell.isActiveGeneratingRow {
                    let h = chatCell.cachedMeasuredHeight ?? chatCell.bounds.height
                    ChatRowHeightCache.shared.store(
                        h,
                        conversationId: conversationId,
                        rowId: chatCell.currentRowId,
                        width: rowAvailableWidth,
                        stateKey: chatCell.currentStateKey
                    )
                }
            }

            if shouldPinBottom {
                if forceRevealLastRow || !isGenerating {
                    scrollToBottomImmediate()
                }
            } else if let anchorIP, let oldScreenTop = anchorOldScreenTop, anchorIP.row < rows.count {
                let newMinY = tableView.rectForRow(at: anchorIP).minY
                let targetY = newMinY - oldScreenTop
                let minOffset = -tableView.adjustedContentInset.top
                let maxOffset = exactBottomOffset()
                setContentOffsetProgrammatically(max(minOffset, min(maxOffset, targetY)))
            }
        }
        CATransaction.commit()
    }

    private func exactCellHeight(for item: ChatListRowItem) -> CGFloat {
        switch item {
        case .assistantProse(_, _, let text, let topInset, let bottomInset, _):
            return MarkdownTextMeasurer.shared.height(for: text.attr, renderKey: text.key, width: proseTextWidth) + topInset + bottomInset
        case .assistantBlockquote(_, _, let text, let topInset, let bottomInset, _):
            return MarkdownTextMeasurer.shared.height(for: text.attr, renderKey: text.key, width: blockquoteTextWidth) + 14 + topInset + bottomInset
        case .assistantDivider(_, _, let topInset, let bottomInset):
            return 1 + topInset + bottomInset + 4
        case .assistantActions:
            return 34
        case .assistantProcess(let turnId, let toolCalls, let reasoningContent, _, _, _, _):
            let hasReasoning = !reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasNonPlanTools = toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
            if !hasNonPlanTools && !hasReasoning {
                return 24
            }
            if !foldState(for: turnId).isProcessExpanded {
                return 30
            }
            let width = rowAvailableWidth
            let key = stateKey(for: item)
            if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
                return cached
            }
            return UITableView.automaticDimension
        case .streamingProcess(let turn, _, _, let hasBodyText, let liveReasoning, _, _, _):
            let hasNonPlanTools = turn.toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
            let hasProcess = hasNonPlanTools || !liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !hasProcess {
                return 30
            }
            if hasBodyText && !foldState(for: turn.id).isProcessExpanded {
                return 30
            }
            return UITableView.automaticDimension
        case .userTurn(_, let isEditing, _):
            if isEditing {
                return UITableView.automaticDimension
            }
            let width = rowAvailableWidth
            let key = stateKey(for: item)
            if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
                return cached
            }
            return UITableView.automaticDimension
        case .compactionDivider:
            let width = rowAvailableWidth
            let key = stateKey(for: item)
            if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
                return cached
            }
            return UITableView.automaticDimension
        case .editingAssistantTurn:
            return UITableView.automaticDimension
        case .historyLoadMore:
            return 44
        case .assistantCode, .assistantTable, .generatingStatus, .errorBanner:
            let width = rowAvailableWidth
            let key = stateKey(for: item)
            if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
                return cached
            }
            return UITableView.automaticDimension
        }
    }

    private func configureAnyCell(_ cell: UITableViewCell, with item: ChatListRowItem) {
        switch item {
        case .assistantProse(_, _, let text, let topInset, let bottomInset, let isStreamingTrailing):
            if let proseCell = cell as? ChatProseTableViewCell {
                proseCell.configure(
                    text: text,
                    theme: theme,
                    topInset: topInset,
                    bottomInset: bottomInset,
                    isStreamingTrailing: isStreamingTrailing,
                    onOpenWorkspaceFile: { [weak self] path in self?.onOpenWorkspaceFile?(path) }
                )
            }
        case .assistantBlockquote(_, _, let text, let topInset, let bottomInset, let isStreamingTrailing):
            if let bqCell = cell as? ChatBlockquoteTableViewCell {
                bqCell.configure(
                    text: text,
                    theme: theme,
                    topInset: topInset,
                    bottomInset: bottomInset,
                    isStreamingTrailing: isStreamingTrailing,
                    onOpenWorkspaceFile: { [weak self] path in self?.onOpenWorkspaceFile?(path) }
                )
            }
        case .assistantDivider(_, _, let topInset, let bottomInset):
            if let divCell = cell as? ChatDividerTableViewCell {
                divCell.configure(theme: theme, topInset: topInset, bottomInset: bottomInset)
            }
        default:
            if let hostingCell = cell as? ChatHostingTableViewCell {
                configureHostingCell(hostingCell, with: item)
            }
        }
    }

    private func makeHostedView(
        for item: ChatListRowItem,
        width: CGFloat,
        streaming: StreamingTurnState,
        onIntrinsicInvalidated: @escaping () -> Void
    ) -> ChatRowHostedView {
        let itemFoldState: TurnFoldState = item.turnId.map { foldState(for: $0) } ?? TurnFoldState()
        return ChatRowHostedView(
            conversationId: conversationId,
            item: item,
            theme: theme,
            rowAvailableWidth: width,
            streamingState: streaming,
            foldState: itemFoldState,
            onEditBegin: { [weak self] turn in self?.onEditBegin?(turn) },
            onEditEnd: { [weak self] turn in self?.onEditEnd?(turn) },
            onEditSave: { [weak self] turn, text in self?.onEditSave?(turn, text) },
            onEditAndResend: { [weak self] turn, text in self?.onEditAndResend?(turn, text) },
            onRetryTurn: { [weak self] turn in self?.onRetryTurn?(turn) },
            onForkTurn: { [weak self] turn in self?.onForkTurn?(turn) },
            onDeleteTurn: { [weak self] turn in self?.onDeleteTurn?(turn) },
            onRetryLastFromError: { [weak self] in self?.onRetryLastFromError?() },
            onToggleProcess: { [weak self] turnId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    if state.isProcessExpanded {
                        state.isProcessExpanded = false
                        state.isShowingAllToolCalls = false
                        state.isLivePreviewDismissed = true
                    } else {
                        state.isProcessExpanded = true
                    }
                }
            },
            onDismissLivePreview: { [weak self] turnId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    state.isLivePreviewDismissed = true
                }
            },
            onToggleShowAllTools: { [weak self] turnId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    state.isShowingAllToolCalls.toggle()
                }
            },
            onToggleToolCall: { [weak self] turnId, callIndex in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    if state.expandedToolCallIndices.contains(callIndex) {
                        state.expandedToolCallIndices.remove(callIndex)
                    } else {
                        state.expandedToolCallIndices.insert(callIndex)
                    }
                }
            },
            onToggleReasoning: { [weak self] turnId, reasoningId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    if state.expandedReasoningIds.contains(reasoningId) {
                        state.expandedReasoningIds.remove(reasoningId)
                    } else {
                        state.expandedReasoningIds.insert(reasoningId)
                    }
                }
            },
            onInspectLiveToolCall: { [weak self] turnId, callIndex in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    state.isProcessExpanded = true
                    state.expandedToolCallIndices.insert(callIndex)
                }
            },
            onInspectLiveReasoning: { [weak self] turnId, reasoningId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    state.isProcessExpanded = true
                    state.expandedReasoningIds.insert(reasoningId)
                }
            },
            onPreviewAttachment: { [weak self] att in self?.onPreviewAttachment?(att) },
            onOpenWorkspaceFile: { [weak self] path in self?.onOpenWorkspaceFile?(path) },
            onToggleCompactionExpanded: { [weak self] in self?.onToggleCompactionExpanded?() },
            onLoadMoreHistory: { [weak self] in self?.triggerLoadMoreHistory() },
            onIntrinsicLayoutInvalidated: onIntrinsicInvalidated
        )
    }

    private func configureHostingCell(_ cell: ChatHostingTableViewCell, with item: ChatListRowItem) {
        guard let streaming = streamingState else { return }
        let width = rowAvailableWidth
        let itemStateKey = stateKey(for: item)
        let insets = verticalInsets(for: item)

        let rootView = makeHostedView(
            for: item,
            width: width,
            streaming: streaming,
            onIntrinsicInvalidated: { [weak self, weak cell] in
                cell?.markNeedsRemeasure()
                self?.scheduleCellHeightPass(forceImmediate: false)
            }
        )

        cell.onMeasuredHeight = { [weak self] rowId, stateKey, measuredHeight in
            guard let self else { return }
            ChatRowHeightCache.shared.store(
                measuredHeight,
                conversationId: self.conversationId,
                rowId: rowId,
                width: self.rowAvailableWidth,
                stateKey: stateKey
            )
        }

        cell.onCellIdealHeightChanged = { [weak self] targetCell, idealCellHeight in
            guard let self else { return }
            targetCell.updateCachedIdealHeight(idealCellHeight, availableWidth: self.rowAvailableWidth)
            ChatRowHeightCache.shared.store(
                idealCellHeight,
                conversationId: self.conversationId,
                rowId: targetCell.currentRowId,
                width: self.rowAvailableWidth,
                stateKey: targetCell.currentStateKey
            )
            let diff = abs(targetCell.bounds.height - idealCellHeight)
            if self.isApplyingBatchLayout && diff <= 1.5 {
                return
            }
            if diff > 1.0 {
                self.scheduleCellHeightPass(forceImmediate: false)
            }
        }

        let isActiveRow: Bool = {
            switch item {
            case .streamingProcess: return true
            case .assistantCode(_, _, _, _, _, _, let isStreaming): return isStreaming
            case .userTurn(_, let isEditing, _): return isEditing
            case .editingAssistantTurn: return true
            default: return false
            }
        }()

        let premeasured: CGFloat? = {
            if isActiveRow { return nil }
            if case .assistantActions = item { return 34 }
            if case .historyLoadMore = item { return 44 }
            if case .assistantProcess(let turnId, let toolCalls, let reasoningContent, _, _, _, _) = item {
                let hasReasoning = !reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasNonPlanTools = toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
                if !hasNonPlanTools && !hasReasoning {
                    return 24
                }
                if !foldState(for: turnId).isProcessExpanded {
                    return 30
                }
            }
            return ChatRowHeightCache.shared.height(
                conversationId: conversationId,
                rowId: item.id,
                width: width,
                stateKey: itemStateKey
            )
        }()

        cell.configure(
            rootView: rootView,
            rowId: item.id,
            stateKey: itemStateKey,
            isActiveGeneratingRow: isActiveRow,
            premeasuredHeight: premeasured,
            rowAvailableWidth: width,
            topInset: insets.top,
            bottomInset: insets.bottom,
            parentController: self
        )
    }

    // MARK: - UITableViewDataSource, UITableViewDelegate & Prefetching

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row < rows.count else { return UITableView.automaticDimension }
        return exactCellHeight(for: rows[indexPath.row])
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row < rows.count else { return 54 }
        let item = rows[indexPath.row]
        switch item {
        case .assistantProse(_, _, let text, let topInset, let bottomInset, _):
            let w = proseTextWidth
            let h = MarkdownTextMeasurer.shared.cachedHeight(renderKey: text.key, width: w)
                ?? MarkdownTextMeasurer.estimatedHeight(for: text.sourceText, width: w, fontSize: 15, lineSpacing: 3.5, isBlockquote: false)
            return h + topInset + bottomInset
        case .assistantBlockquote(_, _, let text, let topInset, let bottomInset, _):
            let w = blockquoteTextWidth
            let h = MarkdownTextMeasurer.shared.cachedHeight(renderKey: text.key, width: w)
                ?? MarkdownTextMeasurer.estimatedHeight(for: text.sourceText, width: w, fontSize: 14, lineSpacing: 3.5, isBlockquote: true)
            return h + 14 + topInset + bottomInset
        case .assistantDivider, .assistantActions:
            return exactCellHeight(for: item)
        default:
            let width = rowAvailableWidth
            let key = stateKey(for: item)
            if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
                return cached
            }
            let fs = item.turnId.map { foldState(for: $0) } ?? TurnFoldState()
            return ChatRowHeightCache.estimate(for: item, rowWidth: width, foldState: fs)
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.row < rows.count else {
            return UITableViewCell()
        }
        let item = rows[indexPath.row]
        let reuseId = ChatCellReuseKind.identifier(for: item)
        let cell = tableView.dequeueReusableCell(withIdentifier: reuseId, for: indexPath)
        configureAnyCell(cell, with: item)
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard let chatCell = cell as? ChatHostingTableViewCell, indexPath.row < rows.count else { return }
        if chatCell.isActiveGeneratingRow {
            return
        }
        let heightToStore = chatCell.cachedMeasuredHeight ?? chatCell.bounds.height
        if heightToStore > 4 {
            ChatRowHeightCache.shared.store(
                heightToStore,
                conversationId: conversationId,
                rowId: chatCell.currentRowId,
                width: rowAvailableWidth,
                stateKey: chatCell.currentStateKey
            )
        }
    }

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        prewarmMarkdownRows(indexPaths.map(\.row))
    }

    // MARK: - UIScrollViewDelegate

    private func reportUserScrolling(_ scrolling: Bool) {
        guard lastReportedUserScrolling != scrolling else { return }
        lastReportedUserScrolling = scrolling
        onUserScrollingChanged?(scrolling)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isAnimatingToBottom = false
        stopAutoScrollDisplayLink()
        dragStartOffsetY = scrollView.contentOffset.y
        reportUserScrolling(true)
    }

    private func triggerLoadMoreHistory() {
        guard hasMoreHistory, !isRequestingMoreHistory else { return }
        isRequestingMoreHistory = true
        onLoadMoreHistory?()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticOffsetChange, !isAnimatingToBottom, didPerformInitialPlacement else { return }
        let distanceFromBottom = exactBottomOffset() - scrollView.contentOffset.y
        let distanceFromTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top

        if hasMoreHistory && !isRequestingMoreHistory && distanceFromTop < 220 && (scrollView.isDragging || scrollView.isDecelerating) {
            triggerLoadMoreHistory()
        }

        if scrollView.isDragging {
            let draggedUp = scrollView.contentOffset.y < dragStartOffsetY - 4
                || scrollView.panGestureRecognizer.translation(in: scrollView).y > 6
            if draggedUp && distanceFromBottom > 28 && autoFollowOutput {
                autoFollowOutput = false
                stopAutoScrollDisplayLink()
                onAutoFollowChanged?(false)
            }
        } else if scrollView.isDecelerating && distanceFromBottom <= 16 && !autoFollowOutput {
            autoFollowOutput = true
            onAutoFollowChanged?(true)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            handleUserScrollDidSettle()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        handleUserScrollDidSettle()
    }

    private func handleUserScrollDidSettle() {
        let distanceFromBottom = exactBottomOffset() - tableView.contentOffset.y
        if distanceFromBottom <= 24 && !autoFollowOutput {
            autoFollowOutput = true
            onAutoFollowChanged?(true)
        }
        reportUserScrolling(false)
        updateAutoScrollDisplayLinkState()
        if hasPendingDeferredHeightRefresh {
            hasPendingDeferredHeightRefresh = false
            scheduleCellHeightPass(forceImmediate: false)
        }
    }

    // MARK: - 点击消息区收起键盘

    @objc private func handleTableViewTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onDismissKeyboard?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isKeyboardActive || isKeyboardVisible else { return false }
        var current: UIView? = touch.view
        while let v = current {
            if v is UIControl || v is UITextField {
                return false
            }
            if let tv = v as? UITextView, tv.isEditable {
                return false
            }
            if v === tableView {
                break
            }
            current = v.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - 诊断报告生成

    func buildDiagnosticsReport() -> String {
        var lines: [String] = [
            "OpenMCP 对话布局诊断报告 (UIKit 分段表格引擎)",
            "采集时间：\(ISO8601DateFormatter().string(from: Date()))",
            "总行数：\(rows.count)，可视区尺寸：\(String(format: "%.1f x %.1f", tableView.bounds.width, tableView.bounds.height))",
            "contentSize：\(String(format: "%.1f x %.1f", tableView.contentSize.width, tableView.contentSize.height))，contentOffset.y：\(String(format: "%.1f", tableView.contentOffset.y))",
            "隐私：不包含对话正文、工具参数、工具结果或密钥。",
            ""
        ]

        let visiblePaths = (tableView.indexPathsForVisibleRows ?? []).sorted()
        lines.append("当前屏幕可见行 (\(visiblePaths.count) 行)：")

        var prevRect: CGRect?
        for ip in visiblePaths where ip.row < rows.count {
            let rect = tableView.rectForRow(at: ip)
            let item = rows[ip.row]
            lines.append("[\(ip.row + 1)/\(rows.count)] \(item.id.prefix(20)) frame=(x=\(String(format: "%.1f", rect.minX)), y=\(String(format: "%.1f", rect.minY)), w=\(String(format: "%.1f", rect.width)), h=\(String(format: "%.1f", rect.height)))")
            if let prev = prevRect {
                lines.append("  与上一行物理间距：\(String(format: "%.1f", rect.minY - prev.maxY)) pt")
            }
            prevRect = rect
        }

        return lines.joined(separator: "\n")
    }
}

private extension SoftThemePreset {
    var palette: AppThemePalette {
        AppThemePalette.make(backgroundHex: backgroundHex, accentHex: accentHex)
    }
}
