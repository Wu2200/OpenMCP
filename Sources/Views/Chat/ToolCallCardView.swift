import SwiftUI
import UIKit

struct TurnFoldState: Equatable {
    var isProcessExpanded: Bool = false
    var isShowingAllToolCalls: Bool = false
    var expandedToolCallIndices: Set<Int> = []

    var cacheFingerprint: String {
        let calls = expandedToolCallIndices.sorted().map(String.init).joined(separator: ",")
        return "\(isProcessExpanded ? 1 : 0)_\(isShowingAllToolCalls ? 1 : 0)_\(calls)"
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

struct AssistantProcessFoldView: View, Equatable {
    let toolCalls: [ToolCallItem]
    let reasoningText: String
    let isStreamingReasoning: Bool
    var isLiveGenerating: Bool = false
    var totalDurationSeconds: TimeInterval? = nil
    let startDate: Date
    let theme: AppThemePalette
    let width: CGFloat
    var isExpanded: Bool = false
    var isShowingAllCalls: Bool = false
    var expandedCallIndices: Set<Int> = []
    var onToggleExpanded: () -> Void = {}
    var onToggleShowAll: () -> Void = {}
    var onToggleCall: (Int) -> Void = { _ in }

    static func == (lhs: AssistantProcessFoldView, rhs: AssistantProcessFoldView) -> Bool {
        lhs.toolCalls == rhs.toolCalls &&
        lhs.reasoningText == rhs.reasoningText &&
        lhs.isStreamingReasoning == rhs.isStreamingReasoning &&
        lhs.isLiveGenerating == rhs.isLiveGenerating &&
        lhs.totalDurationSeconds == rhs.totalDurationSeconds &&
        lhs.startDate == rhs.startDate &&
        lhs.theme == rhs.theme &&
        lhs.width == rhs.width &&
        lhs.isExpanded == rhs.isExpanded &&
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
        latestCall?.error != nil
    }

    private var statusColor: Color {
        if hasError { return .orange }
        if anyExecuting || isStreamingReasoning { return theme.accent }
        return theme.secondaryText
    }

    private var statusIconName: String {
        if hasError { return "exclamationmark.triangle.fill" }
        if anyExecuting { return "wrench.and.screwdriver.fill" }
        if isStreamingReasoning { return "sparkles" }
        if hasTools { return "wrench.and.screwdriver" }
        if hasReasoning { return "brain.head.profile" }
        return "sparkles"
    }

    private var reasoningPreviewLine: String {
        let tail = reasoningText.suffix(240)
        var idx = tail.endIndex
        var lineEnd = tail.endIndex
        var foundNonWhitespace = false

        while idx > tail.startIndex {
            let prev = tail.index(before: idx)
            let ch = tail[prev]
            if ch == "\n" || ch == "\r" {
                if foundNonWhitespace {
                    return tail[idx..<lineEnd].trimmingCharacters(in: .whitespaces)
                }
                lineEnd = prev
            } else if !ch.isWhitespace {
                foundNonWhitespace = true
            }
            idx = prev
        }
        if foundNonWhitespace {
            return tail[tail.startIndex..<lineEnd].trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    private var headlineText: String {
        if let latest = latestCall {
            let cleanName = ToolCallSummaryGroupView.cleanToolDisplayName(latest.name)
            if latest.isExecuting {
                return "正在调用 \(cleanName)"
            }
            if latest.error != nil {
                return "调用异常 · \(cleanName)"
            }
            if isStreamingReasoning {
                return "深度思考中"
            }
            if hasReasoning {
                return "已思考并调用 \(toolCalls.count) 次工具 · \(cleanName)"
            }
            if toolCalls.count == 1 {
                return "已调用 \(cleanName)"
            }
            return "已调用 \(toolCalls.count) 次工具 · \(cleanName)"
        }
        if isLiveGenerating && !hasTools && !hasReasoning {
            return "回复中"
        }
        return isStreamingReasoning ? "深度思考中" : "已深度思考"
    }

    private var hasExpandableContent: Bool {
        hasTools || hasReasoning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if hasExpandableContent {
                Button(action: onToggleExpanded) {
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

                    VStack(alignment: .leading, spacing: 10) {
                        if hasReasoning {
                            let displayReasoning = reasoningText.count > 12000
                                ? "...(仅显示末尾思考内容)\n" + String(reasoningText.suffix(12000))
                                : reasoningText
                            let maxWindowHeight = min(195, max(110, UIScreen.main.bounds.height * 0.24))
                            let attr = MarkdownRenderCache.shared.nsPlainText(
                                displayReasoning,
                                fontSize: 12.5,
                                weight: .regular,
                                lineSpacing: 3,
                                color: UIColor(theme.secondaryText)
                            )
                            let renderKey = "reason|\(theme.backgroundHex)|\(displayReasoning.utf8.count)|\(displayReasoning.hashValue)"

                            VStack(alignment: .leading, spacing: 4) {
                                if hasTools {
                                    Text("深度思考")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(theme.mutedText)
                                }

                                ScrollView(.vertical, showsIndicators: true) {
                                    SelectableRichTextView(
                                        attributedText: attr,
                                        renderKey: renderKey,
                                        accentColor: theme.accent,
                                        wrapsLines: true
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(height: maxWindowHeight)
                            }
                        }

                        if hasTools {
                            let firstDisplayedIndex = isShowingAllCalls ? 0 : max(0, toolCalls.count - 4)

                            VStack(alignment: .leading, spacing: 4) {
                                if hasReasoning {
                                    Text("工具调用 · \(toolCalls.count) 次")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(theme.mutedText)
                                }

                                if isShowingAllCalls && toolCalls.count > 4 {
                                    Button(action: onToggleShowAll) {
                                        Label("收起至最近 4 次工具调用", systemImage: "arrow.down")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(firstDisplayedIndex..<toolCalls.count, id: \.self) { index in
                                        ToolCallCardView(
                                            toolCall: toolCalls[index],
                                            theme: theme,
                                            stepNumber: index + 1,
                                            isExpanded: expandedCallIndices.contains(index),
                                            onToggleExpanded: { onToggleCall(index) }
                                        )
                                    }
                                }

                                if !isShowingAllCalls && firstDisplayedIndex > 0 {
                                    Button(action: onToggleShowAll) {
                                        Label("显示全部 \(toolCalls.count) 次工具调用", systemImage: "arrow.up")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.top, 2)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
                .transition(.identity)
            }
        }
        .frame(width: width, alignment: .leading)
        .animation(nil, value: isExpanded)
        .animation(nil, value: isShowingAllCalls)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if hasExpandableContent || isLiveGenerating {
                Image(systemName: statusIconName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(statusColor)
                    .frame(width: 14, height: 14)

                Text(headlineText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor((anyExecuting || isStreamingReasoning) ? theme.primaryText : theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !isExpanded && !hasTools && hasReasoning {
                    let preview = reasoningPreviewLine
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 11.5))
                            .foregroundColor(theme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                if hasTools {
                    Text("\(completedCount)/\(toolCalls.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(hasError ? .orange : theme.mutedText)
                        .fixedSize()
                        .layoutPriority(1)
                }

                if hasExpandableContent {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(theme.mutedText)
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
                    }

                    Text(ToolCallSummaryGroupView.cleanToolDisplayName(toolCall.name))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(theme.primaryText)
                        .lineLimit(1)

                    Text(statusLabel)
                        .font(.system(size: 10))
                        .foregroundColor(theme.secondaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(theme.mutedText)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 28)
                .padding(.vertical, 2)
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
                .padding(.leading, stepNumber == nil ? 0 : 15)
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
        if toolCall.isExecuting { return "正在执行 MCP 工具调用..." }
        if let err = toolCall.error { return "执行异常: \(err)" }
        return "调用成功"
    }
}
