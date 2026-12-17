import SwiftUI
import UIKit

private struct FlatActionButtonStyle: ButtonStyle {
    let highlightColor: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? highlightColor.opacity(0.14) : Color.clear)
            )
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.55 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct TurnActionButtonsView: View, Equatable {
    let turnId: String
    let copyText: String
    let theme: AppThemePalette
    let isGenerating: Bool
    let onRetry: () -> Void
    let onEdit: () -> Void
    let onFork: () -> Void
    let onDelete: () -> Void

    @State private var isCopied: Bool = false

    static func == (lhs: TurnActionButtonsView, rhs: TurnActionButtonsView) -> Bool {
        lhs.turnId == rhs.turnId &&
        lhs.copyText == rhs.copyText &&
        lhs.theme == rhs.theme &&
        lhs.isGenerating == rhs.isGenerating
    }

    private var hasCopyTarget: Bool {
        !copyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func triggerHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    var body: some View {
        HStack(spacing: 2) {
            if hasCopyTarget {
                Button {
                    triggerHaptic()
                    UIPasteboard.general.string = copyText
                    isCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        isCopied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12.5, weight: .medium))
                        if isCopied {
                            Text("已复制")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .foregroundColor(isCopied ? theme.accent : theme.secondaryText.opacity(0.82))
                    .padding(.horizontal, isCopied ? 6 : 0)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FlatActionButtonStyle(highlightColor: theme.accent))
                .accessibilityLabel(isCopied ? "已复制" : "复制")
            }

            actionIconButton(
                systemName: "arrow.clockwise",
                accessibilityLabel: "重试",
                tint: isGenerating ? theme.mutedText.opacity(0.42) : theme.secondaryText.opacity(0.82),
                highlightColor: theme.accent,
                isDisabled: isGenerating
            ) {
                triggerHaptic()
                onRetry()
            }

            actionIconButton(
                systemName: "square.and.pencil",
                accessibilityLabel: "编辑",
                tint: isGenerating ? theme.mutedText.opacity(0.42) : theme.secondaryText.opacity(0.82),
                highlightColor: theme.accent,
                isDisabled: isGenerating
            ) {
                triggerHaptic()
                onEdit()
            }

            actionIconButton(
                systemName: "arrow.triangle.branch",
                accessibilityLabel: "从此处分叉新对话",
                tint: isGenerating ? theme.mutedText.opacity(0.42) : theme.secondaryText.opacity(0.82),
                highlightColor: theme.accent,
                isDisabled: isGenerating
            ) {
                triggerHaptic()
                onFork()
            }

            actionIconButton(
                systemName: "trash",
                accessibilityLabel: "删除",
                tint: isGenerating ? theme.mutedText.opacity(0.42) : theme.secondaryText.opacity(0.68),
                highlightColor: Color.red,
                isDisabled: isGenerating
            ) {
                triggerHaptic()
                onDelete()
            }
        }
        .frame(height: 28)
        .onChange(of: turnId) { _ in
            isCopied = false
        }
    }

    @ViewBuilder
    private func actionIconButton(
        systemName: String,
        accessibilityLabel: String,
        tint: Color,
        highlightColor: Color,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(FlatActionButtonStyle(highlightColor: highlightColor))
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ActiveStreamingAssistantView: View {
    let turn: MessageDisplayTurn
    let theme: AppThemePalette
    let availableWidth: CGFloat
    let innerContentWidth: CGFloat
    let statusText: String
    let thinkingStartTime: Date?
    let foldState: TurnFoldState
    let onToggleProcess: () -> Void
    let onDismissLivePreview: () -> Void
    let onToggleShowAllTools: () -> Void
    let onToggleToolCall: (Int) -> Void
    let onToggleReasoning: (String) -> Void
    let onInspectLiveToolCall: (Int) -> Void
    let onInspectLiveReasoning: (String) -> Void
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

    private func liveSteps(activeId: String?, liveReasoning: String, liveReasoningDuration: TimeInterval?) -> [AssistantTurnStep] {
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

    var body: some View {
        let activeId = streamingState.activeMessageId
        let currentText = mergedContent(activeId: activeId, liveText: streamingState.displayedText)
        let currentReasoning = mergedReasoning(activeId: activeId, liveReasoning: streamingState.displayedReasoning)
        let currentSteps = liveSteps(
            activeId: activeId,
            liveReasoning: streamingState.displayedReasoning,
            liveReasoningDuration: streamingState.currentStepReasoningDuration
        )
        let trimmedText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReasoning = currentReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNonPlanTools = turn.toolCalls.contains { !TaskPlanTools.isTaskPlanTool($0.name) }
        let hasProcess = hasNonPlanTools || !trimmedReasoning.isEmpty
        let isPureThinking = trimmedText.isEmpty && !hasProcess
        let isCurrentlyStreamingReasoning = streamingState.isStreamingReasoning || (trimmedText.isEmpty && !trimmedReasoning.isEmpty)

        if isPureThinking {
            ThinkingStatusView(
                statusText: statusText,
                startDate: thinkingStartTime ?? turn.createdAt,
                theme: theme,
                width: innerContentWidth,
                isPaused: false
            )
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(width: availableWidth, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                AssistantProcessFoldView(
                    toolCalls: turn.toolCalls,
                    reasoningText: currentReasoning,
                    steps: currentSteps,
                    isStreamingReasoning: isCurrentlyStreamingReasoning,
                    liveReasoningStartDate: isCurrentlyStreamingReasoning ? streamingState.activeReasoningStartTime : nil,
                    isLiveGenerating: true,
                    liveStatusText: statusText,
                    hasBodyText: !trimmedText.isEmpty,
                    totalDurationSeconds: nil,
                    startDate: thinkingStartTime ?? turn.createdAt,
                    theme: theme,
                    width: innerContentWidth,
                    isExpanded: foldState.isProcessExpanded,
                    isLivePreviewDismissed: foldState.isLivePreviewDismissed,
                    isShowingAllCalls: foldState.isShowingAllToolCalls,
                    expandedCallIndices: foldState.expandedToolCallIndices,
                    expandedReasoningIds: foldState.expandedReasoningIds,
                    onToggleExpanded: onToggleProcess,
                    onDismissLivePreview: onDismissLivePreview,
                    onToggleShowAll: onToggleShowAllTools,
                    onToggleCall: onToggleToolCall,
                    onToggleReasoning: onToggleReasoning,
                    onInspectToolCall: onInspectLiveToolCall,
                    onInspectReasoning: onInspectLiveReasoning
                )
                .equatable()

                if !trimmedText.isEmpty {
                    MarkdownDocumentView(
                        content: currentText,
                        theme: theme,
                        contentWidth: innerContentWidth,
                        isStreaming: true
                    )
                    .frame(width: innerContentWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(width: availableWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct TurnEditEditorView: View {
    let initialText: String
    let allowResend: Bool
    let theme: AppThemePalette
    let onCancel: () -> Void
    let onSave: (String) -> Void
    let onSaveAndResend: (String) -> Void

    @Environment(\.chatCellLayoutInvalidator) private var invalidateCellLayout
    @State private var draftText: String
    @FocusState private var isEditFieldFocused: Bool

    init(
        initialText: String,
        allowResend: Bool,
        theme: AppThemePalette,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) -> Void,
        onSaveAndResend: @escaping (String) -> Void
    ) {
        self.initialText = initialText
        self.allowResend = allowResend
        self.theme = theme
        self.onCancel = onCancel
        self.onSave = onSave
        self.onSaveAndResend = onSaveAndResend
        self._draftText = State(initialValue: initialText)
    }

    var body: some View {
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
                    invalidateCellLayout()
                    onCancel()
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
                    invalidateCellLayout()
                    onSave(trimmed)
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
                        invalidateCellLayout()
                        onSaveAndResend(trimmed)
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
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                isEditFieldFocused = true
            }
        }
    }
}

struct UserMessageRowView: View {
    let turn: MessageDisplayTurn
    let theme: AppThemePalette
    let availableWidth: CGFloat
    let isEditing: Bool
    let isGenerating: Bool
    let onEditBegin: () -> Void
    let onEditEnd: () -> Void
    let onEditSave: (String) -> Void
    let onEditAndResend: (String) -> Void
    let onRetry: () -> Void
    let onFork: () -> Void
    let onDelete: () -> Void

    @Environment(\.chatAttachmentPreviewer) private var previewAttachment

    private var userBubbleMaxWidth: CGFloat {
        min(availableWidth - 40, max(220, availableWidth * 0.84))
    }

    private var editableRawText: String {
        MessageBubbleView.editableRawText(for: turn)
    }

    var body: some View {
        let imageAtts = turn.attachments.filter { $0.kind == .image }
        let fileAtts = turn.attachments.filter { $0.kind != .image }
        let trimmed = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let autoPackagedLongText: ChatAttachment? = (!trimmed.isEmpty && ChatAttachment.shouldPackageAsLongText(trimmed))
            ? ChatAttachment.makeLongTextAttachment(from: trimmed)
            : nil

        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 40)

            if isEditing {
                TurnEditEditorView(
                    initialText: editableRawText,
                    allowResend: true,
                    theme: theme,
                    onCancel: onEditEnd,
                    onSave: onEditSave,
                    onSaveAndResend: onEditAndResend
                )
                .frame(width: userBubbleMaxWidth)
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    if !imageAtts.isEmpty {
                        AttachmentImageGridView(
                            attachments: imageAtts,
                            theme: theme,
                            isSelected: false,
                            onCardTap: {},
                            onSelectImage: { img in
                                previewAttachment(img)
                            }
                        )
                    }

                    ForEach(fileAtts) { fileAtt in
                        AttachmentFileCardView(
                            attachment: fileAtt,
                            theme: theme,
                            isSelected: false,
                            onCardTap: {
                                previewAttachment(fileAtt)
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
                            isSelected: false,
                            onCardTap: {
                                previewAttachment(packaged)
                            },
                            onPreviewTap: {
                                previewAttachment(packaged)
                            }
                        )
                    } else if !trimmed.isEmpty {
                        let userAttr = MarkdownRenderCache.shared.nsPlainText(
                            turn.content,
                            fontSize: 15,
                            weight: .regular,
                            lineSpacing: 3.5,
                            color: UIColor(theme.primaryText)
                        )
                        let userKey = "usr|\(theme.backgroundHex)|\(turn.id)|\(turn.content.utf8.count)|\(turn.content.hashValue)"
                        SelectableRichTextView(
                            attributedText: userAttr,
                            renderKey: userKey,
                            accentColor: theme.accent,
                            wrapsLines: true,
                            maxLayoutWidth: max(80, userBubbleMaxWidth - 24)
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(theme.userMessageBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(theme.accent.opacity(0.18), lineWidth: 1)
                        )
                    }

                    TurnActionButtonsView(
                        turnId: turn.id,
                        copyText: editableRawText,
                        theme: theme,
                        isGenerating: isGenerating,
                        onRetry: onRetry,
                        onEdit: onEditBegin,
                        onFork: onFork,
                        onDelete: onDelete
                    )
                    .equatable()
                }
                .frame(maxWidth: userBubbleMaxWidth, alignment: .trailing)
            }
        }
        .frame(width: availableWidth, alignment: .trailing)
    }
}

enum MessageBubbleView {
    static func editableRawText(for turn: MessageDisplayTurn) -> String {
        if !turn.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return turn.content
        }
        if let longAtt = turn.attachments.first(where: { $0.kind == .longText }),
           let text = longAtt.textContent {
            return text
        }
        return turn.content
    }
}

struct CodeBlockCard: View {
    let language: String
    let code: String
    let theme: AppThemePalette
    var cardWidth: CGFloat? = nil
    var isStreaming: Bool = false
    @Environment(\.chatAttachmentPreviewer) private var previewAttachment
    @Environment(\.chatConversationId) private var conversationId
    @State private var copied: Bool = false
    @State private var savedToWorkspace: Bool = false
    @State private var showingSaveAlert: Bool = false
    @State private var saveFileName: String = ""
    @State private var pendingOverwritePath: String? = nil
    @State private var saveErrorMessage: String? = nil

    private let previewLineThreshold = 8

    private var defaultSuggestedFileName: String {
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext: String
        switch lang {
        case "python", "py": ext = "py"
        case "bash", "sh", "zsh", "shell": ext = "sh"
        case "javascript", "js": ext = "js"
        case "typescript", "ts": ext = "ts"
        case "swift": ext = "swift"
        case "go", "golang": ext = "go"
        case "rust", "rs": ext = "rs"
        case "json": ext = "json"
        case "yaml", "yml": ext = "yml"
        case "html": ext = "html"
        case "css": ext = "css"
        case "sql": ext = "sql"
        case "markdown", "md": ext = "md"
        case "", "code": ext = "txt"
        default: ext = lang
        }
        return LocalWorkspaceManager.shared.uniqueSuggestedPath(preferredName: "script.\(ext)", conversationId: conversationId)
    }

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
                        saveFileName = defaultSuggestedFileName
                        showingSaveAlert = true
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: savedToWorkspace ? "checkmark" : "square.and.arrow.down")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(savedToWorkspace ? "已保存" : "保存")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(savedToWorkspace ? theme.accent : theme.secondaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIPasteboard.general.string = code
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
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
                    let snippet = displayedCode
                    let attr = MarkdownRenderCache.shared.nsPlainText(
                        snippet,
                        fontSize: 12.5,
                        weight: .regular,
                        lineSpacing: 3,
                        color: UIColor(theme.primaryText),
                        isMonospaced: true
                    )
                    let codeKey = "code|\(theme.backgroundHex)|\(snippet.utf8.count)|\(snippet.hashValue)"
                    ScrollView(.horizontal, showsIndicators: true) {
                        SelectableRichTextView(
                            attributedText: attr,
                            renderKey: codeKey,
                            accentColor: theme.accent,
                            wrapsLines: false
                        )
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
        .alert("保存到本地文件", isPresented: $showingSaveAlert) {
            TextField("例如 script.py", text: $saveFileName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let target = saveFileName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else { return }
                do {
                    let normalized = try LocalWorkspaceManager.shared.normalizeRelativePath(target)
                    if LocalWorkspaceManager.shared.item(for: normalized, conversationId: conversationId) != nil {
                        pendingOverwritePath = normalized
                        return
                    }
                    try LocalWorkspaceManager.shared.saveFile(
                        relativePath: normalized,
                        content: code,
                        conversationId: conversationId
                    )
                    markSavedToWorkspace()
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("输入保存路径或文件名，后续可直接原地修改")
        }
        .alert("确认覆盖已有文件？", isPresented: Binding(
            get: { pendingOverwritePath != nil },
            set: { if !$0 { pendingOverwritePath = nil } }
        )) {
            Button("取消", role: .cancel) {
                pendingOverwritePath = nil
            }
            Button("覆盖", role: .destructive) {
                guard let target = pendingOverwritePath else { return }
                pendingOverwritePath = nil
                do {
                    try LocalWorkspaceManager.shared.saveFile(
                        relativePath: target,
                        content: code,
                        conversationId: conversationId
                    )
                    markSavedToWorkspace()
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("工作区中已存在「\(pendingOverwritePath ?? "")」，是否确认用当前代码块覆盖原文件？")
        }
        .alert("保存失败", isPresented: Binding(
            get: { saveErrorMessage != nil },
            set: { if !$0 { saveErrorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                saveErrorMessage = nil
            }
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    private func markSavedToWorkspace() {
        savedToWorkspace = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            savedToWorkspace = false
        }
    }
}
