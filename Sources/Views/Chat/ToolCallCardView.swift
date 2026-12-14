import SwiftUI
import UIKit

struct TurnFoldState: Equatable {
    var isProcessExpanded: Bool = false
    var isLivePreviewDismissed: Bool = false
    var isShowingAllToolCalls: Bool = false
    var expandedToolCallIndices: Set<Int> = []

    var cacheFingerprint: String {
        let calls = expandedToolCallIndices.sorted().map(String.init).joined(separator: ",")
        return "\(isProcessExpanded ? 1 : 0)_\(isLivePreviewDismissed ? 1 : 0)_\(isShowingAllToolCalls ? 1 : 0)_\(calls)"
    }
}

private struct LiveTurnElapsedBadge: View {
    let startDate: Date
    let theme: AppThemePalette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            HStack(spacing: 3) {
                Image(systemName: "clock")
                    .font(.system(size: 10.5, weight: .regular))
                Text(ThinkingStatusView.formatElapsed(elapsed))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
            }
            .foregroundColor(theme.mutedText)
        }
    }
}

private struct InlineThinkingDots: View {
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.14)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = (sin(t * 3.0 - Double(index) * 0.85) + 1.0) * 0.5
                    Circle()
                        .fill(color.opacity(0.32 + 0.58 * wave))
                        .frame(width: 3.5, height: 3.5)
                }
            }
        }
    }
}

private enum ProcessTimelineEntry: Identifiable {
    case reasoning(id: String, text: String, isStreamingThisStep: Bool)
    case toolCall(id: String, globalIndex: Int, call: ToolCallItem)

    var id: String {
        switch self {
        case .reasoning(let id, _, _): return id
        case .toolCall(let id, _, _): return id
        }
    }
}

struct AssistantProcessFoldView: View, Equatable {
    let toolCalls: [ToolCallItem]
    let reasoningText: String
    var steps: [AssistantTurnStep] = []
    let isStreamingReasoning: Bool
    var isLiveGenerating: Bool = false
    var liveStatusText: String = ""
    var hasBodyText: Bool = true
    var totalDurationSeconds: TimeInterval? = nil
    let startDate: Date
    let theme: AppThemePalette
    let width: CGFloat
    var isExpanded: Bool = false
    var isLivePreviewDismissed: Bool = false
    var isShowingAllCalls: Bool = false
    var expandedCallIndices: Set<Int> = []
    var onToggleExpanded: () -> Void = {}
    var onDismissLivePreview: () -> Void = {}
    var onToggleShowAll: () -> Void = {}
    var onToggleCall: (Int) -> Void = { _ in }
    var onInspectToolCall: ((Int) -> Void)? = nil

    static func == (lhs: AssistantProcessFoldView, rhs: AssistantProcessFoldView) -> Bool {
        lhs.toolCalls == rhs.toolCalls &&
        lhs.reasoningText == rhs.reasoningText &&
        lhs.steps == rhs.steps &&
        lhs.isStreamingReasoning == rhs.isStreamingReasoning &&
        lhs.isLiveGenerating == rhs.isLiveGenerating &&
        lhs.liveStatusText == rhs.liveStatusText &&
        lhs.hasBodyText == rhs.hasBodyText &&
        lhs.totalDurationSeconds == rhs.totalDurationSeconds &&
        lhs.startDate == rhs.startDate &&
        lhs.theme == rhs.theme &&
        lhs.width == rhs.width &&
        lhs.isExpanded == rhs.isExpanded &&
        lhs.isLivePreviewDismissed == rhs.isLivePreviewDismissed &&
        lhs.isShowingAllCalls == rhs.isShowingAllCalls &&
        lhs.expandedCallIndices == rhs.expandedCallIndices
    }

    private var hasTools: Bool {
        !toolCalls.isEmpty
    }

