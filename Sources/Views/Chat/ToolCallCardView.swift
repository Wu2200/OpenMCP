import SwiftUI
import UIKit

struct TurnFoldState: Equatable {
    var isProcessExpanded: Bool = false
    var isLivePreviewDismissed: Bool = false
    var isShowingAllToolCalls: Bool = false
    var expandedToolCallIndices: Set<Int> = []
    var expandedReasoningIds: Set<String> = []

    var cacheFingerprint: String {
        let calls = expandedToolCallIndices.sorted().map(String.init).joined(separator: ",")
        let reasons = expandedReasoningIds.sorted().joined(separator: ",")
        return "\(isProcessExpanded ? 1 : 0)_\(isLivePreviewDismissed ? 1 : 0)_\(isShowingAllToolCalls ? 1 : 0)_\(calls)_\(reasons)"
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

private struct LiveInlineDurationText: View {
    let startDate: Date
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            Text(ThinkingStatusView.formatElapsed(elapsed))
                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(color)
        }
    }
}

private enum ProcessTimelineEntry: Identifiable {
    case reasoning(id: String, text: String, durationSeconds: TimeInterval?, liveStartDate: Date?, isStreamingThisStep: Bool)
    case toolCall(id: String, globalIndex: Int, call: ToolCallItem)

    var id: String {
        switch self {
        case .reasoning(let id, _, _, _, _): return id
        case .toolCall(let id, _, _): return id
        }
    }
}

struct AssistantProcessFoldView: View, Equatable {
    private static let recentTimelineLimit = 4

    let toolCalls: [ToolCallItem]
    let reasoningText: String
    var steps: [AssistantTurnStep] = []
    let isStreamingReasoning: Bool
    var liveReasoningStartDate: Date? = nil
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
    var expandedReasoningIds: Set<String> = []
    var onToggleExpanded: () -> Void = {}
    var onDismissLivePreview: () -> Void = {}
    var onToggleShowAll: () -> Void = {}
    var onToggleCall: (Int) -> Void = { _ in }
    var onToggleReasoning: (String) -> Void = { _ in }
    var onInspectToolCall: ((Int) -> Void)? = nil
    var onInspectReasoning: ((String) -> Void)? = nil

    static func == (lhs: AssistantProcessFoldView, rhs: AssistantProcessFoldView) -> Bool {
        lhs.toolCalls == rhs.toolCalls &&
        lhs.reasoningText == rhs.reasoningText &&
        lhs.steps == rhs.steps &&
        lhs.isStreamingReasoning == rhs.isStreamingReasoning &&
        lhs.liveReasoningStartDate == rhs.liveReasoningStartDate &&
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
        lhs.expandedCallIndices == rhs.expandedCallIndices &&
        lhs.expandedReasoningIds == rhs.expandedReasoningIds
    }

    private var nonPlanToolCalls: [ToolCallItem] {
        toolCalls.filter { !TaskPlanTools.isTaskPlanTool($0.name) }
    }

    private var hasTools: Bool {
        !nonPlanToolCalls.isEmpty
    }

