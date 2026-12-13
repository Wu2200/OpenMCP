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

private struct ReasoningElapsedBadge: View {
    let startDate: Date
    let theme: AppThemePalette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.15)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            Text(ThinkingStatusView.formatElapsed(elapsed))
                .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(theme.secondaryText)
        }
    }
}

struct AssistantProcessFoldView: View, Equatable {
    let toolCalls: [ToolCallItem]
    let reasoningText: String
    let isStreamingReasoning: Bool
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
        return theme.accent
    }

    private var statusIconName: String {
        if hasError { return "exclamationmark.triangle.fill" }
        if hasTools && !hasReasoning { return "checkmark.circle.fill" }
        if hasReasoning && !hasTools { return "brain.head.profile" }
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
        return "正在深度思考..."
    }

    private var headlineText: String {
        if let latest = latestCall {
            let cleanName = ToolCallSummaryGroupView.cleanToolDisplayName(latest.name)
            if latest.isExecuting {
                return "正在调用: \(cleanName)"
            }
            if latest.error != nil {
                return "调用异常: \(cleanName)"
            }
            if isStreamingReasoning {
                return "深度思考中"
            }
            if hasReasoning {
                return "思考与工具 · \(cleanName)"
            }
            if toolCalls.count == 1 {
                return "已调用工具: \(cleanName)"
            }
            return "最新完成: \(cleanName)"
        }
        return isStreamingReasoning ? "深度思考中" : "已深度思考"
    }

    private var subtextLine: String {
        if let latest = latestCall {
            if latest.isExecuting {
                let base = "工具进度 \(completedCount)/\(toolCalls.count)"
                return hasReasoning ? "\(base) · 含深度思考" : "\(base) · 点击展开"
            }
            if let err = latest.error {
                return "异常: \(err)"
            }
            if isStreamingReasoning {
                return "已调用 \(toolCalls.count) 次工具 · \(reasoningPreviewLine)"
            }
            if hasReasoning {
                return "已深度思考 · 共调用 \(toolCalls.count) 次工具"
            }
            return "工具执行成功 · 共调用 \(toolCalls.count) 次"
        }
        return reasoningPreviewLine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggleExpanded) {
                HStack(spacing: 8) {
                    if anyExecuting {
                        ProgressView()
                            .scaleEffect(0.66)
                            .tint(theme.accent)
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: statusIconName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(statusColor)
                            .frame(width: 16, height: 16)
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(headlineText)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if isStreamingReasoning && !anyExecuting {
                                ReasoningElapsedBadge(startDate: startDate, theme: theme)
                            }
                        }

                        if !isExpanded {
                            Text(subtextLine)
                                .font(.system(size: 11))
                                .foregroundColor(theme.mutedText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 4)

                    if hasTools {
                        Text("\(completedCount)/\(toolCalls.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundColor(statusColor)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.mutedText)
                }
                .frame(minHeight: 32)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    if hasReasoning {
                        Rectangle()
                            .fill(theme.border.opacity(0.75))
                            .frame(height: 1)

                        let displayReasoning = reasoningText.count > 12000
                            ? "...(仅显示末尾思考内容)\n" + String(reasoningText.suffix(12000))
                            : reasoningText
                        let maxWindowHeight = min(210, max(120, UIScreen.main.bounds.height * 0.25))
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
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 7)
                            }

                            ScrollView(.vertical, showsIndicators: true) {
                                SelectableRichTextView(
                                    attributedText: attr,
                                    renderKey: renderKey,
                                    accentColor: theme.accent,
                                    wrapsLines: true
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, hasTools ? 4 : 8)
                            }
                            .frame(height: maxWindowHeight)
                        }
                    }

                    if hasTools {
                        Rectangle()
                            .fill(theme.border.opacity(0.75))
                            .frame(height: 1)

                        let firstDisplayedIndex = isShowingAllCalls ? 0 : max(0, toolCalls.count - 4)

                        VStack(alignment: .leading, spacing: 4) {
                            if hasReasoning {
                                Text("工具调用 · \(toolCalls.count) 次")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)
                            }

                            if isShowingAllCalls && toolCalls.count > 4 {
                                Button(action: onToggleShowAll) {
                                    Label("收起至最近 4 次工具调用", systemImage: "arrow.down")
                                        .font(.system(size: 10.5, weight: .semibold))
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
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(theme.accent)
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 2)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                }
                .transition(.identity)
            }
        }
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(theme.elevatedBackground.opacity(0.62))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
        .animation(nil, value: isExpanded)
        .animation(nil, value: isShowingAllCalls)
        .transaction { transaction in
            transaction.animation = nil
        }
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
