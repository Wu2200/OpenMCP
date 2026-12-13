import SwiftUI
import UIKit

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

struct ReasoningFoldCardView: View, Equatable {
    let reasoningText: String
    let isStreamingReasoning: Bool
    let startDate: Date
    let theme: AppThemePalette
    var width: CGFloat
    var isExpanded: Bool = false
    var onToggleExpanded: () -> Void = {}

    static func == (lhs: ReasoningFoldCardView, rhs: ReasoningFoldCardView) -> Bool {
        lhs.reasoningText == rhs.reasoningText &&
        lhs.isStreamingReasoning == rhs.isStreamingReasoning &&
        lhs.startDate == rhs.startDate &&
        lhs.theme == rhs.theme &&
        lhs.width == rhs.width &&
        lhs.isExpanded == rhs.isExpanded
    }

    private var previewLine: String {
        let tail = reasoningText.suffix(400)
        let trimmedTail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmedTail.isEmpty ? reasoningText.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedTail
        guard !source.isEmpty else { return "正在深度思考..." }
        let lines = source
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.last ?? "正在深度思考..."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggleExpanded) {
                HStack(spacing: 7) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.accent)

                    if isStreamingReasoning {
                        HStack(spacing: 5) {
                            Text("深度思考中")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                            ReasoningElapsedBadge(startDate: startDate, theme: theme)
                        }
                    } else {
                        Text("已深度思考")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(theme.secondaryText)
                    }

                    if !isExpanded {
                        Text(previewLine)
                            .font(.system(size: 11.5))
                            .foregroundColor(theme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(theme.mutedText)
                }
                .frame(minHeight: 20)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle()
                        .fill(theme.border.opacity(0.75))
                        .frame(height: 1)

                    let displayReasoning = reasoningText.count > 12000
                        ? "...(仅显示末尾思考内容)\n" + String(reasoningText.suffix(12000))
                        : reasoningText
                    let maxWindowHeight = min(250, max(150, UIScreen.main.bounds.height * 0.3))

                    ScrollView(.vertical, showsIndicators: true) {
                        Text(displayReasoning)
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.secondaryText)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                    .frame(height: maxWindowHeight)
                }
                .transition(.identity)
            }
        }
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.elevatedBackground.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
        .animation(nil, value: isExpanded)
        .transaction { transaction in
            transaction.animation = nil
        }
    }
}

private struct ActiveStreamingAssistantCardView: View {
    let turn: MessageDisplayTurn
    let theme: AppThemePalette
    let bubbleColumnWidth: CGFloat
    let innerContentWidth: CGFloat
    let statusText: String
    let thinkingStartTime: Date?
    let isSelected: Bool
    let foldState: TurnFoldState
    let onSelectToggle: (() -> Void)?
    let onDismissSelection: (() -> Void)?
    let onToggleReasoning: (() -> Void)?
    let onToggleToolGroup: (() -> Void)?
    let onToggleShowAllTools: (() -> Void)?
    let onToggleToolCall: ((Int) -> Void)?
    @ObservedObject var streamingState: StreamingTurnState