    private var hasReasoning: Bool {
        !reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var latestCall: ToolCallItem? {
        if let executing = nonPlanToolCalls.last(where: { $0.isExecuting }) {
            return executing
        }
        return nonPlanToolCalls.last
    }

    private var completedCount: Int {
        nonPlanToolCalls.filter { !$0.isExecuting }.count
    }

    private var anyExecuting: Bool {
        nonPlanToolCalls.contains { $0.isExecuting }
    }

    private var hasError: Bool {
        nonPlanToolCalls.contains { $0.error != nil }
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
                return nonPlanToolCalls.count == 1 ? "调用异常 · \(cleanName)" : "工具调用异常 · \(nonPlanToolCalls.count) 次"
            }
            if hasReasoning {
                return "已思考 · 调用 \(nonPlanToolCalls.count) 次工具"
            }
            if nonPlanToolCalls.count == 1 {
                return "已调用 \(cleanName)"
            }
            return "已调用 \(nonPlanToolCalls.count) 次工具"
        }
        return "已深度思考"
    }

    private var hasExpandableContent: Bool {
        hasTools || hasReasoning
    }

    private var hasSingleReasoningOnly: Bool {
        guard hasReasoning && !hasTools else { return false }
        let nonEmptyReasoningSteps = steps.reduce(0) { $0 + ($1.trimmedReasoning.isEmpty ? 0 : 1) }
        return nonEmptyReasoningSteps <= 1
    }

    private var isShowingLivePreview: Bool {
        !isExpanded && isLiveGenerating && !hasBodyText && hasExpandableContent && !isLivePreviewDismissed && !hasSingleReasoningOnly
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
                    let liveStart = isStreamingStep ? (liveReasoningStartDate ?? startDate) : nil
                    entries.append(
                        .reasoning(
                            id: "r_\(step.id)_\(stepIdx)",
                            text: r,
                            durationSeconds: step.reasoningDurationSeconds,
                            liveStartDate: liveStart,
                            isStreamingThisStep: isStreamingStep
                        )
                    )
                }
                for call in step.toolCalls {
                    if !TaskPlanTools.isTaskPlanTool(call.name) {
                        entries.append(.toolCall(id: "t_\(step.id)_\(globalToolIdx)_\(call.id)", globalIndex: globalToolIdx, call: call))
                    }
                    globalToolIdx += 1
                }
            }
            if !entries.isEmpty {
                if !entries.contains(where: { if case .toolCall = $0 { return true }; return false }) && !nonPlanToolCalls.isEmpty {
                    for (idx, call) in toolCalls.enumerated() where !TaskPlanTools.isTaskPlanTool(call.name) {
                        entries.append(.toolCall(id: "t_fallback_\(idx)_\(call.id)", globalIndex: idx, call: call))
                    }
                }
                return entries
            }
        }

        let trimmedR = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedR.isEmpty {
            let liveStart = isStreamingReasoning ? (liveReasoningStartDate ?? startDate) : nil
            entries.append(
                .reasoning(
                    id: "r_all",
                    text: trimmedR,
                    durationSeconds: totalDurationSeconds,
                    liveStartDate: liveStart,
                    isStreamingThisStep: isStreamingReasoning
                )
            )
        }
        for (idx, call) in toolCalls.enumerated() where !TaskPlanTools.isTaskPlanTool(call.name) {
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

    private func hasVisibleShimmeringChild(in entries: [ProcessTimelineEntry]) -> Bool {
        guard isLiveGenerating, isContentVisible else { return false }
        let displayedEntries: [ProcessTimelineEntry]
        if isExpanded {
            if !hasTools && entries.count == 1 {
                return false
            }
            let firstDisplayedIndex = isShowingAllCalls ? 0 : max(0, entries.count - Self.recentTimelineLimit)
            displayedEntries = entries.isEmpty ? [] : Array(entries[firstDisplayedIndex...])
        } else {
            displayedEntries = Array(entries.suffix(Self.recentTimelineLimit))
        }
        return displayedEntries.contains { entry in
            switch entry {
            case .reasoning(_, _, _, _, let isStreamingStep):
                return isStreamingStep
            case .toolCall(_, _, let call):
                return call.isExecuting
            }
        }
    }

    private func shouldAnimateHeaderRow(in entries: [ProcessTimelineEntry]) -> Bool {
        guard isLiveGenerating else { return false }
        if hasVisibleShimmeringChild(in: entries) {
            return false
        }
        return isActivePhase
    }

    var body: some View {
        let entries = (isExpanded || isShowingLivePreview) ? timelineEntries : []

        VStack(alignment: .leading, spacing: 6) {
            if hasExpandableContent {
                Button(action: handleHeaderTap) {
                    headerRow(entries: entries)
                }
                .buttonStyle(.plain)
            } else {
                headerRow(entries: entries)
            }

            if hasExpandableContent && isExpanded {
                let firstDisplayedIndex = isShowingAllCalls ? 0 : max(0, entries.count - Self.recentTimelineLimit)
                let displayedEntries: [ProcessTimelineEntry] = entries.isEmpty ? [] : Array(entries[firstDisplayedIndex...])

                VStack(alignment: .leading, spacing: 4) {
                    if isShowingAllCalls && entries.count > Self.recentTimelineLimit {
                        Button(action: onToggleShowAll) {
                            Label("收起至最近 \(Self.recentTimelineLimit) 条记录", systemImage: "arrow.down")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 2)
                    }

                    ForEach(displayedEntries) { entry in
                        switch entry {
                        case .reasoning(let id, let text, let durationSeconds, let liveStartDate, let isStreamingStep):
                            if !hasTools && entries.count == 1 {
                                reasoningContentView(text: text, isStreamingStep: isStreamingStep)
                            } else {
                                ReasoningTimelineRowView(
                                    text: text,
                                    durationSeconds: durationSeconds,
                                    liveStartDate: liveStartDate,
                                    isStreamingStep: isStreamingStep,
                                    theme: theme,
                                    isExpanded: expandedReasoningIds.contains(id),
                                    onToggleExpanded: { onToggleReasoning(id) }
                                )
                            }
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

                    if !isShowingAllCalls && firstDisplayedIndex > 0 {
                        Button(action: onToggleShowAll) {
                            Label("显示全部 \(entries.count) 条记录", systemImage: "arrow.up")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
                .padding(.leading, 17.5)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(theme.border.opacity(0.85))
                        .frame(width: 1.5)
                        .padding(.leading, 6)
                }
                .transition(.identity)
            } else if isShowingLivePreview {
                livePreviewSection(entries: entries)
                    .transition(.identity)
            }
        }
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .animation(nil, value: isExpanded)
        .animation(nil, value: isLivePreviewDismissed)
        .animation(nil, value: isShowingAllCalls)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    @ViewBuilder
    private func reasoningContentView(text: String, isStreamingStep: Bool) -> some View {
        let displayReasoning = text.count > 8000
            ? "...(仅显示末尾思考内容)\n" + String(text.suffix(8000))
            : text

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

    private func livePreviewSection(entries: [ProcessTimelineEntry]) -> some View {
        let recentEntries = Array(entries.suffix(Self.recentTimelineLimit))
        let hasHiddenHistory = entries.count > recentEntries.count

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(recentEntries) { entry in
                switch entry {
                case .reasoning(let id, _, let durationSeconds, let liveStartDate, let isStreamingStep):
                    Button {
                        if let onInspectReasoning {
                            onInspectReasoning(id)
                        } else {
                            onToggleExpanded()
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "lightbulb")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(isStreamingStep ? theme.accent : theme.mutedText)
                                .frame(width: 14, alignment: .center)

                            ShimmeringStatusText(
                                text: isStreamingStep ? "深度思考中" : "思考内容",
                                font: .system(size: 12, weight: .medium),
                                baseColor: isStreamingStep ? theme.primaryText : theme.secondaryText,
                                highlightColor: theme.accent,
                                peakColor: theme.isDark ? .white : .white.opacity(0.95),
                                isDark: theme.isDark,
                                isAnimating: isStreamingStep
                            )

                            Spacer(minLength: 4)

                            if isStreamingStep {
                                LiveInlineDurationText(startDate: liveStartDate ?? startDate, color: theme.accent)
                            } else if let dur = durationSeconds {
                                Text(ThinkingStatusView.formatElapsed(dur))
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                                    .foregroundColor(theme.mutedText)
                            } else {
                                Text("已完成")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(theme.mutedText)
                            }

                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(theme.mutedText)
                        }
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .padding(.vertical, 1.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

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

                                ShimmeringStatusText(
                                    text: ToolCallSummaryGroupView.cleanToolDisplayName(call.name),
                                    font: .system(size: 12, weight: .medium, design: .monospaced),
                                    baseColor: call.isExecuting ? theme.primaryText : theme.secondaryText,
                                    highlightColor: theme.accent,
                                    peakColor: theme.isDark ? .white : .white.opacity(0.95),
                                    isDark: theme.isDark,
                                    isAnimating: call.isExecuting
                                )

                                Spacer(minLength: 4)

                                if call.isExecuting {
                                    Text("执行中")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(theme.accent)
                                } else if call.error != nil {
                                    Text(call.durationSeconds.map { "调用失败 · \(ThinkingStatusView.formatElapsed($0))" } ?? "调用失败")
                                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(.orange)
                                } else if let dur = call.durationSeconds {
                                    Text("调用成功 · \(ThinkingStatusView.formatElapsed(dur))")
                                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(theme.mutedText)
                                } else {
                                    Text("调用成功")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(theme.mutedText)
                                }

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(theme.mutedText)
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
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .padding(.vertical, 1.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if hasHiddenHistory {
                Button(action: onToggleExpanded) {
                    Label("显示全部 \(entries.count) 条记录", systemImage: "arrow.up")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(theme.accent)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .padding(.leading, 17.5)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(theme.border.opacity(0.85))
                .frame(width: 1.5)
                .padding(.leading, 6)
        }
    }

    private func headerRow(entries: [ProcessTimelineEntry]) -> some View {
        let animateHeader = shouldAnimateHeaderRow(in: entries)
        return HStack(spacing: 6) {
            if hasExpandableContent || isLiveGenerating {
                Image(systemName: statusIconName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(statusColor)
                    .frame(width: 15, height: 15)

                ShimmeringStatusText(
                    text: headlineText,
                    font: .system(size: 12.5, weight: .medium),
                    baseColor: isActivePhase ? theme.primaryText : theme.secondaryText,
                    highlightColor: theme.accent,
                    peakColor: theme.isDark ? .white : .white.opacity(0.95),
                    isDark: theme.isDark,
                    isAnimating: animateHeader
                )

                if anyExecuting && hasTools {
                    Text("\(completedCount)/\(nonPlanToolCalls.count)")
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
        .frame(height: hasExpandableContent || isLiveGenerating ? 24 : 18)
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
        if TaskPlanTools.isTaskPlanTool(rawName) {
            return TaskPlanTools.readableName(rawName)
        }
        if LocalWorkspaceTools.isWorkspaceTool(rawName) {
            return LocalWorkspaceTools.readableName(rawName)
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

private struct ReasoningTimelineRowView: View {
    let text: String
    var durationSeconds: TimeInterval? = nil
    var liveStartDate: Date? = nil
    let isStreamingStep: Bool
    let theme: AppThemePalette
    var isExpanded: Bool = false
    var onToggleExpanded: () -> Void = {}

    var body: some View {
        let displayReasoning = text.count > 8000
            ? "...(仅显示末尾思考内容)\n" + String(text.suffix(8000))
            : text

        VStack(alignment: .leading, spacing: 5) {
            Button(action: onToggleExpanded) {
                HStack(spacing: 7) {
                    Image(systemName: "lightbulb")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(isStreamingStep ? theme.accent : theme.mutedText)
                        .frame(width: 14, alignment: .center)

                    ShimmeringStatusText(
                        text: isStreamingStep ? "深度思考中" : "思考内容",
                        font: .system(size: 12, weight: .medium),
                        baseColor: isStreamingStep ? theme.primaryText : theme.secondaryText,
                        highlightColor: theme.accent,
                        peakColor: theme.isDark ? .white : .white.opacity(0.95),
                        isDark: theme.isDark,
                        isAnimating: isStreamingStep
                    )

                    Spacer(minLength: 4)

                    if isStreamingStep {
                        LiveInlineDurationText(startDate: liveStartDate ?? Date(), color: theme.accent)
                    } else if let dur = durationSeconds {
                        Text(ThinkingStatusView.formatElapsed(dur))
                            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundColor(theme.mutedText)
                    } else {
                        Text("已完成")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(theme.mutedText)
                    }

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
                Group {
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
                .padding(.leading, 21)
                .padding(.bottom, 2)
                .transition(.identity)
            }
        }
        .animation(nil, value: isExpanded)
        .transaction { transaction in
            transaction.animation = nil
        }
    }
}

struct ToolCallCardView: View {
    let toolCall: ToolCallItem
    let theme: AppThemePalette
    var stepNumber: Int? = nil
    var isExpanded: Bool = false
    var onToggleExpanded: () -> Void = {}
    @State private var previewImageAttachment: ChatAttachment? = nil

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

                    ShimmeringStatusText(
                        text: ToolCallSummaryGroupView.cleanToolDisplayName(toolCall.name),
                        font: .system(size: 12, weight: .medium, design: .monospaced),
                        baseColor: theme.primaryText,
                        highlightColor: theme.accent,
                        peakColor: theme.isDark ? .white : .white.opacity(0.95),
                        isDark: theme.isDark,
                        isAnimating: toolCall.isExecuting
                    )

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
                VStack(alignment: .leading, spacing: 5) {
                    if let err = toolCall.error, !err.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("失败原因")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.orange)

                            Text(err)
                                .font(.system(size: 11))
                                .foregroundColor(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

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

                    if let images = toolCall.resultImages, !images.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("返回图片 (\(images.count))")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(theme.secondaryText)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(images) { att in
                                        if let data = att.resolvedMediaData(),
                                           let uiImg = UIImage(data: data) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 64, height: 64)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .stroke(theme.border, lineWidth: 1)
                                                )
                                                .onTapGesture {
                                                    previewImageAttachment = att
                                                }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.leading, stepNumber == nil ? 21 : 15)
                .transition(.identity)
            }
        }
        .sheet(item: $previewImageAttachment) { att in
            AttachmentImagePreviewSheet(attachment: att, theme: theme)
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
        if toolCall.error != nil {
            if let dur = toolCall.durationSeconds {
                return "调用失败 · \(ThinkingStatusView.formatElapsed(dur))"
            }
            return "调用失败"
        }
        if let dur = toolCall.durationSeconds {
            return "调用成功 · \(ThinkingStatusView.formatElapsed(dur))"
        }
        return "调用成功"
    }
}

struct ComposerTaskPlanBar: View, Equatable {
    let steps: [TaskPlanStep]
    let isLiveGenerating: Bool
    let theme: AppThemePalette
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    var onDismiss: (() -> Void)? = nil

    static func == (lhs: ComposerTaskPlanBar, rhs: ComposerTaskPlanBar) -> Bool {
        lhs.steps == rhs.steps &&
        lhs.isLiveGenerating == rhs.isLiveGenerating &&
        lhs.theme == rhs.theme &&
        lhs.isExpanded == rhs.isExpanded &&
        (lhs.onDismiss == nil) == (rhs.onDismiss == nil)
    }

    var body: some View {
        let completedCount = steps.filter { $0.status.isFinished }.count
        let isAllDone = !steps.isEmpty && completedCount == steps.count
        let hasFailed = steps.contains { $0.status == .failed }
        let activeStep = steps.first { $0.status == .inProgress }

        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                stepListContent
                    .padding(.horizontal, 12)
                    .padding(.top, 9)
                    .padding(.bottom, 8)

                Rectangle()
                    .fill(theme.border.opacity(0.75))
                    .frame(height: 0.5)
            }

            HStack(spacing: 8) {
                Button(action: onToggleExpanded) {
                    HStack(spacing: 8) {
                        Image(systemName: headerIconName(isAllDone: isAllDone, hasFailed: hasFailed))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(headerIconColor(isAllDone: isAllDone, hasFailed: hasFailed, hasActive: activeStep != nil))
                            .frame(width: 15, height: 15, alignment: .center)

                        Text(headerTitle(isAllDone: isAllDone, hasFailed: hasFailed, activeStep: activeStep))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor((activeStep != nil && isLiveGenerating) ? theme.primaryText : theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        Text("\(completedCount)/\(steps.count)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundColor(isAllDone ? theme.accent : theme.mutedText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((isAllDone ? theme.accent : theme.mutedText).opacity(0.12))
                            .clipShape(Capsule())
                            .fixedSize()

                        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(theme.mutedText)
                            .fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(theme.mutedText)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(theme.isDark ? 0.2 : 0.04), radius: 4, x: 0, y: 1)
        .animation(nil, value: isExpanded)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    @ViewBuilder
    private var stepListContent: some View {
        let rows = VStack(alignment: .leading, spacing: 6) {
            ForEach(steps) { step in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: iconName(for: step.status))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(iconColor(for: step.status))
                        .frame(width: 15, height: 17, alignment: .center)

                    Text(step.title)
                        .font(.system(size: 12.5, weight: step.status == .inProgress ? .medium : .regular))
                        .foregroundColor(textColor(for: step.status))
                        .strikethrough(step.status == .skipped, color: theme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if steps.count > 6 {
            ScrollView(.vertical, showsIndicators: true) {
                rows
            }
            .frame(height: 165)
        } else {
            rows
        }
    }

    private func headerIconName(isAllDone: Bool, hasFailed: Bool) -> String {
        if isAllDone { return "checkmark.circle.fill" }
        if hasFailed { return "exclamationmark.circle.fill" }
        return "checklist"
    }

    private func headerIconColor(isAllDone: Bool, hasFailed: Bool, hasActive: Bool) -> Color {
        if hasFailed { return .orange }
        if isAllDone || (hasActive && isLiveGenerating) { return theme.accent }
        return theme.secondaryText
    }

    private func headerTitle(isAllDone: Bool, hasFailed: Bool, activeStep: TaskPlanStep?) -> String {
        if isExpanded {
            return isAllDone ? "任务清单 · 全部已完成" : "任务清单"
        }
        if let activeStep {
            return activeStep.title
        }
        if isAllDone {
            return "全部任务已完成"
        }
        if hasFailed {
            return "部分任务执行异常"
        }
        if let nextStep = steps.first(where: { $0.status == .pending }) {
            return nextStep.title
        }
        return "任务清单"
    }

    private func iconName(for status: TaskPlanStepStatus) -> String {
        switch status {
        case .completed: return "checkmark.circle.fill"
        case .inProgress: return "circle.dotted"
        case .failed: return "xmark.circle.fill"
        case .skipped: return "minus.circle"
        case .pending: return "circle"
        }
    }

    private func iconColor(for status: TaskPlanStepStatus) -> Color {
        switch status {
        case .completed, .inProgress: return theme.accent
        case .failed: return .orange
        case .skipped, .pending: return theme.mutedText
        }
    }

    private func textColor(for status: TaskPlanStepStatus) -> Color {
        switch status {
        case .inProgress: return theme.primaryText
        case .completed: return theme.secondaryText
        case .failed: return .orange
        case .skipped, .pending: return theme.mutedText
        }
    }
}
