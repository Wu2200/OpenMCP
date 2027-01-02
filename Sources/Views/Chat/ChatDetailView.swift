import Combine
import SwiftUI
import UIKit

struct ChatLayoutProbe: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        content
    }
}

struct ChatLayoutInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: String
    let theme: AppThemePalette
    @State private var isCopied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("报告包含当前可见消息行的真实位置与尺寸，不包含消息正文、工具参数、工具结果或密钥。")
                    .font(.system(size: 12))
                    .foregroundColor(theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ScrollView {
                    Text(report)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(theme.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(theme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border, lineWidth: 1))

                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = report
                        isCopied = true
                    } label: {
                        Label(isCopied ? "已复制" : "复制报告", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)

                    ShareLink(item: report) {
                        Label("分享报告", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(theme.accent)
                }
            }
            .padding(16)
            .background(theme.background)
            .navigationTitle("对话布局检查器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

@MainActor
private final class ChatScrollFollowState: ObservableObject {
    @Published var isAutoFollowing: Bool = false
}

private struct ScrollToBottomFloatingButton: View {
    @ObservedObject var followState: ChatScrollFollowState
    let theme: AppThemePalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(followState.isAutoFollowing ? theme.primaryText : theme.accent)
                .frame(width: 32, height: 32)
                .background(theme.cardBackground)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(followState.isAutoFollowing ? theme.border : theme.accent.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(theme.isDark ? 0.28 : 0.08), radius: 5, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private final class ChatWorkspaceObserver: ObservableObject {
    @Published private(set) var settings: OpenAISettings
    @Published private(set) var servers: [MCPServer]

    private var cancellables: Set<AnyCancellable> = []

    init() {
        let store = DataStorage.shared
        self.settings = store.settings
        self.servers = store.servers

        store.$settings
            .dropFirst()
            .sink { [weak self] newSettings in
                guard let self, self.settings != newSettings else { return }
                self.settings = newSettings
            }
            .store(in: &cancellables)

        store.$servers
            .dropFirst()
            .sink { [weak self] newServers in
                guard let self, self.servers != newServers else { return }
                self.servers = newServers
            }
            .store(in: &cancellables)
    }
}

@MainActor
private final class ChatComposerState: ObservableObject {
    @Published var text: String = ""
}

private struct ChatLoadingSkeletonView: View {
    let theme: AppThemePalette
    @State private var shimmerPhase: CGFloat = -1.1

    var body: some View {
        GeometryReader { geo in
            let w = max(280, geo.size.width)
            let baseFill = theme.isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.055)
            let userFill = theme.accent.opacity(theme.isDark ? 0.16 : 0.10)
            let shimmerHighlight = theme.isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.5)

            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 20) {
                    skeletonUserBubble(width: min(210, w * 0.56), height: 42, fill: userFill)
                    skeletonAssistantBlock(width: w - 28, lineWidths: [0.92, 0.84, 0.62], fill: baseFill)
                    skeletonUserBubble(width: min(170, w * 0.44), height: 38, fill: userFill)
                    skeletonAssistantBlock(width: w - 28, lineWidths: [0.88, 0.96, 0.78, 0.45], fill: baseFill)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 18)
                .overlay(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: shimmerHighlight, location: 0.5),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: w * 0.62)
                    .offset(x: shimmerPhase * w)
                    .allowsHitTesting(false)
                )
                .clipped()

                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.accent)
                    Text("正在准备对话…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.cardBackground.opacity(0.92))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(theme.border, lineWidth: 1)
                )
                .padding(.bottom, 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                shimmerPhase = -0.8
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    shimmerPhase = 0.85
                }
            }
        }
    }

    private func skeletonUserBubble(width: CGFloat, height: CGFloat, fill: Color) -> some View {
        HStack {
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(fill)
                .frame(width: width, height: height)
        }
    }

    private func skeletonAssistantBlock(width: CGFloat, lineWidths: [CGFloat], fill: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lineWidths.enumerated()), id: \.offset) { idx, ratio in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fill)
                    .frame(width: max(80, width * ratio), height: idx == 0 ? 15 : 13)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatDetailView: View {
    let conversationId: String
    @ObservedObject private var coordinator: AgentCoordinator
    @StateObject private var turnProjection: ChatTurnProjectionStore
    @StateObject private var workspace = ChatWorkspaceObserver()

    @State private var composerState = ChatComposerState()
    @State private var pendingAttachments: [ChatAttachment] = []
    @State private var showingToolsSheet: Bool = false
    @State private var showingWorkspaceSheet: Bool = false
    @State private var openingWorkspaceFile: WorkspaceFileItem? = nil
    @State private var missingWorkspaceFilePath: String? = nil
    @State private var showingLogViewerSheet: Bool = false
    @State private var showingPhotoPicker: Bool = false
    @State private var showingCameraPicker: Bool = false
    @State private var showingDocumentPicker: Bool = false
    @State private var previewingAttachment: ChatAttachment? = nil
    @State private var editingTurnId: String? = nil
    @State private var pendingDeleteTurn: MessageDisplayTurn? = nil
    @State private var showingClearConversationAlert: Bool = false
    @State private var showingLayoutInspector: Bool = false
    @State private var layoutInspectorReport: String = ""
    @State private var showingContextSheet: Bool = false
    @State private var showingPromptConfigSheet: Bool = false
    @State private var shareExportFile: ShareableExportFile? = nil
    @State private var isCompactionSummaryExpanded: Bool = false
    @State private var isComposerTaskPlanExpanded: Bool = false
    @State private var dismissedTaskPlanTurnId: String? = nil
    @State private var liveCompletedTaskPlanTurnId: String? = nil
    @State private var taskPlanAutoDismissTask: Task<Void, Never>? = nil
    private static let initialTurnWindow = 6
    private static let loadMoreTurnStep = 8

    @State private var initialSyncTask: Task<Void, Never>? = nil
    @State private var contextRefreshTask: Task<Void, Never>? = nil
    @State private var loadMoreTask: Task<Void, Never>? = nil
    @State private var backgroundWarmTask: Task<Void, Never>? = nil
    @State private var visibleTurnLimit: Int = ChatDetailView.initialTurnWindow
    @State private var isLoadingOlderTurns: Bool = false
    @State private var skeletonShownAt: CFTimeInterval? = nil
    @State private var isTableMounted: Bool
    @State private var isTableRevealed: Bool
    @StateObject private var scrollFollowState = ChatScrollFollowState()
    @State private var scrollToBottomTrigger: Int = 0
    @State private var inspectorBridge = ChatTableInspectorBridge()
    @FocusState private var isInputFocused: Bool

    init(conversationId: String) {
        self.conversationId = conversationId
        let coord = AgentCoordinator.coordinator(for: conversationId)
        self._coordinator = ObservedObject(wrappedValue: coord)
        self._turnProjection = StateObject(wrappedValue: ChatTurnProjectionStore(conversationId: conversationId))
        let currentTheme = DataStorage.shared.settings.currentTheme
        let readyImmediately: Bool = {
            if coord.isGenerating {
                return true
            }
            // 只检查首屏可见窗口（最近 8 轮），避免被几十条早期历史拖慢进对话
            let windowTurns = ChatTurnProjectionStore.cachedOrProjectedTurns(for: conversationId)
                .suffix(Self.initialTurnWindow)
            let assistantContents = windowTurns
                .filter { $0.role == .assistant && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.content)
            if assistantContents.count <= 1 {
                return true
            }
            return assistantContents.allSatisfy {
                MarkdownRenderCache.shared.hasCachedSegments(for: $0, theme: currentTheme, conversationId: conversationId)
            }
        }()
        self._isTableMounted = State(initialValue: readyImmediately)
        self._isTableRevealed = State(initialValue: readyImmediately)
        self._skeletonShownAt = State(initialValue: readyImmediately ? nil : CFAbsoluteTimeGetCurrent())
        UserDefaults.standard.removeObject(forKey: "chatLayoutDiagnosticsEnabled")
    }

    private var storage: DataStorage {
        DataStorage.shared
    }

    private var theme: AppThemePalette {
        workspace.settings.currentTheme
    }

    private var conversationSnapshot: Conversation {
        Conversation(
            id: conversationId,
            title: turnProjection.conversationTitle,
            messages: [],
            selectedProfileId: turnProjection.selectedProfileId,
            selectedModelName: turnProjection.selectedModelName,
            customSystemPrompt: turnProjection.customSystemPrompt
        )
    }

    private var effectiveSettings: OpenAISettings {
        workspace.settings.resolvedSettings(for: conversationSnapshot)
    }

    private var displayTurns: [MessageDisplayTurn] {
        let rawTurns = turnProjection.turns
        if !coordinator.isGenerating, let last = rawTurns.last, last.isCompletelyEmptyAssistantTurn {
            return Array(rawTurns.dropLast())
        }
        return rawTurns
    }

    private var activeComposerTaskPlan: (turnId: String, steps: [TaskPlanStep])? {
        guard let lastTurn = displayTurns.last,
              lastTurn.role == .assistant,
              !lastTurn.taskPlanSteps.isEmpty else {
            return nil
        }
        guard coordinator.isGenerating || liveCompletedTaskPlanTurnId == lastTurn.id else {
            return nil
        }
        return (lastTurn.id, lastTurn.taskPlanSteps)
    }

    private var windowedTurnsState: (turns: [MessageDisplayTurn], hiddenOlderCount: Int, droppedTrailingEmpty: Bool) {
        let rawTurns = turnProjection.turns
        let droppedTrailingEmpty = !coordinator.isGenerating && (rawTurns.last?.isCompletelyEmptyAssistantTurn == true)
        let allTurns = droppedTrailingEmpty ? Array(rawTurns.dropLast()) : rawTurns
        if allTurns.count <= visibleTurnLimit {
            return (allTurns, 0, droppedTrailingEmpty)
        }
        let hidden = allTurns.count - visibleTurnLimit
        return (Array(allTurns.suffix(visibleTurnLimit)), hidden, droppedTrailingEmpty)
    }

    private var tableRowItems: [ChatListRowItem] {
        let state = windowedTurnsState
        return ChatListRowBuilder.buildCached(
            turns: state.turns,
            turnsRevision: turnProjection.turnsRevision,
            droppedTrailingEmpty: state.droppedTrailingEmpty,
            theme: theme,
            isGenerating: coordinator.isGenerating,
            editingTurnId: editingTurnId,
            statusText: coordinator.statusText,
            thinkingStartTime: coordinator.thinkingStartTime,
            errorMessage: coordinator.errorMessage,
            conversationId: conversationId,
            compactionCheckpoint: turnProjection.compactionCheckpoint,
            isCompactionExpanded: isCompactionSummaryExpanded,
            hiddenOlderTurnCount: state.hiddenOlderCount,
            isLoadingOlderTurns: isLoadingOlderTurns
        )
    }

    private var activeToolCount: Int {
        workspace.servers.filter { $0.isEnabled }.reduce(0) { $0 + $1.tools.filter { $0.isEnabled }.count }
    }

    private let starterPrompts: [(icon: String, title: String, prompt: String)] = [
        ("sparkles", "代码架构与重构建议", "请帮我分析项目的核心结构，并给出优雅的现代重构方案。"),
        ("wrench.and.screwdriver.fill", "调用 MCP 工具执行任务", "请检查当前已启用的 MCP 工具，并告诉我你可以帮我完成哪些自动化操作。"),
        ("doc.text.magnifyingglass", "深度排查问题根因", "遇到复杂 Bug 时，请帮我按照调用链与数据流定位真实根因。"),
        ("paintbrush.pointed.fill", "UI 与交互体验设计", "如何设计一套柔和护眼、层次清晰的 iOS 原生界面配色与排版？")
    ]

    var body: some View {
        attachSheetsAndAlerts(
            to: attachNavigationAndToolbar(
                to: attachContextObservers(to: chatGeometryBody)
            )
        )
    }

    private var chatGeometryBody: some View {
        ZStack {
            theme.background
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    handleBackgroundTap()
                }

            GeometryReader { geo in
                let viewportWidth = max(320, geo.size.width)
                let turns = displayTurns

                VStack(spacing: 0) {
                    ZStack(alignment: .bottomTrailing) {
                        if turns.isEmpty && !coordinator.isGenerating && coordinator.errorMessage == nil {
                            ScrollView(.vertical, showsIndicators: true) {
                                emptyConversationHero
                                    .padding(.horizontal, 14)
                                    .padding(.top, 24)
                                    .frame(width: viewportWidth)
                                    .frame(minHeight: max(300, geo.size.height - 130), alignment: .top)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        handleBackgroundTap()
                                    }
                            }
                            .frame(width: viewportWidth)
                            .background(
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        handleBackgroundTap()
                                    }
                            )
                            .scrollDismissesKeyboard(.interactively)
                        } else {
                            if isTableMounted {
                                chatTableView(turns: turns)
                                    .frame(width: viewportWidth)
                                    .opacity(isTableRevealed ? 1 : 0)
                                    .allowsHitTesting(isTableRevealed)
                            }

                            if !isTableRevealed && !turns.isEmpty {
                                ChatLoadingSkeletonView(theme: theme)
                                    .frame(width: viewportWidth)
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }
                        }

                        LinearGradient(
                            stops: [
                                .init(color: theme.background.opacity(0), location: 0),
                                .init(color: theme.background.opacity(0.85), location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(width: viewportWidth, height: 12)
                        .allowsHitTesting(false)

                        if isTableRevealed && !turns.isEmpty {
                            ScrollToBottomFloatingButton(
                                followState: scrollFollowState,
                                theme: theme,
                                action: {
                                    requestScrollToBottom()
                                }
                            )
                            .padding(.trailing, 14)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                        }
                    }
                    .frame(width: viewportWidth)

                    if let activePlan = activeComposerTaskPlan,
                       dismissedTaskPlanTurnId != activePlan.turnId {
                        ComposerTaskPlanBar(
                            steps: activePlan.steps,
                            isLiveGenerating: coordinator.isGenerating,
                            theme: theme,
                            isExpanded: isComposerTaskPlanExpanded,
                            onToggleExpanded: {
                                isComposerTaskPlanExpanded.toggle()
                                if isComposerTaskPlanExpanded {
                                    taskPlanAutoDismissTask?.cancel()
                                    taskPlanAutoDismissTask = nil
                                } else if !coordinator.isGenerating {
                                    scheduleTaskPlanAutoDismiss(turnId: activePlan.turnId, delayNanoseconds: 400_000_000)
                                }
                            },
                            onDismiss: coordinator.isGenerating ? nil : {
                                taskPlanAutoDismissTask?.cancel()
                                taskPlanAutoDismissTask = nil
                                liveCompletedTaskPlanTurnId = nil
                                isComposerTaskPlanExpanded = false
                                dismissedTaskPlanTurnId = activePlan.turnId
                            }
                        )
                        .equatable()
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .frame(width: viewportWidth)
                        .background(
                            theme.background
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    handleBackgroundTap()
                                }
                        )
                    }

                    ChatComposerDock(
                        composerState: composerState,
                        workspace: workspace,
                        conversationId: conversationId,
                        viewportWidth: viewportWidth,
                        theme: theme,
                        isInputFocused: $isInputFocused,
                        pendingAttachments: $pendingAttachments,
                        isGenerating: coordinator.isGenerating,
                        isCompacting: coordinator.isCompacting,
                        activeToolCount: activeToolCount,
                        hasMessages: turnProjection.rawMessageCount > 0,
                        effectiveProfileId: effectiveSettings.activeProfileId,
                        effectiveModelName: effectiveSettings.modelName,
                        isGeneratingNow: { coordinator.isGenerating },
                        onSend: { sendMessage() },
                        onStop: { coordinator.stopGeneration() },
                        onBackgroundTap: { handleBackgroundTap() },
                        onDismissKeyboard: { dismissKeyboard() },
                        onOpenDocumentPicker: { showingDocumentPicker = true },
                        onOpenWorkspaceSheet: { showingWorkspaceSheet = true },
                        onOpenCameraPicker: { showingCameraPicker = true },
                        onOpenPhotoPicker: { showingPhotoPicker = true },
                        onOpenToolsSheet: { showingToolsSheet = true },
                        onOpenContextSheet: { showingContextSheet = true },
                        onPreviewAttachment: { previewingAttachment = $0 },
                        onRefreshContextBaseline: { scheduleContextTokensRefresh() }
                    )
                }
                .frame(width: viewportWidth)
            }
        }
        .environment(\.chatConversationId, conversationId)
        .environment(\.workspaceFileOpener, { openWorkspaceFile($0) })
        .environment(\.openURL, OpenURLAction { url in
            if let decoded = WorkspaceLinkCodec.decoded(from: url) {
                openWorkspaceFile(decoded.path, preferredConversationId: decoded.conversationId)
                return .handled
            }
            if url.scheme == nil,
               let resolved = LocalWorkspaceManager.resolveMentionedWorkspacePath(url.relativePath, conversationId: conversationId) {
                openWorkspaceFile(resolved, preferredConversationId: conversationId)
                return .handled
            }
            return .systemAction
        })
    }

    private func chatTableView(turns: [MessageDisplayTurn]) -> some View {
        ChatMessagesTableView(
            conversationId: conversationId,
            rows: tableRowItems,
            theme: theme,
            isGenerating: coordinator.isGenerating,
            autoFollowOutput: scrollFollowState.isAutoFollowing,
            editingTurnId: editingTurnId,
            isKeyboardActive: isInputFocused || editingTurnId != nil,
            scrollToBottomTrigger: scrollToBottomTrigger,
            streamingState: coordinator.streamingState,
            inspectorBridge: inspectorBridge,
            onAutoFollowChanged: { newFollow in
                if scrollFollowState.isAutoFollowing != newFollow {
                    scrollFollowState.isAutoFollowing = newFollow
                }
            },
            onUserScrollingChanged: { scrolling in
                coordinator.streamingState.setUserScrolling(scrolling)
            },
            onEditBegin: { turn in
                if isInputFocused {
                    dismissKeyboard()
                }
                editingTurnId = turn.id
            },
            onEditEnd: { _ in
                editingTurnId = nil
            },
            onEditSave: { turn, newContent in
                dismissKeyboard()
                editingTurnId = nil
                storage.updateMessageContent(
                    conversationId: conversationId,
                    messageId: turn.primaryMessageId,
                    newContent: newContent
                )
            },
            onEditAndResend: { turn, newContent in
                dismissKeyboard()
                editingTurnId = nil
                requestScrollToBottom()
                coordinator.startRetryFromMessage(
                    conversationId: conversationId,
                    messageId: turn.primaryMessageId,
                    newPrompt: newContent,
                    settings: workspace.settings,
                    servers: workspace.servers
                )
            },
            onRetryTurn: { turn in
                dismissKeyboard()
                requestScrollToBottom()
                coordinator.startRetryFromMessage(
                    conversationId: conversationId,
                    messageId: turn.primaryMessageId,
                    settings: workspace.settings,
                    servers: workspace.servers
                )
            },
            onForkTurn: { turn in
                dismissKeyboard()
                if let forked = storage.forkConversation(
                    from: conversationId,
                    throughMessageIds: turn.underlyingMessageIds
                ) {
                    storage.pendingOpenConversationId = forked.id
                }
            },
            onDeleteTurn: { turn in
                dismissKeyboard()
                pendingDeleteTurn = turn
            },
            onRetryLastFromError: {
                guard let lastTurn = turns.last else { return }
                dismissKeyboard()
                requestScrollToBottom()
                coordinator.startRetryFromMessage(
                    conversationId: conversationId,
                    messageId: lastTurn.primaryMessageId,
                    settings: workspace.settings,
                    servers: workspace.servers
                )
            },
            onPreviewAttachment: { att in
                previewingAttachment = att
            },
            onOpenWorkspaceFile: { path in
                openWorkspaceFile(path)
            },
            onToggleCompactionExpanded: {
                isCompactionSummaryExpanded.toggle()
            },
            onDismissKeyboard: {
                dismissKeyboard()
            },
            onInitialPlacementReady: {
                revealTableIfNeeded()
            },
            hasMoreHistory: windowedTurnsState.hiddenOlderCount > 0,
            onLoadMoreHistory: {
                loadMoreHistory()
            }
        )
    }

    private func revealTableIfNeeded() {
        guard !isTableRevealed else { return }
        if let shownAt = skeletonShownAt {
            let elapsed = CFAbsoluteTimeGetCurrent() - shownAt
            let minVisible: CFTimeInterval = 0.18
            if elapsed < minVisible {
                let remainingNs = UInt64((minVisible - elapsed) * 1_000_000_000)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: remainingNs)
                    guard !isTableRevealed else { return }
                    skeletonShownAt = nil
                    withAnimation(.easeOut(duration: 0.18)) {
                        isTableRevealed = true
                    }
                }
                return
            }
            skeletonShownAt = nil
        }
        withAnimation(.easeOut(duration: 0.18)) {
            isTableRevealed = true
        }
    }

    private func loadMoreHistory() {
        guard !isLoadingOlderTurns else { return }
        let all = displayTurns
        guard all.count > visibleTurnLimit else { return }
        isLoadingOlderTurns = true
        let currentEnd = all.count - visibleTurnLimit
        let nextStart = max(0, currentEnd - Self.loadMoreTurnStep)
        let nextContents: [String] = Array(
            all[nextStart..<currentEnd]
                .filter { $0.role == .assistant && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.content)
                .reversed()
        )
        let convId = conversationId
        let warmTheme = theme
        loadMoreTask?.cancel()
        loadMoreTask = Task { @MainActor in
            await Task.detached(priority: .userInitiated) {
                for content in nextContents {
                    if Task.isCancelled { return }
                    MarkdownRenderCache.shared.prewarm(
                        content: content,
                        theme: warmTheme,
                        conversationId: convId
                    )
                }
            }.value
            guard !Task.isCancelled else { return }
            visibleTurnLimit += Self.loadMoreTurnStep
            isLoadingOlderTurns = false
            scheduleNextHistoryBatchWarm()
        }
    }

    private func scheduleNextHistoryBatchWarm() {
        backgroundWarmTask?.cancel()
        let all = displayTurns
        guard all.count > visibleTurnLimit else { return }
        let currentEnd = all.count - visibleTurnLimit
        let nextStart = max(0, currentEnd - Self.loadMoreTurnStep)
        let nextContents: [String] = Array(
            all[nextStart..<currentEnd]
                .filter { $0.role == .assistant && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.content)
                .reversed()
        )
        guard !nextContents.isEmpty else { return }
        let convId = conversationId
        let warmTheme = theme
        backgroundWarmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                for content in nextContents {
                    if Task.isCancelled { return }
                    MarkdownRenderCache.shared.prewarm(
                        content: content,
                        theme: warmTheme,
                        conversationId: convId
                    )
                }
            }.value
        }
    }

    private func attachContextObservers<Content: View>(to content: Content) -> some View {
        content
            .onAppear {
                coordinator.streamingState.setUserScrolling(false)
                initialSyncTask?.cancel()
                let convId = conversationId
                let needsPrewarm = !isTableMounted
                // 只预热首屏窗口内的最近几条助手消息，进入瞬间即完成
                let contentsToPrewarm: [String] = needsPrewarm
                    ? Array(
                        displayTurns
                            .suffix(Self.initialTurnWindow)
                            .filter { $0.role == .assistant && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            .map(\.content)
                            .reversed()
                    )
                    : []
                let prewarmTheme = theme
                initialSyncTask = Task { @MainActor in
                    if needsPrewarm {
                        await Task.detached(priority: .userInitiated) {
                            for content in contentsToPrewarm {
                                if Task.isCancelled { return }
                                MarkdownRenderCache.shared.prewarm(
                                    content: content,
                                    theme: prewarmTheme,
                                    conversationId: convId
                                )
                            }
                        }.value
                        guard !Task.isCancelled else { return }
                        isTableMounted = true
                        // 兜底等待初始排版回调，避免已经显示后仍空等
                        if !isTableRevealed {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            guard !Task.isCancelled else { return }
                            revealTableIfNeeded()
                        }
                    } else if !isTableRevealed {
                        revealTableIfNeeded()
                    }
                    // 等待导航与首屏手势稳定后再后台刷新工作区与上下文 Token，全程不阻塞主线程
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled else { return }
                    await LocalWorkspaceManager.shared.refreshFilesInBackground(for: convId)
                    guard !Task.isCancelled else { return }
                    await refreshContextTokensInBackground()
                    guard !Task.isCancelled else { return }
                    scheduleNextHistoryBatchWarm()
                }
            }
            .onDisappear {
                initialSyncTask?.cancel()
                initialSyncTask = nil
                contextRefreshTask?.cancel()
                contextRefreshTask = nil
                loadMoreTask?.cancel()
                loadMoreTask = nil
                backgroundWarmTask?.cancel()
                backgroundWarmTask = nil
                taskPlanAutoDismissTask?.cancel()
                taskPlanAutoDismissTask = nil
                liveCompletedTaskPlanTurnId = nil
                coordinator.streamingState.setUserScrolling(false)
            }
            .onChange(of: turnProjection.turns) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: effectiveSettings.activeProfileId) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: effectiveSettings.modelName) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: effectiveSettings.contextWindowTokens) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: effectiveSettings.systemPrompt) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: workspace.servers) { _ in
                if !coordinator.isGenerating {
                    scheduleContextTokensRefresh()
                }
            }
            .onChange(of: pendingAttachments) { _ in
                if !coordinator.isGenerating {
                    if !ContextTokenStore.shared.updateDraft(
                        conversationId: conversationId,
                        draftText: composerState.text,
                        draftAttachments: pendingAttachments
                    ) {
                        scheduleContextTokensRefresh()
                    }
                }
            }
            .onChange(of: activeComposerTaskPlan?.turnId) { _ in
                isComposerTaskPlanExpanded = false
            }
            .onChange(of: coordinator.isGenerating) { isGenerating in
                if isGenerating {
                    if !isTableMounted {
                        isTableMounted = true
                    }
                    revealTableIfNeeded()
                    taskPlanAutoDismissTask?.cancel()
                    taskPlanAutoDismissTask = nil
                    liveCompletedTaskPlanTurnId = nil
                } else if let lastTurn = displayTurns.last,
                          lastTurn.role == .assistant,
                          !lastTurn.taskPlanSteps.isEmpty,
                          dismissedTaskPlanTurnId != lastTurn.id {
                    liveCompletedTaskPlanTurnId = lastTurn.id
                    if !isComposerTaskPlanExpanded {
                        scheduleTaskPlanAutoDismiss(turnId: lastTurn.id, delayNanoseconds: 1_500_000_000)
                    }
                }
            }
    }

    private func attachNavigationAndToolbar<Content: View>(to content: Content) -> some View {
        content
            .navigationTitle(turnProjection.conversationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 8) {
                        if isInputFocused {
                            Button(action: dismissKeyboard) {
                                Image(systemName: "keyboard.chevron.compact.down")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(theme.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                        }

                        Menu {
                            Button {
                                layoutInspectorReport = inspectorBridge.makeReport(
                                    conversationTitle: turnProjection.conversationTitle
                                )
                                showingLayoutInspector = true
                            } label: {
                                Label("对话布局检查器", systemImage: "rectangle.dashed")
                            }

                            Button(action: {
                                dismissKeyboard()
                                showingPromptConfigSheet = true
                            }) {
                                Label(
                                    (turnProjection.customSystemPrompt?.isEmpty == false)
                                        ? "本对话系统提示词（已自定义）"
                                        : "本对话系统提示词（预设/自定义）",
                                    systemImage: "text.bubble"
                                )
                            }

                            Button(action: {
                                dismissKeyboard()
                                if let md = storage.exportConversationMarkdown(id: conversationId),
                                   let data = md.data(using: .utf8),
                                   let file = ShareableExportFile.makeTemporaryFile(
                                       named: "\(turnProjection.conversationTitle).md",
                                       content: data
                                   ) {
                                    shareExportFile = file
                                }
                            }) {
                                Label("导出对话 Markdown", systemImage: "square.and.arrow.up")
                            }

                            Button(action: {
                                dismissKeyboard()
                                showingWorkspaceSheet = true
                            }) {
                                Label("本地文件工作区", systemImage: "folder")
                            }

                            Button(action: {
                                dismissKeyboard()
                                showingLogViewerSheet = true
                            }) {
                                Label("查看本对话日志", systemImage: "doc.text.magnifyingglass")
                            }

                            Button(role: .destructive, action: {
                                dismissKeyboard()
                                showingClearConversationAlert = true
                            }) {
                                Label("清空当前对话消息", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                                .frame(width: 30, height: 30)
                        }
                    }
                }
            }
    }

    private func attachSheetsAndAlerts<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $showingToolsSheet) {
                activeToolsSheet
            }
            .sheet(isPresented: $showingWorkspaceSheet) {
                WorkspaceFilesSheet(conversationId: conversationId, theme: theme) { att in
                    appendPendingAttachment(att)
                }
            }
            .sheet(item: $openingWorkspaceFile) { file in
                WorkspaceFileEditorSheet(
                    item: file,
                    currentConversationId: conversationId,
                    theme: theme
                ) { att in
                    appendPendingAttachment(att)
                }
            }
            .sheet(isPresented: $showingLogViewerSheet) {
                LogViewerSheet(theme: theme, filterConversationId: conversationId)
            }
            .sheet(isPresented: $showingLayoutInspector) {
                ChatLayoutInspectorSheet(
                    report: layoutInspectorReport,
                    theme: theme
                )
            }
            .sheet(isPresented: $showingContextSheet) {
                ContextTokenDetailSheet(
                    coordinator: coordinator,
                    conversationId: conversationId,
                    settings: workspace.settings,
                    servers: workspace.servers,
                    theme: theme
                )
            }
            .sheet(isPresented: $showingPromptConfigSheet) {
                ConversationSystemPromptSheet(
                    conversationId: conversationId,
                    theme: theme
                )
            }
            .sheet(item: $shareExportFile) { file in
                ActivityShareSheet(activityItems: [file.url])
            }
            .sheet(isPresented: $showingPhotoPicker) {
                PhotoLibraryPicker { images in
                    for (idx, img) in images.enumerated() {
                        if let att = AttachmentProcessor.processUIImage(img, index: pendingAttachments.count + idx + 1) {
                            pendingAttachments.append(att)
                        }
                    }
                }
            }
            .sheet(isPresented: $showingCameraPicker) {
                CameraImagePicker { img in
                    if let att = AttachmentProcessor.processUIImage(img, index: pendingAttachments.count + 1) {
                        pendingAttachments.append(att)
                    }
                }
            }
            .sheet(isPresented: $showingDocumentPicker) {
                DocumentFilePicker { urls in
                    for url in urls {
                        if let att = AttachmentProcessor.processFileURLToWorkspace(url, conversationId: conversationId) {
                            appendPendingAttachment(att)
                        }
                    }
                }
            }
            .sheet(item: $previewingAttachment) { att in
                if att.kind == .image {
                    AttachmentImagePreviewSheet(attachment: att, theme: theme)
                } else {
                    AttachmentFilePreviewSheet(attachment: att, theme: theme)
                        .environment(\.chatConversationId, conversationId)
                }
            }
            .sheet(item: $coordinator.pendingUserPrompt) { prompt in
                UserPromptSheet(
                    prompt: prompt,
                    theme: theme,
                    onSubmit: { value in
                        coordinator.resolvePendingUserPrompt(value: value)
                    },
                    onCancel: {
                        coordinator.cancelPendingUserPrompt()
                    }
                )
            }
            .alert("确认删除此条消息？", isPresented: Binding(
                get: { pendingDeleteTurn != nil },
                set: { if !$0 { pendingDeleteTurn = nil } }
            )) {
                Button("取消", role: .cancel) {
                    pendingDeleteTurn = nil
                }
                Button("删除", role: .destructive) {
                    if let turn = pendingDeleteTurn {
                        storage.deleteMessageTurn(
                            conversationId: conversationId,
                            messageIds: turn.underlyingMessageIds
                        )
                    }
                    pendingDeleteTurn = nil
                }
            } message: {
                Text("删除后该条消息将无法恢复。")
            }
            .alert("确认清空当前对话？", isPresented: $showingClearConversationAlert) {
                Button("取消", role: .cancel) {}
                Button("清空消息", role: .destructive) {
                    editingTurnId = nil
                    if coordinator.isGenerating {
                        coordinator.stopGeneration()
                    }
                    storage.clearConversationMessages(id: conversationId)
                }
            } message: {
                Text("将清空当前对话中的所有历史消息，此操作不可恢复。")
            }
            .alert("找不到本地文件", isPresented: Binding(
                get: { missingWorkspaceFilePath != nil },
                set: { if !$0 { missingWorkspaceFilePath = nil } }
            )) {
                Button("打开工作区") {
                    missingWorkspaceFilePath = nil
                    showingWorkspaceSheet = true
                }
                Button("好", role: .cancel) {
                    missingWorkspaceFilePath = nil
                }
            } message: {
                Text("工作区中未找到「\(missingWorkspaceFilePath ?? "")」，可能已被移动、重命名或删除。")
            }
    }

    private func openWorkspaceFile(_ rawPath: String, preferredConversationId: String? = nil) {
        let manager = LocalWorkspaceManager.shared
        let targetConv = preferredConversationId ?? conversationId
        manager.refreshFiles(for: targetConv)
        if let file = manager.item(for: rawPath, conversationId: targetConv) {
            dismissKeyboard()
            openingWorkspaceFile = file
            return
        }
        if let resolved = LocalWorkspaceManager.resolveMentionedWorkspacePath(rawPath, conversationId: targetConv),
           let file = manager.item(for: resolved, conversationId: targetConv) {
            dismissKeyboard()
            openingWorkspaceFile = file
            return
        }
        if preferredConversationId == nil {
            manager.refreshFiles(for: nil)
            if let legacyFile = manager.item(for: rawPath, conversationId: nil) {
                dismissKeyboard()
                openingWorkspaceFile = legacyFile
                return
            }
            if let resolvedLegacy = LocalWorkspaceManager.resolveMentionedWorkspacePath(rawPath, conversationId: nil),
               let legacyFile = manager.item(for: resolvedLegacy, conversationId: nil) {
                dismissKeyboard()
                openingWorkspaceFile = legacyFile
                return
            }
        }
        missingWorkspaceFilePath = rawPath
    }

    private func requestScrollToBottom() {
        scrollFollowState.isAutoFollowing = true
        coordinator.streamingState.setUserScrolling(false)
        scrollToBottomTrigger &+= 1
    }

    private func refreshContextTokensNow() {
        guard !coordinator.isGenerating else { return }
        guard let conv = storage.conversations.first(where: { $0.id == conversationId }) else { return }
        ContextTokenStore.shared.refreshBaseline(
            conversation: conv,
            settings: workspace.settings,
            servers: workspace.servers,
            draftText: composerState.text,
            draftAttachments: pendingAttachments
        )
    }

    private func scheduleContextTokensRefresh() {
        contextRefreshTask?.cancel()
        contextRefreshTask = Task { @MainActor in
            // 合并同一帧内 activeProfileId 与 modelName 同时变化产生的重复刷新
            try? await Task.sleep(nanoseconds: 20_000_000)
            guard !Task.isCancelled else { return }
            await refreshContextTokensInBackground()
        }
    }

    private func refreshContextTokensInBackground() async {
        guard !coordinator.isGenerating else { return }
        guard let conv = storage.conversations.first(where: { $0.id == conversationId }) else { return }
        await ContextTokenStore.shared.refreshBaselineAsync(
            conversation: conv,
            settings: workspace.settings,
            servers: workspace.servers,
            draftText: composerState.text,
            draftAttachments: pendingAttachments
        )
    }

    private var emptyConversationHero: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(theme.accent.opacity(0.14))
                        .frame(width: 64, height: 64)
                    Image(systemName: "sparkles")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundColor(theme.accent)
                }

                Text("有什么可以帮你的？")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(theme.accent)

                HStack(spacing: 8) {
                    Label(effectiveSettings.modelName, systemImage: "cpu")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(Capsule())

                    Label("\(activeToolCount) 个 MCP 工具启用", systemImage: "wrench.and.screwdriver")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.cardBackground)
                        .clipShape(Capsule())
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(starterPrompts, id: \.title) { item in
                    Button(action: {
                        sendSpecificPrompt(item.prompt)
                    }) {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: item.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.accent)
                                .frame(width: 30, height: 30)
                                .background(theme.accent.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            Text(item.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                                .lineLimit(1)

                            Text(item.prompt)
                                .font(.system(size: 11))
                                .foregroundColor(theme.secondaryText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var activeToolsSheet: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                if workspace.servers.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 32))
                            .foregroundColor(theme.mutedText)
                        Text("尚未配置任何 MCP 服务")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(theme.primaryText)
                        Text("请前往底部「MCP 工具」标签页添加服务。")
                            .font(.system(size: 13))
                            .foregroundColor(theme.secondaryText)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            Text("已启用的工具会按问题按需搜索；每次只把相关工具定义发送给 AI。")
                                .font(.system(size: 12))
                                .foregroundColor(theme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 2)

                            ForEach(workspace.servers) { server in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text(server.name)
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(theme.primaryText)
                                        Spacer()
                                        Toggle("启用", isOn: Binding(
                                            get: { server.isEnabled },
                                            set: { val in
                                                var s = server
                                                s.isEnabled = val
                                                storage.addOrUpdateServer(s)
                                            }
                                        ))
                                        .labelsHidden()
                                        .tint(theme.accent)
                                    }

                                    Text("\(server.tools.filter { $0.isEnabled }.count) / \(server.tools.count) 个工具已开启")
                                        .font(.system(size: 12))
                                        .foregroundColor(theme.secondaryText)
                                }
                                .padding(14)
                                .background(theme.cardBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(theme.border, lineWidth: 1)
                                )
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("对话可用工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showingToolsSheet = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func scheduleTaskPlanAutoDismiss(turnId: String, delayNanoseconds: UInt64) {
        taskPlanAutoDismissTask?.cancel()
        taskPlanAutoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled,
                  !coordinator.isGenerating,
                  !isComposerTaskPlanExpanded else {
                return
            }
            if liveCompletedTaskPlanTurnId == turnId {
                liveCompletedTaskPlanTurnId = nil
            }
            dismissedTaskPlanTurnId = turnId
            taskPlanAutoDismissTask = nil
        }
    }

    private func handleBackgroundTap() {
        if isInputFocused || editingTurnId != nil {
            dismissKeyboard()
        }
    }

    private func dismissKeyboard() {
        isInputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func appendPendingAttachment(_ attachment: ChatAttachment) {
        if let wp = attachment.workspacePath, !wp.isEmpty,
           pendingAttachments.contains(where: { $0.workspacePath == wp }) {
            return
        }
        pendingAttachments.append(attachment)
    }

    private func sendMessage() {
        let prompt = composerState.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentsToSend = pendingAttachments
        guard !prompt.isEmpty || !attachmentsToSend.isEmpty else { return }
        composerState.text = ""
        pendingAttachments = []
        if windowedTurnsState.hiddenOlderCount > 0 {
            visibleTurnLimit += 2
        }
        // 先乐观上屏并切到生成态，再滚动到底部并收起键盘，确保长上下文发送瞬间无感
        coordinator.startSendMessage(
            conversationId: conversationId,
            userPrompt: prompt,
            attachments: attachmentsToSend,
            settings: workspace.settings,
            servers: workspace.servers
        )
        requestScrollToBottom()
        dismissKeyboard()
    }

    private func sendSpecificPrompt(_ prompt: String) {
        coordinator.startSendMessage(
            conversationId: conversationId,
            userPrompt: prompt,
            settings: workspace.settings,
            servers: workspace.servers
        )
        requestScrollToBottom()
        dismissKeyboard()
    }
}