    private func mergedContent(activeId: String?, liveText: String) -> String {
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

    private func mergedReasoning(activeId: String?, liveReasoning: String) -> String {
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

    var body: some View {
        let activeId = streamingState.activeMessageId
        let currentText = mergedContent(activeId: activeId, liveText: streamingState.displayedText)
        let currentReasoning = mergedReasoning(activeId: activeId, liveReasoning: streamingState.displayedReasoning)
        let trimmedText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReasoning = currentReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPureThinking = trimmedText.isEmpty && trimmedReasoning.isEmpty && turn.toolCalls.isEmpty
        let isCurrentlyStreamingReasoning = streamingState.isStreamingReasoning || (trimmedText.isEmpty && !trimmedReasoning.isEmpty)

        if isPureThinking {
            HStack(spacing: 0) {
                ThinkingStatusView(
                    statusText: statusText,
                    startDate: thinkingStartTime ?? turn.createdAt,
                    theme: theme,
                    isPaused: false
                )
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(theme.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(isSelected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .onTapGesture {
                    onSelectToggle?()
                }

                Spacer(minLength: 16)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismissSelection?()
                    }
            }
            .frame(width: bubbleColumnWidth, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !turn.toolCalls.isEmpty {
                    ToolCallSummaryGroupView(
                        toolCalls: turn.toolCalls,
                        theme: theme,
                        isGroupExpanded: foldState.isToolGroupExpanded,
                        isShowingAllCalls: foldState.isShowingAllToolCalls,
                        expandedCallIndices: foldState.expandedToolCallIndices,
                        onToggleGroup: { onToggleToolGroup?() },
                        onToggleShowAll: { onToggleShowAllTools?() },
                        onToggleCall: { idx in onToggleToolCall?(idx) }
                    )
                    .equatable()
                    .frame(width: innerContentWidth, alignment: .leading)
                }

                if !trimmedReasoning.isEmpty {
                    ReasoningFoldCardView(
                        reasoningText: currentReasoning,
                        isStreamingReasoning: isCurrentlyStreamingReasoning,
                        startDate: thinkingStartTime ?? turn.createdAt,
                        theme: theme,
                        width: innerContentWidth,
                        isExpanded: foldState.isReasoningExpanded,
                        onToggleExpanded: { onToggleReasoning?() }
                    )
                    .equatable()
                }

                if !trimmedText.isEmpty {
                    MarkdownDocumentView(
                        content: currentText,
                        theme: theme,
                        contentWidth: innerContentWidth,
                        isStreaming: true
                    )
                    .frame(width: innerContentWidth, alignment: .leading)
                } else if trimmedReasoning.isEmpty {
                    let anyExecuting = turn.toolCalls.contains(where: { $0.isExecuting })
                    if !anyExecuting {
                        ThinkingStatusView(
                            statusText: statusText,
                            startDate: thinkingStartTime ?? turn.createdAt,
                            theme: theme,
                            isPaused: false
                        )
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: bubbleColumnWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(theme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(isSelected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .onTapGesture {
                onSelectToggle?()
            }
        }
    }
}

struct MessageBubbleView: View {
    let turn: MessageDisplayTurn
    let theme: AppThemePalette
    var availableWidth: CGFloat = UIScreen.main.bounds.width - 20
    var modelName: String = "Assistant"
    var isGenerating: Bool = false
    var isActiveGeneratingTurn: Bool = false
    var statusText: String = ""
    var thinkingStartTime: Date? = nil
    var streamingState: StreamingTurnState
    var isSelected: Bool = false
    var foldState: TurnFoldState = TurnFoldState()
    var onSelectToggle: (() -> Void)? = nil
    var onEditBegin: (() -> Void)? = nil
    var onEditEnd: (() -> Void)? = nil
    var onDismissSelection: (() -> Void)? = nil
    var onEditSave: ((String) -> Void)? = nil
    var onEditAndResend: ((String) -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onToggleReasoning: (() -> Void)? = nil
    var onToggleToolGroup: (() -> Void)? = nil
    var onToggleShowAllTools: (() -> Void)? = nil
    var onToggleToolCall: ((Int) -> Void)? = nil

    @Environment(\.chatCellLayoutInvalidator) private var invalidateCellLayout
    @Environment(\.chatAttachmentPreviewer) private var previewAttachment
    @State private var isCopied: Bool = false
    @State private var isEditing: Bool = false
    @State private var draftText: String = ""
    @FocusState private var isEditFieldFocused: Bool

    private var bubbleColumnWidth: CGFloat {
        max(220, availableWidth - 30)
    }

    private var editableRawText: String {
        if !turn.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return turn.content
        }
        if let longAtt = turn.attachments.first(where: { $0.kind == .longText }),
           let text = longAtt.textContent {
            return text
        }
        return turn.content
    }

    var body: some View {
        Group {
            if turn.role == .user {
                userTurnView
            } else {
                assistantTurnView
            }
        }
        .frame(width: availableWidth)
        .onChange(of: turn.id) { _ in
            isCopied = false
            isEditing = false
            draftText = ""
            isEditFieldFocused = false
        }
    }

    private var userTurnView: some View {
        let imageAtts = turn.attachments.filter { $0.kind == .image }
        let fileAtts = turn.attachments.filter { $0.kind != .image }
        let trimmed = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let autoPackagedLongText: ChatAttachment? = (!trimmed.isEmpty && ChatAttachment.shouldPackageAsLongText(trimmed))
            ? ChatAttachment.makeLongTextAttachment(from: trimmed)
            : nil

        return HStack(alignment: .top, spacing: 6) {
            Spacer(minLength: 24)
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismissSelection?()
                }

            if isEditing {
                editEditorBox(allowResend: true)
                    .frame(width: bubbleColumnWidth)
                    .transition(.identity)
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    if !imageAtts.isEmpty {
                        AttachmentImageGridView(
                            attachments: imageAtts,
                            theme: theme,
                            isSelected: isSelected,
                            onCardTap: {
                                onSelectToggle?()
                            },
                            onSelectImage: { img in
                                previewAttachment(img)
                            }
                        )
                    }

                    ForEach(fileAtts) { fileAtt in
                        AttachmentFileCardView(
                            attachment: fileAtt,
                            theme: theme,
                            isSelected: isSelected,
                            onCardTap: {
                                onSelectToggle?()
                            },
                            onPreviewTap: {
                                previewAttachment(fileAtt)
                            }
                        )
                    }

                    if let packaged = autoPackagedLongText {
                        AttachmentFileCardView(
                            attachment: packaged,
                            theme: theme,
                            isSelected: isSelected,
                            onCardTap: {
                                onSelectToggle?()
                            },
                            onPreviewTap: {
                                previewAttachment(packaged)
                            }
                        )
                    } else if !trimmed.isEmpty {
                        Text(turn.content)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundColor(theme.primaryText)
                            .lineSpacing(3.5)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(theme.userMessageBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .stroke(isSelected ? theme.accent.opacity(0.55) : theme.accent.opacity(0.18), lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .onTapGesture {
                                onSelectToggle?()
                            }
                    }

                    if isSelected {
                        floatingActionPill
                            .transition(.identity)
                    }
                }
                .frame(maxWidth: bubbleColumnWidth, alignment: .trailing)
                .animation(nil, value: isSelected)
            }

            compactAvatar(isUser: true)
                .onTapGesture {
                    onSelectToggle?()
                }
        }
        .frame(width: availableWidth, alignment: .trailing)
        .animation(nil, value: isEditing)
    }

    private var assistantTurnView: some View {
        let innerContentWidth = max(180, bubbleColumnWidth - 24)
        let staticText = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let staticReasoning = turn.reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .top, spacing: 6) {
            compactAvatar(isUser: false)
                .onTapGesture {
                    onSelectToggle?()
                }

            VStack(alignment: .leading, spacing: 6) {
                if isEditing {
                    editEditorBox(allowResend: false)
                        .frame(width: bubbleColumnWidth)
                        .transition(.identity)
                } else {
                    if isActiveGeneratingTurn {
                        ActiveStreamingAssistantCardView(
                            turn: turn,
                            theme: theme,
                            bubbleColumnWidth: bubbleColumnWidth,
                            innerContentWidth: innerContentWidth,
                            statusText: statusText,
                            thinkingStartTime: thinkingStartTime,
                            isSelected: isSelected,
                            foldState: foldState,
                            onSelectToggle: onSelectToggle,
                            onDismissSelection: onDismissSelection,
                            onToggleReasoning: onToggleReasoning,
                            onToggleToolGroup: onToggleToolGroup,
                            onToggleShowAllTools: onToggleShowAllTools,
                            onToggleToolCall: onToggleToolCall,
                            streamingState: streamingState
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            if !turn.toolCalls.isEmpty {
                                ToolCallSummaryGroupView(
                                    toolCalls: turn.toolCalls,
                                    theme: theme,
                                    isGroupExpanded: foldState.isToolGroupExpanded,
                                    isShowingAllCalls: foldState.isShowingAllToolCalls,
                                    expandedCallIndices: foldState.expandedToolCallIndices,
                                    onToggleGroup: { onToggleToolGroup?() },
                                    onToggleShowAll: { onToggleShowAllTools?() },
                                    onToggleCall: { idx in onToggleToolCall?(idx) }
                                )
                                .equatable()
                                .frame(width: innerContentWidth, alignment: .leading)
                            }

                            if !staticReasoning.isEmpty {
                                ReasoningFoldCardView(
                                    reasoningText: turn.reasoningContent,
                                    isStreamingReasoning: false,
                                    startDate: turn.createdAt,
                                    theme: theme,
                                    width: innerContentWidth,
                                    isExpanded: foldState.isReasoningExpanded,
                                    onToggleExpanded: { onToggleReasoning?() }
                                )
                                .equatable()
                            }

                            if !staticText.isEmpty {
                                MarkdownDocumentView(
                                    content: turn.content,
                                    theme: theme,
                                    contentWidth: innerContentWidth,
                                    isStreaming: false
                                )
                                .frame(width: innerContentWidth, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(width: bubbleColumnWidth, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(theme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(isSelected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .onTapGesture {
                            onSelectToggle?()
                        }
                    }

                    if isSelected {
                        floatingActionPill
                            .transition(.identity)
                    }
                }
            }
            .frame(width: bubbleColumnWidth, alignment: .leading)
            .animation(nil, value: isSelected)
            .animation(nil, value: isEditing)
        }
        .frame(width: availableWidth, alignment: .leading)
    }

    private func compactAvatar(isUser: Bool) -> some View {
        ZStack {
            Circle()
                .fill(isUser ? theme.accent : theme.accent.opacity(0.14))
                .frame(width: 24, height: 24)

            Image(systemName: isUser ? "person.fill" : "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isUser ? .white : theme.accent)
        }
        .padding(.top, 2)
        .contentShape(Circle())
    }

    private var floatingActionPill: some View {
        let copyTarget = editableRawText

        return HStack(spacing: 2) {
            Button {
                guard !isGenerating else { return }
                onRetry?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text("重试")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(isGenerating ? theme.mutedText : theme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isGenerating)

            Rectangle()
                .fill(theme.border)
                .frame(width: 1, height: 12)

            Button {
                guard !isGenerating else { return }
                draftText = editableRawText
                isEditing = true
                invalidateCellLayout()
                onEditBegin?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard isEditing else { return }
                    isEditFieldFocused = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                    Text("编辑")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(isGenerating ? theme.mutedText : theme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isGenerating)

            if !copyTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Rectangle()
                    .fill(theme.border)
                    .frame(width: 1, height: 12)

                Button {
                    UIPasteboard.general.string = copyTarget
                    withAnimation { isCopied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation { isCopied = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(isCopied ? "已复制" : "复制")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundColor(isCopied ? theme.accent : theme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Rectangle()
                .fill(theme.border)
                .frame(width: 1, height: 12)

            Button {
                guard !isGenerating else { return }
                onDelete?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                    Text("删除")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(isGenerating ? theme.mutedText : Color.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isGenerating)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .fixedSize()
        .background(theme.cardBackground)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(theme.border, lineWidth: 1)
        )
        .compositingGroup()
        .shadow(color: Color.black.opacity(theme.isDark ? 0.22 : 0.05), radius: 5, x: 0, y: 2)
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private func editEditorBox(allowResend: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("修改消息内容...", text: $draftText, axis: .vertical)
                .lineLimit(2...12)
                .focused($isEditFieldFocused)
                .font(.system(size: 15))
                .foregroundColor(theme.primaryText)
                .padding(12)
                .background(theme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(theme.accent.opacity(0.45), lineWidth: 1)
                )
                .onChange(of: draftText) { _ in
                    invalidateCellLayout()
                }

            HStack(spacing: 8) {
                Button {
                    isEditFieldFocused = false
                    isEditing = false
                    invalidateCellLayout()
                    onEditEnd?()
                } label: {
                    Text("取消")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.cardBackground)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    isEditFieldFocused = false
                    isEditing = false
                    invalidateCellLayout()
                    onEditEnd?()
                    onEditSave?(trimmed)
                } label: {
                    Text("仅保存")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.accent.opacity(0.14))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                if allowResend {
                    Button {
                        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        isEditFieldFocused = false
                        isEditing = false
                        invalidateCellLayout()
                        onEditEnd?()
                        onEditAndResend?(trimmed)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 10.5))
                            Text("保存并重发")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct CodeBlockCard: View {
    let language: String
    let code: String
    let theme: AppThemePalette
    var cardWidth: CGFloat? = nil
    var isStreaming: Bool = false
    @Environment(\.chatAttachmentPreviewer) private var previewAttachment
    @State private var copied: Bool = false

    private let previewLineThreshold = 8

    private var totalLines: Int {
        var count = 1
        for byte in code.utf8 where byte == 0x0A {
            count += 1
        }
        return count
    }

    private var isCollapsible: Bool {
        totalLines > previewLineThreshold || code.count > 360
    }

    private var displayedCode: String {
        if !isCollapsible {
            return code
        }
        if isStreaming {
            return Self.extractLastLinesStable(from: code, exactLines: previewLineThreshold, maxChars: 1400)
        }
        return Self.extractFirstLines(from: code, maxLines: previewLineThreshold, maxChars: 1400)
    }

    private static func extractFirstLines(from text: String, maxLines: Int, maxChars: Int) -> String {
        guard !text.isEmpty, maxLines > 0 else { return "" }
        var idx = text.startIndex
        let end = text.endIndex
        var lines = 1
        var chars = 0

        while idx < end {
            if text[idx] == "\n" {
                if lines >= maxLines {
                    break
                }
                lines += 1
            }
            idx = text.index(after: idx)
            chars += 1
            if chars >= maxChars {
                break
            }
        }
        return String(text[..<idx])
    }

    private static func extractLastLinesStable(from text: String, exactLines: Int, maxChars: Int) -> String {
        guard !text.isEmpty, exactLines > 0 else { return "" }
        var idx = text.endIndex
        let start = text.startIndex
        var newlinesFound = 0
        var chars = 0

        while idx > start {
            let prev = text.index(before: idx)
            if text[prev] == "\n" {
                newlinesFound += 1
                if newlinesFound >= exactLines {
                    idx = text.index(after: prev)
                    break
                }
            }
            idx = prev
            chars += 1
            if chars >= maxChars {
                break
            }
        }

        let rawSlice = String(text[idx...])
        var lines = rawSlice.components(separatedBy: "\n")
        if lines.count > exactLines {
            lines = Array(lines.suffix(exactLines))
        }
        let cleaned = lines.map { line -> String in
            line.isEmpty ? " " : (line.count > 160 ? String(line.prefix(160)) : line)
        }
        if cleaned.count < exactLines {
            let pad = Array(repeating: " ", count: exactLines - cleaned.count)
            return (pad + cleaned).joined(separator: "\n")
        }
        return cleaned.joined(separator: "\n")
    }

    var body: some View {
        let isStreamingCollapsedWindow = isStreaming && isCollapsible

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Text(language.lowercased())
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(isStreamingCollapsedWindow ? "实时跟随 · \(totalLines) 行" : "\(totalLines) 行")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(isStreaming ? theme.accent : theme.mutedText)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(isStreaming ? theme.accent.opacity(0.12) : theme.cardBackground.opacity(0.7))
                        .clipShape(Capsule())
                        .layoutPriority(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    if isCollapsible {
                        Button {
                            previewAttachment(
                                ChatAttachment(
                                    kind: .file,
                                    fileName: "code.\(language.isEmpty ? "txt" : language.lowercased())",
                                    mimeType: "text/plain",
                                    fileSize: code.utf8.count,
                                    textContent: code
                                )
                            )
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("全文")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundColor(theme.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        UIPasteboard.general.string = code
                        withAnimation { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            withAnimation { copied = false }
                        }
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(copied ? "已复制" : "复制")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(copied ? theme.accent : theme.secondaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .layoutPriority(2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.elevatedBackground)

            Rectangle()
                .fill(theme.border)
                .frame(height: 1)

            ZStack(alignment: .bottom) {
                if isStreaming {
                    Text(displayedCode)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundColor(theme.primaryText)
                        .lineSpacing(3)
                        .lineLimit(isStreamingCollapsedWindow ? previewLineThreshold : nil)
                        .truncationMode(.tail)
                        .padding(10)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: isStreamingCollapsedWindow ? 164 : nil,
                            maxHeight: isStreamingCollapsedWindow ? 164 : nil,
                            alignment: .topLeading
                        )
                        .clipped()
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(displayedCode)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundColor(theme.primaryText)
                            .lineSpacing(3)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isCollapsible && !isStreaming {
                    LinearGradient(
                        stops: [
                            .init(color: theme.cardBackground.opacity(0), location: 0),
                            .init(color: theme.cardBackground.opacity(0.92), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 24)
                    .allowsHitTesting(false)
                }
            }

            if isCollapsible {
                Rectangle()
                    .fill(theme.border)
                    .frame(height: 1)

                Button {
                    previewAttachment(
                        ChatAttachment(
                            kind: .file,
                            fileName: "code.\(language.isEmpty ? "txt" : language.lowercased())",
                            mimeType: "text/plain",
                            fileSize: code.utf8.count,
                            textContent: code
                        )
                    )
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("查看全部 \(totalLines.formatted()) 行完整代码")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(theme.elevatedBackground.opacity(0.65))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: cardWidth)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }
}