    private var hasReasoning: Bool {
        !reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var latestCall: ToolCallItem? {
        if let executing = toolCalls.last(where: { $0.isExecuting }) {
            return executing
        }
        return toolCalls.last
    }

    private var completedCount: Int {
        toolCalls.filter { !$0.isExecuting }.count
    }

    private var anyExecuting: Bool {
        toolCalls.contains { $0.isExecuting }
    }

    private var hasError: Bool {
        toolCalls.contains { $0.error != nil }
    }

    private var shouldShowHeaderError: Bool {
        !isLiveGenerating && hasError && !hasBodyText
    }

    private var isWaitingNextStep: Bool {
        isLiveGenerating && !anyExecuting && !isStreamingReasoning && !hasBodyText
    }

    private var isActivePhase: Bool {
        anyExecuting || isStreamingReasoning || isWaitingNextStep || (isLiveGenerating && !hasTools && !hasReasoning)
    }

    private var statusColor: Color {
        if anyExecuting { return theme.accent }
        if isStreamingReasoning || isWaitingNextStep { return theme.accent }
        if isLiveGenerating && !hasTools && !hasReasoning { return theme.accent }
        if shouldShowHeaderError { return .orange }
        return theme.secondaryText
    }

    private var statusIconName: String {
        if anyExecuting { return "wrench.and.screwdriver.fill" }
        if isStreamingReasoning { return "brain.head.profile" }
        if isWaitingNextStep { return "sparkles" }
        if isLiveGenerating && !hasTools && !hasReasoning { return "sparkles" }
        if shouldShowHeaderError { return "exclamationmark.triangle.fill" }
        if hasTools && hasReasoning { return "sparkles" }
        if hasTools { return "wrench.and.screwdriver" }
        if hasReasoning { return "brain.head.profile" }
        return "sparkles"
    }

    private var showAnimatedDots: Bool {
        isLiveGenerating && (isStreamingReasoning || isWaitingNextStep || (!hasTools && !hasReasoning))
    }

    private var headlineText: String {
        if anyExecuting, let latest = latestCall {
            let cleanName = ToolCallSummaryGroupView.cleanToolDisplayName(latest.name)
            return "正在调用 \(cleanName)"
        }
        if isStreamingReasoning {
            return "深度思考中"
        }
        if isWaitingNextStep {
            let trimmed = liveStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "等待响应" : trimmed
        }
        if isLiveGenerating && !hasTools && !hasReasoning {
            return "回复中"
        }
        if let latest = latestCall {
            let cleanName = ToolCallSummaryGroupView.cleanToolDisplayName(latest.name)
            if shouldShowHeaderError {
                return toolCalls.count == 1 ? "调用异常 · \(cleanName)" : "工具调用异常 · \(toolCalls.count) 次"
            }
            if hasReasoning {
                return "已思考 · 调用 \(toolCalls.count) 次工具"
            }
            if toolCalls.count == 1 {
                return "已调用 \(cleanName)"
            }
            return "已调用 \(toolCalls.count) 次工具"
        }
        return "已深度思考"
    }

    private var hasExpandableContent: Bool {
        hasTools || hasReasoning
    }

    private var isShowingLivePreview: Bool {
        !isExpanded && isLiveGenerating && !hasBodyText && hasExpandableContent && !isLivePreviewDismissed
    }

    private var isContentVisible: Bool {
        hasExpandableContent && (isExpanded || isShowingLivePreview)
    }

    private var timelineEntries: [ProcessTimelineEntry] {
        var entries: [ProcessTimelineEntry] = []
        let lastReasoningStepIdx = steps.lastIndex(where: { !$0.trimmedReasoning.isEmpty })

        if !steps.isEmpty {
            var globalToolIdx = 0
            for (stepIdx, step) in steps.enumerated() {
                let r = step.trimmedReasoning
                if !r.isEmpty {
                    let isStreamingStep = isStreamingReasoning && (stepIdx == lastReasoningStepIdx)
                    entries.append(.reasoning(id: "r_\(step.id)_\(stepIdx)", text: r, isStreamingThisStep: isStreamingStep))
                }
                for call in step.toolCalls {
                    entries.append(.toolCall(id: "t_\(step.id)_\(globalToolIdx)_\(call.id)", globalIndex: globalToolIdx, call: call))
                    globalToolIdx += 1
                }
            }
            if !entries.isEmpty {
                if globalToolIdx == 0 && !toolCalls.isEmpty {
                    for (idx, call) in toolCalls.enumerated() {
                        entries.append(.toolCall(id: "t_fallback_\(idx)_\(call.id)", globalIndex: idx, call: call))
                    }
                }
                return entries
            }
        }

        let trimmedR = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedR.isEmpty {
            entries.append(.reasoning(id: "r_all", text: trimmedR, isStreamingThisStep: isStreamingReasoning))
        }
        for (idx, call) in toolCalls.enumerated() {
            entries.append(.toolCall(id: "t_all_\(idx)_\(call.id)", globalIndex: idx, call: call))
        }
        return entries
    }

    private static func tailSnippet(from text: String, maxChars: Int = 360) -> String {
        let tail = text.suffix(maxChars)
        let trimmed = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if text.count > maxChars, let firstNewline = trimmed.firstIndex(of: "\n") {
            let afterNewline = trimmed[trimmed.index(after: firstNewline)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !afterNewline.isEmpty {
                return afterNewline
            }
        }
        return trimmed
    }

    private static func compactArgumentHint(_ raw: String) -> String? {
        let prefix = raw.prefix(240)
        var cleaned = prefix
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("{") { cleaned.removeFirst() }
        if cleaned.hasSuffix("}") { cleaned.removeLast() }
        cleaned = cleaned.replacingOccurrences(of: "\"", with: "")
        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > 64 {
            return String(cleaned.prefix(64)) + "…"
        }
        return cleaned
    }

    private func handleHeaderTap() {
        if isExpanded {
            onToggleExpanded()
        } else if isShowingLivePreview {
            onDismissLivePreview()
        } else {
            onToggleExpanded()
        }
    }

    var body: some View {
        let entries = (isExpanded || isShowingLivePreview) ? timelineEntries : []

        VStack(alignment: .leading, spacing: 6) {
            if hasExpandableContent {
                Button(action: handleHeaderTap) {
                    headerRow
                }
                .buttonStyle(.plain)
            } else {
                headerRow
            }

            if hasExpandableContent && isExpanded {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle()
                        .fill(theme.border.opacity(0.85))
                        .frame(width: 1.5)
                        .padding(.leading, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .reasoning(_, let text, let isStreamingStep):
                                expandedReasoningRow(text: text, isStreamingStep: isStreamingStep)
                            case .toolCall(_, let globalIndex, let call):
                                ToolCallCardView(
                                    toolCall: call,
                                    theme: theme,
                                    stepNumber: nil,
                                    isExpanded: expandedCallIndices.contains(globalIndex),
                                    onToggleExpanded: { onToggleCall(globalIndex) }
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
                .transition(.identity)
            } else if isShowingLivePreview {
                livePreviewSection(entries: entries)
                    .transition(.identity)
            }
        }
        .frame(width: width, alignment: .leading)
        .animation(nil, value: isExpanded)
        .animation(nil, value: isLivePreviewDismissed)
        .animation(nil, value: isShowingAllCalls)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    @ViewBuilder
    private func expandedReasoningRow(text: String, isStreamingStep: Bool) -> some View {
        let displayReasoning = text.count > 8000
            ? "...(仅显示末尾思考内容)\n" + String(text.suffix(8000))
            : text

        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "lightbulb")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.mutedText)
                .frame(width: 14, height: 18, alignment: .center)

            if isStreamingStep {
                Text(displayReasoning)
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.secondaryText)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let attr = MarkdownRenderCache.shared.nsPlainText(
                    displayReasoning,
                    fontSize: 12.5,
                    weight: .regular,
                    lineSpacing: 3,
                    color: UIColor(theme.secondaryText)
                )
                let renderKey = "reason|\(theme.backgroundHex)|\(displayReasoning.utf8.count)|\(displayReasoning.hashValue)"
                SelectableRichTextView(
                    attributedText: attr,
                    renderKey: renderKey,
                    accentColor: theme.accent,
                    wrapsLines: true
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 3)
    }

    private func livePreviewSection(entries: [ProcessTimelineEntry]) -> some View {
        let recentEntries = Array(entries.suffix(4))
        let hasTruncatedReasoning = recentEntries.contains { entry in
            if case .reasoning(_, let text, _) = entry {
                return text.count > 160
            }
            return false
        }
        let hasHiddenHistory = entries.count > recentEntries.count || hasTruncatedReasoning

        return HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(theme.border.opacity(0.85))
                .frame(width: 1.5)
                .padding(.leading, 6)

            VStack(alignment: .leading, spacing: 5) {
                ForEach(recentEntries) { entry in
                    switch entry {
                    case .reasoning(_, let text, _):
                        let snippet = Self.tailSnippet(from: text)
                        if !snippet.isEmpty {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: "lightbulb")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(theme.mutedText)
                                    .frame(width: 14, height: 17, alignment: .center)

                                Text(snippet)
                                    .font(.system(size: 12))
                                    .foregroundColor(theme.secondaryText.opacity(0.92))
                                    .lineSpacing(2.5)
                                    .lineLimit(4)
                                    .truncationMode(.head)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 1.5)
                        }

                    case .toolCall(_, let globalIndex, let call):
                        let isLatest = (globalIndex == toolCalls.count - 1)
                        let argHint = isLatest ? Self.compactArgumentHint(call.arguments) : nil

                        Button {
                            if let onInspectToolCall {
                                onInspectToolCall(globalIndex)
                            } else {
                                onToggleExpanded()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 7) {
                                    Image(systemName: call.isExecuting ? "wrench.and.screwdriver.fill" : (call.error != nil ? "exclamationmark.triangle" : "wrench.and.screwdriver"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(call.error != nil ? .orange : (call.isExecuting ? theme.accent : theme.mutedText))
                                        .frame(width: 14, alignment: .center)

                                    Text(ToolCallSummaryGroupView.cleanToolDisplayName(call.name))
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(call.isExecuting ? theme.primaryText : theme.secondaryText)
                                        .lineLimit(1)

                                    Spacer(minLength: 4)

                                    if call.isExecuting {
                                        Text("执行中")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(theme.accent)
                                    } else if call.error != nil {
                                        Text("异常")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(.orange)
                                    } else if let dur = call.durationSeconds {
                                        Text(ThinkingStatusView.formatElapsed(dur))
                                            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                                            .foregroundColor(theme.mutedText)
                                    } else {
                                        Text("完成")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(theme.mutedText)
                                    }
                                }

                                if let argHint {
                                    Text(argHint)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(theme.mutedText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .padding(.leading, 21)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 1.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if hasHiddenHistory {
                    Button(action: onToggleExpanded) {
                        Text("查看完整思考与调用记录")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(theme.accent)
                            .padding(.top, 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if hasExpandableContent || isLiveGenerating {
                Image(systemName: statusIconName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(statusColor)
                    .frame(width: 15, height: 15)

                Text(headlineText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(isActivePhase ? theme.primaryText : theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if showAnimatedDots {
                    InlineThinkingDots(color: theme.accent)
                        .fixedSize()
                        .layoutPriority(1)
                } else if anyExecuting && hasTools {
                    Text("\(completedCount)/\(toolCalls.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(theme.mutedText)
                        .fixedSize()
                        .layoutPriority(1)
                }

                if hasExpandableContent {
                    Image(systemName: isContentVisible ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(theme.mutedText.opacity(0.85))
                        .fixedSize()
                        .layoutPriority(1)
                }
            }

            Spacer(minLength: 8)

            if isLiveGenerating {
                LiveTurnElapsedBadge(startDate: startDate, theme: theme)
                    .fixedSize()
                    .layoutPriority(2)
            } else if let duration = totalDurationSeconds {
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                        .font(.system(size: 10.5, weight: .regular))
                    Text(ThinkingStatusView.formatElapsed(duration))
                        .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
                }
                .foregroundColor(theme.mutedText)
                .fixedSize()
                .layoutPriority(2)
            }
        }
        .frame(height: hasExpandableContent || isLiveGenerating ? 26 : 20)
        .contentShape(Rectangle())
    }
}

struct ToolCallSummaryGroupView: View, Equatable {
    let toolCalls: [ToolCallItem]
    let theme: AppThemePalette
    var isGroupExpanded: Bool = false
    var isShowingAllCalls: Bool = false
    var expandedCallIndices: Set<Int> = []
    var onToggleGroup: () -> Void = {}
    var onToggleShowAll: () -> Void = {}
    var onToggleCall: (Int) -> Void = { _ in }

    static func == (lhs: ToolCallSummaryGroupView, rhs: ToolCallSummaryGroupView) -> Bool {
        lhs.toolCalls == rhs.toolCalls &&
        lhs.theme == rhs.theme &&
        lhs.isGroupExpanded == rhs.isGroupExpanded &&
        lhs.isShowingAllCalls == rhs.isShowingAllCalls &&
        lhs.expandedCallIndices == rhs.expandedCallIndices
    }

    static func cleanToolDisplayName(_ rawName: String) -> String {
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

    var body: some View {
        AssistantProcessFoldView(
            toolCalls: toolCalls,
            reasoningText: "",
            isStreamingReasoning: false,
            startDate: Date(),
            theme: theme,
            width: max(220, UIScreen.main.bounds.width - 28),
            isExpanded: isGroupExpanded,
            isShowingAllCalls: isShowingAllCalls,
            expandedCallIndices: expandedCallIndices,
            onToggleExpanded: onToggleGroup,
            onToggleShowAll: onToggleShowAll,
            onToggleCall: onToggleCall
        )
    }
}

struct ToolCallCardView: View {
    let toolCall: ToolCallItem
    let theme: AppThemePalette
    var stepNumber: Int? = nil
    var isExpanded: Bool = false
    var onToggleExpanded: () -> Void = {}

    private static let previewCharacterLimit = 1200

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: onToggleExpanded) {
                HStack(spacing: 7) {
                    if let step = stepNumber {
                        Text("#\(step)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(statusColor)
                    } else {
                        Image(systemName: toolCall.isExecuting ? "wrench.and.screwdriver.fill" : (toolCall.error != nil ? "exclamationmark.triangle" : "wrench.and.screwdriver"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(toolCall.error != nil ? .orange : (toolCall.isExecuting ? theme.accent : theme.mutedText))
                            .frame(width: 14, alignment: .center)
                    }

                    Text(ToolCallSummaryGroupView.cleanToolDisplayName(toolCall.name))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(theme.primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(statusLabel)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(toolCall.isExecuting ? theme.accent : (toolCall.error != nil ? .orange : theme.mutedText))
                        .lineLimit(1)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(theme.mutedText)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 26)
                .padding(.vertical, 1.5)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text("调用参数")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.secondaryText)

                    ScrollView(.vertical, showsIndicators: true) {
                        Text(Self.preview(toolCall.arguments))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(theme.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxHeight: 96)
                }
                .padding(.leading, stepNumber == nil ? 21 : 15)
                .transition(.identity)
            }
        }
        .animation(nil, value: isExpanded)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private static func preview(_ text: String) -> String {
        let end = text.index(text.startIndex, offsetBy: previewCharacterLimit, limitedBy: text.endIndex) ?? text.endIndex
        guard end < text.endIndex else { return text }
        return String(text[..<end]) + "\n\n… 内容较长，仅显示前 \(previewCharacterLimit) 个字符。"
    }

    private var statusColor: Color {
        if toolCall.isExecuting { return theme.accent }
        if toolCall.error != nil { return .orange }
        return theme.accent
    }

    private var statusLabel: String {
        if toolCall.isExecuting { return "执行中" }
        if let err = toolCall.error { return "异常: \(err)" }
        if let dur = toolCall.durationSeconds {
            return ThinkingStatusView.formatElapsed(dur)
        }
        return "调用成功"
    }
}