private struct ChatComposerDock: View {
    @ObservedObject var composerState: ChatComposerState
    @ObservedObject var workspace: ChatWorkspaceObserver
    let conversationId: String
    let viewportWidth: CGFloat
    let theme: AppThemePalette
    var isInputFocused: FocusState<Bool>.Binding
    @Binding var pendingAttachments: [ChatAttachment]
    let isGenerating: Bool
    let isCompacting: Bool
    let activeToolCount: Int
    let hasMessages: Bool
    let effectiveProfileId: String
    let effectiveModelName: String
    let isGeneratingNow: () -> Bool
    let onSend: () -> Void
    let onStop: () -> Void
    let onBackgroundTap: () -> Void
    let onDismissKeyboard: () -> Void
    let onOpenDocumentPicker: () -> Void
    let onOpenWorkspaceSheet: () -> Void
    let onOpenCameraPicker: () -> Void
    let onOpenPhotoPicker: () -> Void
    let onOpenToolsSheet: () -> Void
    let onOpenContextSheet: () -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void
    let onRefreshContextBaseline: () -> Void

    @State private var draftTokenTask: Task<Void, Never>? = nil

    private var storage: DataStorage {
        DataStorage.shared
    }

    var body: some View {
        let hasInput = !composerState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty
        let canSend = hasInput && !isGenerating && !isCompacting

        VStack(alignment: .leading, spacing: 0) {
            if !pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pendingAttachments) { att in
                            stagedAttachmentChip(att)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.horizontal, 13)
                .padding(.top, 10)
                .padding(.bottom, 4)
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField("在这里输入你的问题...", text: $composerState.text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(isInputFocused)
                    .font(.system(size: 15.5))
                    .foregroundColor(theme.primaryText)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: composerState.text) { newValue in
                        if newValue.count >= 650 {
                            let packaged = ChatAttachment.makeLongTextAttachment(
                                from: newValue,
                                index: pendingAttachments.filter { $0.kind == .longText }.count + 1
                            )
                            pendingAttachments.append(packaged)
                            composerState.text = ""
                        } else if !isGeneratingNow() {
                            scheduleDraftTokenUpdate(draftText: newValue, draftAttachments: pendingAttachments)
                        }
                    }

                if isGenerating {
                    Button(action: onStop) {
                        ZStack {
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 32, height: 32)

                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 11, height: 11)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onSend) {
                        ZStack {
                            Circle()
                                .fill(canSend ? theme.accent : theme.elevatedBackground)
                                .frame(width: 32, height: 32)

                            Image(systemName: "arrow.up")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(canSend ? .white : theme.mutedText)
                        }
                    }
                    .disabled(!canSend)
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, pendingAttachments.isEmpty ? 10 : 4)
            .padding(.bottom, 8)
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isInputFocused.wrappedValue = true
                    }
            )

            HStack(spacing: 10) {
                Menu {
                    Button(action: {
                        onDismissKeyboard()
                        onOpenDocumentPicker()
                    }) {
                        Label("文件上传", systemImage: "doc.badge.plus")
                    }

                    Button(action: {
                        onDismissKeyboard()
                        onOpenWorkspaceSheet()
                    }) {
                        Label("引用工作区文件", systemImage: "folder")
                    }

                    Button(action: {
                        onDismissKeyboard()
                        onOpenCameraPicker()
                    }) {
                        Label("拍照上传", systemImage: "camera")
                    }

                    Button(action: {
                        onDismissKeyboard()
                        onOpenPhotoPicker()
                    }) {
                        Label("图片上传", systemImage: "photo.on.rectangle.angled")
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                }
                .fixedSize()

                Button(action: {
                    onDismissKeyboard()
                    onOpenToolsSheet()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 13.5, weight: .medium))
                        if activeToolCount > 0 {
                            Text("\(activeToolCount)")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        }
                    }
                    .foregroundColor(activeToolCount > 0 ? theme.accent : theme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(activeToolCount > 0 ? theme.accent.opacity(0.12) : Color.clear)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()

                ContextTokenBadge(
                    conversationId: conversationId,
                    hasMessages: hasMessages,
                    hasDraft: hasInput,
                    theme: theme,
                    onTap: {
                        onDismissKeyboard()
                        onOpenContextSheet()
                    }
                )

                Spacer(minLength: 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onBackgroundTap()
                    }

                Menu {
                    let profilesWithModels = workspace.settings.providerProfiles.filter { !$0.enabledModels.isEmpty }
                    if profilesWithModels.count > 1 {
                        ForEach(profilesWithModels) { profile in
                            Section(profile.name) {
                                ForEach(profile.enabledModels, id: \.self) { m in
                                    Button(action: {
                                        storage.updateConversationModel(
                                            conversationId: conversationId,
                                            profileId: profile.id,
                                            modelName: m
                                        )
                                    }) {
                                        HStack {
                                            Text(m)
                                            if effectiveProfileId == profile.id && effectiveModelName == m {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        Section("已启用对话模型") {
                            ForEach(workspace.settings.chatSelectableModelEntries, id: \.id) { entry in
                                Button(action: {
                                    storage.updateConversationModel(
                                        conversationId: conversationId,
                                        profileId: entry.profileId,
                                        modelName: entry.model
                                    )
                                }) {
                                    HStack {
                                        Text(entry.model)
                                        if effectiveProfileId == entry.profileId && effectiveModelName == entry.model {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "atom")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                        Text(effectiveModelName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(theme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(theme.secondaryText)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.elevatedBackground.opacity(0.65))
                    .clipShape(Capsule())
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 10)
        }
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(theme.isDark ? 0.25 : 0.05), radius: 6, x: 0, y: 2)
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(width: viewportWidth)
        .animation(nil, value: isInputFocused.wrappedValue)
        .background(
            theme.background
                .contentShape(Rectangle())
                .onTapGesture {
                    onBackgroundTap()
                }
        )
        .onDisappear {
            draftTokenTask?.cancel()
            draftTokenTask = nil
        }
    }

    private func scheduleDraftTokenUpdate(draftText: String, draftAttachments: [ChatAttachment]) {
        draftTokenTask?.cancel()
        let convId = conversationId
        draftTokenTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, !isGeneratingNow() else { return }
            if !ContextTokenStore.shared.updateDraft(
                conversationId: convId,
                draftText: draftText,
                draftAttachments: draftAttachments
            ) {
                onRefreshContextBaseline()
            }
        }
    }

    private func stagedAttachmentChip(_ att: ChatAttachment) -> some View {
        HStack(spacing: 7) {
            if att.kind == .image,
               let data = att.resolvedMediaData(),
               let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.accent.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: att.iconName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(att.fileName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.primaryText)
                    .lineLimit(1)
                Text(att.metadataSummary)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(theme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: 130, alignment: .leading)

            Button {
                pendingAttachments.removeAll { $0.id == att.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(theme.mutedText)
                    .padding(2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.elevatedBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onPreviewAttachment(att)
        }
    }
}

private struct ContextTokenBadge: View {
    @ObservedObject var store = ContextTokenStore.shared
    let conversationId: String
    let hasMessages: Bool
    let hasDraft: Bool
    let theme: AppThemePalette
    let onTap: () -> Void

    static func compactText(_ value: Int) -> String {
        ContextTokenStore.formatCompactCount(value)
    }

    var body: some View {
        if let entry = store.entries[conversationId], (hasMessages || hasDraft || entry.count > 0 && entry.draftTokens > 0) {
            let budget = max(1, entry.inputBudgetTokens)
            let progress = min(1.0, Double(entry.count) / Double(budget))
            let tintColor: Color = {
                if progress >= 0.92 {
                    return .red
                }
                if progress >= 0.75 || entry.didPrune {
                    return .orange
                }
                return theme.secondaryText
            }()
            let ringColor: Color = {
                if progress >= 0.92 {
                    return .red
                }
                if progress >= 0.75 || entry.didPrune {
                    return .orange
                }
                return theme.accent
            }()

            Button(action: onTap) {
                HStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .stroke(tintColor.opacity(0.22), lineWidth: 1.8)
                        Circle()
                            .trim(from: 0, to: max(0.04, progress))
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 11, height: 11)

                    Text(Self.compactText(entry.count))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundColor(tintColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(theme.elevatedBackground.opacity(0.65))
                .clipShape(Capsule())
                .fixedSize()
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("当前上下文 \(ContextTokenStore.formatDetailWanCount(entry.count)) / \(ContextTokenStore.formatDetailWanCount(entry.contextWindowTokens))")
        }
    }
}

private struct ContextTokenDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store = ContextTokenStore.shared
    @ObservedObject var storage = DataStorage.shared
    @ObservedObject var coordinator: AgentCoordinator
    let conversationId: String
    let settings: OpenAISettings
    let servers: [MCPServer]
    let theme: AppThemePalette

    @State private var showingCompactConfirm = false

    private var currentConversation: Conversation? {
        storage.conversations.first(where: { $0.id == conversationId })
    }

    private var currentMessages: [ChatMessage] {
        currentConversation?.messages ?? []
    }

    private var canCompact: Bool {
        AgentCoordinator.canCompactConversation(currentMessages, checkpoint: currentConversation?.compactionCheckpoint)
    }

    private var compactDisabledReason: String? {
        if coordinator.isGenerating {
            return "正在输出回复，请等待当前生成完成后再进行大总结。"
        }
        if !canCompact {
            if let cp = currentConversation?.compactionCheckpoint {
                return "当前前 \(cp.compactedMessageCount) 条消息已总结，暂无足够新增对话需要继续压缩。"
            }
            return currentMessages.count < 2
                ? "当前对话内容较少，暂不需要大总结。"
                : "当前对话已是压缩摘要状态，暂无新增对话内容。"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let entry = store.entries[conversationId] {
                            let limit = max(1, entry.contextWindowTokens)
                            let ratio = min(1.0, Double(entry.count) / Double(limit))
                            let percentText = String(format: "%.1f%%", ratio * 100)

                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(ContextTokenStore.formatDetailWanCount(entry.count))
                                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                                        .foregroundColor(theme.primaryText)
                                    Text("/ \(ContextTokenStore.formatDetailWanCount(entry.contextWindowTokens)) (\(percentText))")
                                        .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(theme.secondaryText)
                                    Spacer()
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(theme.elevatedBackground)
                                        Capsule()
                                            .fill(ratio >= 0.92 ? Color.red : (ratio >= 0.75 || entry.didPrune ? Color.orange : theme.accent))
                                            .frame(width: max(4, geo.size.width * ratio))
                                    }
                                }
                                .frame(height: 6)

                                HStack(spacing: 6) {
                                    Image(systemName: entry.isEstimated ? "waveform.path.ecg" : "checkmark.seal.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(entry.isEstimated ? theme.secondaryText : theme.accent)
                                    Text(entry.isEstimated ? "本地实时估算" : "已通过服务端 usage 校准")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(theme.secondaryText)
                                    if abs(entry.calibrationRatio - 1.0) >= 0.02 {
                                        Text(String(format: "· 校准系数 %.2fx", entry.calibrationRatio))
                                            .font(.system(size: 11, design: .rounded).monospacedDigit())
                                            .foregroundColor(theme.mutedText)
                                        Button {
                                            let resolved = settings.resolvedSettings(for: currentConversation)
                                            store.resetCalibrationRatio(for: resolved, conversationId: conversationId)
                                            if let conv = currentConversation {
                                                Task { @MainActor in
                                                    await store.refreshBaselineAsync(
                                                        conversation: conv,
                                                        settings: settings,
                                                        servers: servers
                                                    )
                                                }
                                            }
                                        } label: {
                                            Text("重置")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundColor(theme.accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(theme.accent.opacity(0.12))
                                                .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(14)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(theme.border, lineWidth: 1)
                            )

                            VStack(spacing: 10) {
                                detailRow(title: "系统提示词与工具定义", value: ContextTokenStore.formatDetailWanCount(entry.systemAndToolsTokens))
                                if entry.toolSchemaTokens > 0 {
                                    detailRow(title: "其中工具参数 Schema", value: ContextTokenStore.formatDetailWanCount(entry.toolSchemaTokens), muted: true)
                                }
                                detailRow(title: "对话历史与当前输出", value: ContextTokenStore.formatDetailWanCount(entry.historyTokens))
                                if entry.draftTokens > 0 {
                                    detailRow(title: "当前输入草稿与附件", value: ContextTokenStore.formatDetailWanCount(entry.draftTokens))
                                }
                                detailRow(title: "单次输入预算上限", value: ContextTokenStore.formatDetailWanCount(entry.inputBudgetTokens), muted: true)
                            }
                            .padding(14)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(theme.border, lineWidth: 1)
                            )

                            if entry.didPrune {
                                HStack(spacing: 8) {
                                    Image(systemName: "scissors")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.orange)
                                    Text("已接近或超出单次输入预算，发送时将自动压缩早期工具结果或省略较早轮次。")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.orange)
                                }
                                .padding(.horizontal, 4)
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.compress.vertical")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(theme.accent)
                                Text("对话压缩")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(theme.primaryText)
                                Spacer()
                                Text("\(currentMessages.count) 条消息")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
                                    .foregroundColor(theme.mutedText)
                            }

                            Text("调用当前模型将早期对话提炼为 5 段结构化交接摘要并保留最近数轮原文；原始聊天记录仍完整保留在本地可随时查看。")
                                .font(.system(size: 12))
                                .foregroundColor(theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)

                            if let notice = coordinator.lastCompactionNotice {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(theme.accent)
                                    Text(notice)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(theme.accent)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.accent.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }

                            if let err = coordinator.compactionError {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(.orange)
                                    Text(err)
                                        .font(.system(size: 12))
                                        .foregroundColor(.orange)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }

                            if coordinator.isCompacting {
                                HStack(spacing: 10) {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(.white)
                                        Text(coordinator.compactionProgressText ?? "正在压缩总结")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(.white)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(theme.accent.opacity(0.85))
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                                    Button {
                                        coordinator.cancelCompaction()
                                    } label: {
                                        Text("取消")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(theme.secondaryText)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .background(theme.elevatedBackground)
                                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                let isDisabled = coordinator.isGenerating || !canCompact
                                Button {
                                    showingCompactConfirm = true
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "sparkles.rectangle.stack")
                                            .font(.system(size: 13.5, weight: .semibold))
                                        Text("大总结")
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                    .foregroundColor(isDisabled ? theme.mutedText : .white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10.5)
                                    .background(isDisabled ? theme.elevatedBackground : theme.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(isDisabled)
                            }

                            if let disabledReason = compactDisabledReason, !coordinator.isCompacting {
                                Text(disabledReason)
                                    .font(.system(size: 11))
                                    .foregroundColor(theme.mutedText)
                            }
                        }
                        .padding(14)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("上下文占用明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .alert("确认执行大总结？", isPresented: $showingCompactConfirm) {
                Button("取消", role: .cancel) {}
                Button("开始压缩") {
                    coordinator.startCompactConversation(
                        conversationId: conversationId,
                        settings: settings,
                        servers: servers
                    )
                }
            } message: {
                Text("将使用当前模型把早期对话总结为结构化交接摘要并设置上下文锚点，最近几轮与完整原始记录不会被删除。")
            }
        }
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
    }

    private func detailRow(title: String, value: String, muted: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundColor(muted ? theme.mutedText : theme.secondaryText)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(muted ? theme.mutedText : theme.primaryText)
        }
    }
}

private struct ConversationSystemPromptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var storage = DataStorage.shared
    let conversationId: String
    let theme: AppThemePalette

    @State private var useCustomPrompt: Bool = false
    @State private var draftPrompt: String = ""

    private var presets: [SystemPromptPreset] {
        storage.settings.promptPresets
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle(isOn: $useCustomPrompt) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("为本对话使用独立系统提示词")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(theme.primaryText)
                                Text("开启后仅覆盖当前对话；关闭则跟随设置中的全局系统提示词")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.mutedText)
                            }
                        }
                        .tint(theme.accent)
                        .padding(14)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )

                        if !presets.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("快速套用预设")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(presets) { preset in
                                            Button {
                                                useCustomPrompt = true
                                                draftPrompt = preset.prompt
                                            } label: {
                                                Text(preset.name)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundColor(draftPrompt == preset.prompt && useCustomPrompt ? .white : theme.accent)
                                                    .padding(.horizontal, 11)
                                                    .padding(.vertical, 6)
                                                    .background(
                                                        draftPrompt == preset.prompt && useCustomPrompt
                                                            ? theme.accent
                                                            : theme.accent.opacity(0.12)
                                                    )
                                                    .clipShape(Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        if useCustomPrompt {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("独立系统提示词内容")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)

                                TextField("输入当前对话专用 System Prompt...", text: $draftPrompt, axis: .vertical)
                                    .lineLimit(5...12)
                                    .font(.system(size: 14))
                                    .foregroundColor(theme.primaryText)
                                    .padding(12)
                                    .background(theme.cardBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(theme.border, lineWidth: 1)
                                    )
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("当前生效（全局系统提示词）")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.mutedText)
                                Text(storage.settings.systemPrompt.isEmpty ? "（空）" : storage.settings.systemPrompt)
                                    .font(.system(size: 13))
                                    .foregroundColor(theme.secondaryText)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(theme.elevatedBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("对话系统提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        storage.updateConversationSystemPrompt(
                            id: conversationId,
                            systemPrompt: useCustomPrompt ? draftPrompt : nil
                        )
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let existing = storage.conversations.first(where: { $0.id == conversationId })?.customSystemPrompt,
                   !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    useCustomPrompt = true
                    draftPrompt = existing
                } else {
                    useCustomPrompt = false
                    draftPrompt = storage.settings.systemPrompt
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
