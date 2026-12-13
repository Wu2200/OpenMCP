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
    case turn(
        turn: MessageDisplayTurn,
        isActiveGenerating: Bool,
        isSelected: Bool,
        isGeneratingGlobal: Bool,
        statusText: String,
        thinkingStartTime: Date?,
        modelName: String
    )
    case generatingStatus(statusText: String, startDate: Date)
    case errorBanner(message: String, canRetry: Bool)

    var id: String {
        switch self {
        case .turn(let turn, _, _, _, _, _, _):
            return "turn_\(turn.id)"
        case .generatingStatus:
            return "__generating_status__"
        case .errorBanner:
            return "__error_banner__"
        }
    }

    var turnId: String? {
        if case .turn(let turn, _, _, _, _, _, _) = self {
            return turn.id
        }
        return nil
    }
}

private enum ChatCellReuseKind {
    static let userTurn = "ChatCell_User"
    static let assistantPlain = "ChatCell_AssistantPlain"
    static let assistantRich = "ChatCell_AssistantRich"
    static let generatingStatus = "ChatCell_Status"
    static let errorBanner = "ChatCell_Error"

    static func identifier(for item: ChatListRowItem) -> String {
        switch item {
        case .turn(let turn, _, _, _, _, _, _):
            if turn.role == .user {
                return userTurn
            }
            let isRich = !turn.toolCalls.isEmpty || !turn.reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return isRich ? assistantRich : assistantPlain
        case .generatingStatus:
            return generatingStatus
        case .errorBanner:
            return errorBanner
        }
    }
}

@MainActor
final class ChatTableInspectorBridge {
    weak var controller: ChatMessagesTableViewController?

    func makeReport(conversationTitle: String, selectedTurnId: String?) -> String {
        guard let vc = controller else {
            return "OpenMCP 对话布局诊断报告\n尚未挂载对话表格控制器。"
        }
        return vc.buildDiagnosticsReport(selectedTurnId: selectedTurnId)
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
        guard height > 16 else { return }
        if storage.count > 4_000 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[makeKey(conversationId: conversationId, rowId: rowId, widthBucket: Int(round(width)), stateKey: stateKey)] = height
    }

    static func estimate(for item: ChatListRowItem, rowWidth: CGFloat, foldState: TurnFoldState) -> CGFloat {
        switch item {
        case .generatingStatus:
            return 44
        case .errorBanner(let msg, _):
            let lines = max(1, (msg.count + 24) / 25)
            return CGFloat(58 + lines * 18)
        case .turn(let turn, _, let isSelected, _, _, _, _):
            var total: CGFloat = 12
            if isSelected {
                total += 40
            }
            if turn.role == .user {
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
                return max(50, total)
            } else {
                total += 12
                if !turn.toolCalls.isEmpty {
                    total += 42
                    if foldState.isToolGroupExpanded {
                        let displayedCount = foldState.isShowingAllToolCalls ? turn.toolCalls.count : min(4, turn.toolCalls.count)
                        total += CGFloat(displayedCount) * 32
                        if turn.toolCalls.count > 4 {
                            total += 22
                        }
                        total += CGFloat(foldState.expandedToolCallIndices.count) * 115
                    }
                }
                if !turn.reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    total += foldState.isReasoningExpanded ? 260 : 38
                }
                let text = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    let charsPerLine = max(18, Int((rowWidth - 16) / 15.0))
                    let newlineCount = text.utf8.filter { $0 == 0x0A }.count
                    let approxLines = max(1, (text.count + charsPerLine - 1) / charsPerLine + newlineCount / 2)
                    total += min(8_000, CGFloat(approxLines) * 21.0 + 12)
                } else if turn.toolCalls.isEmpty && turn.reasoningContent.isEmpty {
                    total += 34
                }
                return max(44, total)
            }
        }
    }
}

private struct ChatRowHostedView: View {
    let item: ChatListRowItem
    let theme: AppThemePalette
    let rowAvailableWidth: CGFloat
    let streamingState: StreamingTurnState
    let foldState: TurnFoldState
    let onSelectToggle: (MessageDisplayTurn) -> Void
    let onEditBegin: (MessageDisplayTurn) -> Void
    let onEditEnd: (MessageDisplayTurn) -> Void
    let onDismissSelection: () -> Void
    let onEditSave: (MessageDisplayTurn, String) -> Void
    let onEditAndResend: (MessageDisplayTurn, String) -> Void
    let onRetryTurn: (MessageDisplayTurn) -> Void
    let onDeleteTurn: (MessageDisplayTurn) -> Void
    let onRetryLastFromError: () -> Void
    let onToggleReasoning: (String) -> Void
    let onToggleToolGroup: (String) -> Void
    let onToggleShowAllTools: (String) -> Void
    let onToggleToolCall: (String, Int) -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void
    let onIntrinsicLayoutInvalidated: () -> Void

    var body: some View {
        Group {
            switch item {
            case .turn(
                let turn,
                let isActiveGenerating,
                let isSelected,
                let isGeneratingGlobal,
                let statusText,
                let thinkingStartTime,
                let modelName
            ):
                MessageBubbleView(
                    turn: turn,
                    theme: theme,
                    availableWidth: rowAvailableWidth,
                    modelName: modelName,
                    isGenerating: isGeneratingGlobal,
                    isActiveGeneratingTurn: isActiveGenerating,
                    statusText: statusText,
                    thinkingStartTime: thinkingStartTime,
                    streamingState: streamingState,
                    isSelected: isSelected,
                    foldState: foldState,
                    onSelectToggle: { onSelectToggle(turn) },
                    onEditBegin: { onEditBegin(turn) },
                    onEditEnd: { onEditEnd(turn) },
                    onDismissSelection: onDismissSelection,
                    onEditSave: { text in onEditSave(turn, text) },
                    onEditAndResend: { text in onEditAndResend(turn, text) },
                    onRetry: { onRetryTurn(turn) },
                    onDelete: { onDeleteTurn(turn) },
                    onToggleReasoning: { onToggleReasoning(turn.id) },
                    onToggleToolGroup: { onToggleToolGroup(turn.id) },
                    onToggleShowAllTools: { onToggleShowAllTools(turn.id) },
                    onToggleToolCall: { idx in onToggleToolCall(turn.id, idx) }
                )

            case .generatingStatus(let statusText, let startDate):
                HStack(spacing: 0) {
                    ThinkingStatusView(
                        statusText: statusText,
                        startDate: startDate,
                        theme: theme,
                        isPaused: false
                    )
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)

                    Spacer(minLength: 16)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onDismissSelection()
                        }
                }
                .frame(width: rowAvailableWidth, alignment: .leading)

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
            }
        }
        .transaction { transaction in
            transaction.animation = nil
        }
        .environment(\.chatCellLayoutInvalidator, onIntrinsicLayoutInvalidated)
        .environment(\.chatAttachmentPreviewer, onPreviewAttachment)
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
    private(set) var currentRowId: String = ""
    private(set) var currentStateKey: String = ""
    private(set) var isActiveGeneratingRow: Bool = false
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
        let h = max(28, ceil(fitted.height) + 12)
        cachedMeasuredHeight = h
        cachedMeasuredKey = key
        hc.syncMeasuredHeight(max(0, h - 12))
        if !isActiveGeneratingRow {
            hc.shouldMeasureInLayoutSubviews = false
            onMeasuredHeight?(currentRowId, currentStateKey, h)
        }
        return CGSize(width: effectiveCellWidth, height: h)
    }

    func measuredCellHeight(availableWidth: CGFloat) -> CGFloat {
        guard let hc = hostingController else { return bounds.height }
        let fitted = hc.sizeThatFits(in: CGSize(width: max(260, availableWidth), height: CGFloat.greatestFiniteMagnitude))
        let h = max(28, ceil(fitted.height) + 12)
        cachedMeasuredHeight = h
        cachedMeasuredKey = "\(currentRowId)|\(currentStateKey)|\(Int(round(availableWidth)))"
        hc.syncMeasuredHeight(max(0, h - 12))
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
        parentController: UIViewController
    ) {
        let rowChanged = (currentRowId != rowId)
        let stateChanged = (currentStateKey != stateKey)
        currentRowId = rowId
        currentStateKey = stateKey
        self.isActiveGeneratingRow = isActiveGeneratingRow
        cachedRowAvailableWidth = rowAvailableWidth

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
            hc.shouldMeasureInLayoutSubviews = (premeasuredHeight == nil) && !isActiveGeneratingRow
            if !isActiveGeneratingRow, let premeasuredHeight {
                hc.syncMeasuredHeight(max(0, premeasuredHeight - 12))
            } else if rowChanged {
                hc.resetMeasuredHeight()
            }
            hc.rootView = rootView
            if premeasuredHeight == nil || isActiveGeneratingRow {
                hc.view.invalidateIntrinsicContentSize()
            }
            if rowChanged || stateChanged || isActiveGeneratingRow || premeasuredHeight == nil {
                hc.view.setNeedsLayout()
            }
        } else {
            let hc = SizingHostingController(rootView: rootView)
            hc.sizingOptions = [.intrinsicContentSize]
            hc.shouldMeasureInLayoutSubviews = (premeasuredHeight == nil) && !isActiveGeneratingRow
            if !isActiveGeneratingRow, let premeasuredHeight {
                hc.syncMeasuredHeight(max(0, premeasuredHeight - 12))
            }
            hc.view.backgroundColor = .clear
            hc.view.clipsToBounds = false
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            hc.view.setContentHuggingPriority(.required, for: .vertical)
            hc.view.setContentCompressionResistancePriority(.required, for: .vertical)

            parentController.addChild(hc)
            contentView.addSubview(hc.view)

            let bottomConstraint = hc.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
            bottomConstraint.priority = UILayoutPriority(750)

            NSLayoutConstraint.activate([
                hc.view.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
                hc.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
                hc.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
                bottomConstraint
            ])

            hc.didMove(toParent: parentController)
            hc.onIdealHeightChanged = { [weak self] idealHeight in
                guard let self else { return }
                self.onCellIdealHeightChanged?(self, idealHeight + 12)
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
    let selectedTurnId: String?
    let scrollToBottomTrigger: Int
    let scrollToSelectedMenuTrigger: Int
    let streamingState: StreamingTurnState
    let inspectorBridge: ChatTableInspectorBridge
    let onAutoFollowChanged: (Bool) -> Void
    let onUserScrollingChanged: (Bool) -> Void
    let onSelectToggle: (MessageDisplayTurn) -> Void
    let onEditBegin: (MessageDisplayTurn) -> Void
    let onEditEnd: (MessageDisplayTurn) -> Void
    let onDismissSelection: () -> Void
    let onEditSave: (MessageDisplayTurn, String) -> Void
    let onEditAndResend: (MessageDisplayTurn, String) -> Void
    let onRetryTurn: (MessageDisplayTurn) -> Void
    let onDeleteTurn: (MessageDisplayTurn) -> Void
    let onRetryLastFromError: () -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void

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
    private var rows: [ChatListRowItem] = []
    private var theme: AppThemePalette = SoftThemePreset.warmOat.palette
    private var isGenerating: Bool = false
    private var autoFollowOutput: Bool = true
    private var editingTurnId: String? = nil
    private var selectedTurnId: String? = nil
    private var lastScrollToBottomTrigger: Int = 0
    private var lastScrollToSelectedMenuTrigger: Int = 0
    private var streamingState: StreamingTurnState?
    private var foldStatesByConversation: [String: [String: TurnFoldState]] = [:]
    private var prewarmedTurnIds: Set<String> = []

    private var onAutoFollowChanged: ((Bool) -> Void)?
    private var onUserScrollingChanged: ((Bool) -> Void)?
    private var onSelectToggle: ((MessageDisplayTurn) -> Void)?
    private var onEditBegin: ((MessageDisplayTurn) -> Void)?
    private var onEditEnd: ((MessageDisplayTurn) -> Void)?
    private var onDismissSelection: (() -> Void)?
    private var onEditSave: ((MessageDisplayTurn, String) -> Void)?
    private var onEditAndResend: ((MessageDisplayTurn, String) -> Void)?
    private var onRetryTurn: ((MessageDisplayTurn) -> Void)?
    private var onDeleteTurn: ((MessageDisplayTurn) -> Void)?
    private var onRetryLastFromError: (() -> Void)?
    private var onPreviewAttachment: ((ChatAttachment) -> Void)?

    private var didPerformInitialPlacement: Bool = false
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
    private var premeasureHostingController: UIHostingController<ChatRowHostedView>? = nil
    private var hasScheduledIdlePremeasure: Bool = false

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
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantPlain)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.assistantRich)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.generatingStatus)
        tableView.register(ChatHostingTableViewCell.self, forCellReuseIdentifier: ChatCellReuseKind.errorBanner)

        let emptyAreaTap = UITapGestureRecognizer(target: self, action: #selector(handleEmptyBackgroundTap))
        emptyAreaTap.cancelsTouchesInView = false
        emptyAreaTap.delegate = self
        tableView.addGestureRecognizer(emptyAreaTap)

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let nc = NotificationCenter.default
        let showObs = nc.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleKeyboardDidShow()
            }
        }
        keyboardObservers = [showObs]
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
        .receive(on: DispatchQueue.main)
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

        let now = CACurrentMediaTime()
        if now - lastStreamingBatchLayoutTime >= 0.032 {
            let lastIp = IndexPath(row: rows.count - 1, section: 0)
            if let cell = tableView.cellForRow(at: lastIp) as? ChatHostingTableViewCell {
                cell.invalidateActiveMeasurement()
                let targetHeight = cell.measuredCellHeight(availableWidth: rowAvailableWidth)
                if abs(cell.bounds.height - targetHeight) > 0.5 {
                    lastStreamingBatchLayoutTime = now
                    isApplyingBatchLayout = true
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    UIView.performWithoutAnimation {
                        tableView.beginUpdates()
                        tableView.endUpdates()
                        tableView.layoutIfNeeded()
                    }
                    CATransaction.commit()
                    isApplyingBatchLayout = false
                }
            }
        }

        let targetY = exactBottomOffset()
        let currentY = tableView.contentOffset.y
        let gap = targetY - currentY
        guard gap > 0.5 else { return }

        if gap > 520 {
            setContentOffsetProgrammatically(targetY - 220)
        } else {
            let step = min(gap, max(1.5, gap * 0.24))
            setContentOffsetProgrammatically(currentY + step)
        }
    }

    private func scheduleStreamingAutoFollowPass() {
        guard isGenerating, autoFollowOutput, !isUserInteracting else { return }
        guard didPerformInitialPlacement, tableView.window != nil, !rows.isEmpty else { return }
        updateAutoScrollDisplayLinkState()
        guard !hasScheduledStreamingFollow else { return }
        hasScheduledStreamingFollow = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasScheduledStreamingFollow = false
            guard self.isGenerating, self.autoFollowOutput, !self.isUserInteracting, !self.rows.isEmpty else { return }
            self.performStreamingFollowSync()
        }
    }

    private func performStreamingFollowSync() {
        guard didPerformInitialPlacement, tableView.window != nil, !rows.isEmpty else { return }
        let lastIp = IndexPath(row: rows.count - 1, section: 0)
        let now = CACurrentMediaTime()

        if let cell = tableView.cellForRow(at: lastIp) as? ChatHostingTableViewCell {
            cell.invalidateActiveMeasurement()
            let targetHeight = cell.measuredCellHeight(availableWidth: rowAvailableWidth)
            if abs(cell.bounds.height - targetHeight) > 0.5,
               now - lastStreamingBatchLayoutTime >= 0.032 {
                lastStreamingBatchLayoutTime = now
                isApplyingBatchLayout = true
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                UIView.performWithoutAnimation {
                    tableView.beginUpdates()
                    tableView.endUpdates()
                    tableView.layoutIfNeeded()
                }
                CATransaction.commit()
                isApplyingBatchLayout = false
            }
        } else if now - lastStreamingBatchLayoutTime >= 0.032 {
            lastStreamingBatchLayoutTime = now
            isProgrammaticOffsetChange = true
            tableView.scrollToRow(at: lastIp, at: .bottom, animated: false)
            tableView.layoutIfNeeded()
            isProgrammaticOffsetChange = false
        }

        updateAutoScrollDisplayLinkState()
    }

    private func prewarmMarkdownRows(_ indices: [Int]) {
        let currentTheme = theme
        var contents: [String] = []
        for idx in indices where idx >= 0 && idx < rows.count {
            if case .turn(let turn, let isActiveGenerating, _, _, _, _, _) = rows[idx],
               !isActiveGenerating,
               turn.role == .assistant {
                let trimmed = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, prewarmedTurnIds.insert(turn.id).inserted {
                    contents.append(turn.content)
                }
            }
        }
        guard !contents.isEmpty else { return }
        Self.markdownPrewarmQueue.async {
            for content in contents {
                MarkdownRenderCache.shared.prewarm(content: content, theme: currentTheme)
            }
        }
    }

    private func foldState(for turnId: String) -> TurnFoldState {
        foldStatesByConversation[conversationId]?[turnId] ?? TurnFoldState()
    }

    private func stateKey(for item: ChatListRowItem) -> String {
        switch item {
        case .turn(let turn, _, let isSelected, _, _, _, _):
            let isEditingRow = (editingTurnId == turn.id)
            return "\(isSelected ? 1 : 0)|\(isEditingRow ? 1 : 0)|\(foldState(for: turn.id).cacheFingerprint)"
        case .generatingStatus, .errorBanner:
            return "0"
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

        guard let rowIndex = rows.firstIndex(where: { $0.turnId == turnId }) else { return }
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
                configureCell(cell, with: item)
                cell.forceSyncLayout(availableWidth: rowAvailableWidth)
                let measured = cell.measuredCellHeight(availableWidth: rowAvailableWidth)
                ChatRowHeightCache.shared.store(
                    measured,
                    conversationId: conversationId,
                    rowId: item.id,
                    width: rowAvailableWidth,
                    stateKey: stateKey(for: item)
                )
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

    @objc private func handleEmptyBackgroundTap() {
        onDismissSelection?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: tableView)
        return tableView.indexPathForRow(at: point) == nil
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
                    if let chatCell = cell as? ChatHostingTableViewCell,
                       let ip = tableView.indexPath(for: chatCell),
                       ip.row < rows.count {
                        configureCell(chatCell, with: rows[ip.row])
                    }
                }
                tableView.beginUpdates()
                tableView.endUpdates()
                if autoFollowOutput && !isUserInteracting {
                    scrollToBottomImmediate()
                }
            }
        } else if heightChanged && autoFollowOutput && !isUserInteracting && !isAnimatingToBottom && editingTurnId == nil && selectedTurnId == nil {
            scrollToBottomImmediate()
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
        let previousSelectedTurnId = self.selectedTurnId
        let triggerChanged = (!isInitialMount && props.scrollToBottomTrigger != self.lastScrollToBottomTrigger)
        let locateMenuChanged = (!isInitialMount && props.scrollToSelectedMenuTrigger != self.lastScrollToSelectedMenuTrigger)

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
        self.selectedTurnId = props.selectedTurnId
        self.lastScrollToBottomTrigger = props.scrollToBottomTrigger
        self.lastScrollToSelectedMenuTrigger = props.scrollToSelectedMenuTrigger
        self.streamingState = props.streamingState
        bindStreamingStateIfNeeded(props.streamingState)
        updateAutoScrollDisplayLinkState()

        self.onAutoFollowChanged = props.onAutoFollowChanged
        self.onUserScrollingChanged = props.onUserScrollingChanged
        self.onSelectToggle = props.onSelectToggle
        self.onEditBegin = props.onEditBegin
        self.onEditEnd = props.onEditEnd
        self.onDismissSelection = props.onDismissSelection
        self.onEditSave = props.onEditSave
        self.onEditAndResend = props.onEditAndResend
        self.onRetryTurn = props.onRetryTurn
        self.onDeleteTurn = props.onDeleteTurn
        self.onRetryLastFromError = props.onRetryLastFromError
        self.onPreviewAttachment = props.onPreviewAttachment

        tableView.keyboardDismissMode = (props.editingTurnId == nil) ? .interactive : .none

        if isInitialMount {
            self.rows = props.rows
            return
        }

        if conversationSwitched {
            self.prewarmedTurnIds.removeAll(keepingCapacity: true)
            self.rows = props.rows
            didPerformInitialPlacement = false
            if tableView.bounds.width > 40 && tableView.bounds.height > 40 {
                didPerformInitialPlacement = true
                performInitialPlacement()
            } else {
                tableView.reloadData()
            }
            return
        }

        applyRowDiff(from: previousRows, to: props.rows, previousSelectedTurnId: previousSelectedTurnId)

        if triggerChanged {
            scrollToBottomRequestedByUser()
        } else if locateMenuChanged {
            scrollToSelectedTurnMenu()
        }
    }

    private func applyRowDiff(
        from oldRows: [ChatListRowItem],
        to newRows: [ChatListRowItem],
        previousSelectedTurnId: String?
    ) {
        guard oldRows != newRows else { return }
        self.rows = newRows

        guard didPerformInitialPlacement, tableView.window != nil else {
            tableView.reloadData()
            return
        }

        let oldIds = oldRows.map(\.id)
        let newIds = newRows.map(\.id)

        if oldIds == newIds {
            var revealSelectedBottomIP: IndexPath? = nil
            if let newSel = selectedTurnId, newSel != previousSelectedTurnId,
               let selIdx = newRows.firstIndex(where: { $0.turnId == newSel }) {
                let selIp = IndexPath(row: selIdx, section: 0)
                if tableView.indexPathsForVisibleRows?.contains(selIp) == true {
                    let oldRect = tableView.rectForRow(at: selIp)
                    let visibleBottom = tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
                    if oldRect.maxY >= visibleBottom - 20 && oldRect.maxY <= visibleBottom + 24 {
                        revealSelectedBottomIP = selIp
                    }
                }
            }

            var changedVisibleCells: [ChatHostingTableViewCell] = []
            UIView.performWithoutAnimation {
                isApplyingBatchLayout = true
                for i in newRows.indices where oldRows[i] != newRows[i] {
                    let ip = IndexPath(row: i, section: 0)
                    if let cell = tableView.cellForRow(at: ip) as? ChatHostingTableViewCell {
                        configureCell(cell, with: newRows[i])
                        cell.forceSyncLayout(availableWidth: rowAvailableWidth)
                        changedVisibleCells.append(cell)
                    }
                }
                isApplyingBatchLayout = false
            }
            if !changedVisibleCells.isEmpty {
                performSeamlessCellHeightBatchUpdate(forceRevealLastRow: false, revealSelectedBottomIP: revealSelectedBottomIP)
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
                for i in 0..<oldIds.count where oldRows[i] != newRows[i] {
                    let ip = IndexPath(row: i, section: 0)
                    if let cell = tableView.cellForRow(at: ip) as? ChatHostingTableViewCell {
                        configureCell(cell, with: newRows[i])
                        cell.forceSyncLayout(availableWidth: rowAvailableWidth)
                    }
                }
                tableView.insertRows(at: insertedPaths, with: .none)
                tableView.layoutIfNeeded()
                if autoFollowOutput && !isUserInteracting {
                    scrollToBottomImmediate()
                }
            }
            CATransaction.commit()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            isApplyingBatchLayout = true
            defer { isApplyingBatchLayout = false }
            tableView.reloadData()
            tableView.layoutIfNeeded()
            if autoFollowOutput && !isUserInteracting && !newRows.isEmpty {
                scrollToBottomImmediate()
            } else {
                clampOffsetIfNeeded()
            }
        }
        CATransaction.commit()
    }

    private func performInitialPlacement() {
        guard !rows.isEmpty else {
            tableView.reloadData()
            return
        }

        let latestUserRow = rows.lastIndex(where: { item in
            if case .turn(let turn, _, _, _, _, _, _) = item {
                return turn.role == .user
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
            let startIdx = max(0, targetRow - 6)
            let endIdx = min(rows.count, targetRow + 12)
            prewarmMarkdownRows(Array(startIdx..<endIdx))
        } else {
            let startIdx = max(0, rows.count - 16)
            prewarmMarkdownRows(Array(startIdx..<rows.count).reversed())
        }
        scheduleIdlePremeasurePass()
    }

    private var rowAvailableWidth: CGFloat {
        let baseWidth = tableView.bounds.width > 40 ? tableView.bounds.width : UIScreen.main.bounds.width
        return max(260, baseWidth - 20)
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
        if let firstIntersecting = visible.first(where: { tableView.rectForRow(at: $0).maxY > topEdge + 1 }) {
            return firstIntersecting
        }
        return visible.first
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

    private func scrollToSelectedTurnMenu() {
        guard let selId = selectedTurnId,
              let rowIdx = rows.firstIndex(where: { $0.turnId == selId }),
              !rows.isEmpty,
              tableView.bounds.height > 20 else { return }

        isAnimatingToBottom = false
        if autoFollowOutput {
            autoFollowOutput = false
            stopAutoScrollDisplayLink()
            onAutoFollowChanged?(false)
        }
        reportUserScrolling(false)

        let ip = IndexPath(row: rowIdx, section: 0)
        if tableView.indexPathsForVisibleRows?.contains(ip) != true {
            isProgrammaticOffsetChange = true
            tableView.scrollToRow(at: ip, at: .bottom, animated: false)
            tableView.layoutIfNeeded()
            isProgrammaticOffsetChange = false
        }

        let rowRect = tableView.rectForRow(at: ip)
        let visibleBottom = tableView.bounds.height - tableView.adjustedContentInset.bottom - 14
        let targetY = rowRect.maxY - visibleBottom
        let minOffset = -tableView.adjustedContentInset.top
        let maxOffset = exactBottomOffset()
        let clampedY = max(minOffset, min(maxOffset, targetY))

        if abs(tableView.contentOffset.y - clampedY) > 1 {
            isProgrammaticOffsetChange = true
            tableView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                self?.isProgrammaticOffsetChange = false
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

    private func performSeamlessCellHeightBatchUpdate(
        forceRevealLastRow: Bool,
        revealSelectedBottomIP: IndexPath? = nil
    ) {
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
                scrollToBottomImmediate()
            } else if let anchorIP, let oldScreenTop = anchorOldScreenTop, anchorIP.row < rows.count {
                let newMinY = tableView.rectForRow(at: anchorIP).minY
                let targetY = newMinY - oldScreenTop
                let minOffset = -tableView.adjustedContentInset.top
                let maxOffset = exactBottomOffset()
                setContentOffsetProgrammatically(max(minOffset, min(maxOffset, targetY)))
            }

            if !shouldPinBottom, let revealIP = revealSelectedBottomIP, revealIP.row < rows.count {
                let newRowRect = tableView.rectForRow(at: revealIP)
                let visibleBottom = tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
                if newRowRect.maxY > visibleBottom - 8 {
                    let delta = newRowRect.maxY - (visibleBottom - 8)
                    let targetY = min(exactBottomOffset(), tableView.contentOffset.y + delta)
                    setContentOffsetProgrammatically(targetY)
                }
            }
        }
        CATransaction.commit()
    }

    private func makeHostedView(
        for item: ChatListRowItem,
        width: CGFloat,
        streaming: StreamingTurnState,
        onIntrinsicInvalidated: @escaping () -> Void
    ) -> ChatRowHostedView {
        let itemFoldState: TurnFoldState = item.turnId.map { foldState(for: $0) } ?? TurnFoldState()
        return ChatRowHostedView(
            item: item,
            theme: theme,
            rowAvailableWidth: width,
            streamingState: streaming,
            foldState: itemFoldState,
            onSelectToggle: { [weak self] turn in self?.onSelectToggle?(turn) },
            onEditBegin: { [weak self] turn in self?.onEditBegin?(turn) },
            onEditEnd: { [weak self] turn in self?.onEditEnd?(turn) },
            onDismissSelection: { [weak self] in self?.onDismissSelection?() },
            onEditSave: { [weak self] turn, text in self?.onEditSave?(turn, text) },
            onEditAndResend: { [weak self] turn, text in self?.onEditAndResend?(turn, text) },
            onRetryTurn: { [weak self] turn in self?.onRetryTurn?(turn) },
            onDeleteTurn: { [weak self] turn in self?.onDeleteTurn?(turn) },
            onRetryLastFromError: { [weak self] in self?.onRetryLastFromError?() },
            onToggleReasoning: { [weak self] turnId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    state.isReasoningExpanded.toggle()
                }
            },
            onToggleToolGroup: { [weak self] turnId in
                self?.performFoldUpdate(forTurnId: turnId) { state in
                    if state.isToolGroupExpanded {
                        state.isShowingAllToolCalls = false
                    }
                    state.isToolGroupExpanded.toggle()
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
            onPreviewAttachment: { [weak self] att in self?.onPreviewAttachment?(att) },
            onIntrinsicLayoutInvalidated: onIntrinsicInvalidated
        )
    }

    private func scheduleIdlePremeasurePass() {
        guard didPerformInitialPlacement,
              !isUserInteracting,
              !isGenerating,
              editingTurnId == nil,
              tableView.window != nil,
              !rows.isEmpty,
              !hasScheduledIdlePremeasure else { return }
        hasScheduledIdlePremeasure = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            guard let self else { return }
            self.hasScheduledIdlePremeasure = false
            self.premeasureNextIdleRow()
        }
    }

    private func premeasureNextIdleRow() {
        guard didPerformInitialPlacement,
              !isUserInteracting,
              !isGenerating,
              editingTurnId == nil,
              tableView.window != nil,
              !rows.isEmpty,
              let streaming = streamingState else { return }

        let visibleRows = (tableView.indexPathsForVisibleRows ?? []).map(\.row)
        let centerRow = visibleRows.isEmpty ? max(0, rows.count - 1) : (visibleRows.min()! + visibleRows.max()!) / 2
        let width = rowAvailableWidth

        var candidateIndices: [Int] = []
        candidateIndices.reserveCapacity(rows.count)
        let maxOffset = max(centerRow, rows.count - 1 - centerRow)
        for offset in 0...maxOffset {
            let up = centerRow - offset
            if up >= 0 && up < rows.count { candidateIndices.append(up) }
            if offset > 0 {
                let down = centerRow + offset
                if down >= 0 && down < rows.count { candidateIndices.append(down) }
            }
        }

        for idx in candidateIndices {
            let item = rows[idx]
            if case .turn(_, let isActiveGenerating, _, _, _, _, _) = item, isActiveGenerating {
                continue
            }
            if let turnId = item.turnId, turnId == editingTurnId {
                continue
            }
            let key = stateKey(for: item)
            if ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) != nil {
                continue
            }

            let rootView = makeHostedView(for: item, width: width, streaming: streaming, onIntrinsicInvalidated: {})
            let hc: UIHostingController<ChatRowHostedView>
            if let existing = premeasureHostingController {
                existing.rootView = rootView
                hc = existing
            } else {
                let created = UIHostingController(rootView: rootView)
                premeasureHostingController = created
                hc = created
            }
            hc.view.bounds = CGRect(x: 0, y: 0, width: width, height: 1000)
            let fitted = hc.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            let measured = max(28, ceil(fitted.height) + 12)
            ChatRowHeightCache.shared.store(
                measured,
                conversationId: conversationId,
                rowId: item.id,
                width: width,
                stateKey: key
            )
            prewarmMarkdownRows([idx])
            scheduleIdlePremeasurePass()
            return
        }
    }

    private func configureCell(_ cell: ChatHostingTableViewCell, with item: ChatListRowItem) {
        guard let streaming = streamingState else { return }
        let width = rowAvailableWidth
        let itemStateKey = stateKey(for: item)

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
            if case .turn(_, let isActiveGenerating, _, _, _, _, _) = item {
                return isActiveGenerating
            }
            return false
        }()

        let premeasured = isActiveRow ? nil : ChatRowHeightCache.shared.height(
            conversationId: conversationId,
            rowId: item.id,
            width: width,
            stateKey: itemStateKey
        )

        cell.configure(
            rootView: rootView,
            rowId: item.id,
            stateKey: itemStateKey,
            isActiveGeneratingRow: isActiveRow,
            premeasuredHeight: premeasured,
            rowAvailableWidth: width,
            parentController: self
        )
    }

    // MARK: - UITableViewDataSource, UITableViewDelegate & Prefetching

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row < rows.count else { return UITableView.automaticDimension }
        let item = rows[indexPath.row]
        if case .turn(_, let isActiveGenerating, _, _, _, _, _) = item, isActiveGenerating {
            return UITableView.automaticDimension
        }
        if let turnId = item.turnId, turnId == editingTurnId {
            return UITableView.automaticDimension
        }
        let width = rowAvailableWidth
        let key = stateKey(for: item)
        if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
            return cached
        }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row < rows.count else { return 64 }
        let item = rows[indexPath.row]
        let width = rowAvailableWidth
        let key = stateKey(for: item)
        if let cached = ChatRowHeightCache.shared.height(conversationId: conversationId, rowId: item.id, width: width, stateKey: key) {
            return cached
        }
        let fs = item.turnId.map { foldState(for: $0) } ?? TurnFoldState()
        return ChatRowHeightCache.estimate(for: item, rowWidth: width, foldState: fs)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.row < rows.count else {
            return UITableViewCell()
        }
        let item = rows[indexPath.row]
        let reuseId = ChatCellReuseKind.identifier(for: item)
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: reuseId,
            for: indexPath
        ) as? ChatHostingTableViewCell else {
            return UITableViewCell()
        }
        configureCell(cell, with: item)
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard let chatCell = cell as? ChatHostingTableViewCell, indexPath.row < rows.count else { return }
        let item = rows[indexPath.row]
        if chatCell.isActiveGeneratingRow || (item.turnId != nil && item.turnId == editingTurnId) {
            return
        }
        let heightToStore = chatCell.cachedMeasuredHeight ?? chatCell.bounds.height
        if heightToStore > 16 {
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

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticOffsetChange, !isAnimatingToBottom, didPerformInitialPlacement else { return }
        let distanceFromBottom = exactBottomOffset() - scrollView.contentOffset.y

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
        scheduleIdlePremeasurePass()
    }

    // MARK: - 诊断报告生成

    func buildDiagnosticsReport(selectedTurnId: String?) -> String {
        var lines: [String] = [
            "OpenMCP 对话布局诊断报告 (UIKit 原生表格引擎)",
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
            lines.append("[\(ip.row + 1)/\(rows.count)] \(item.id.prefix(16)) frame=(x=\(String(format: "%.1f", rect.minX)), y=\(String(format: "%.1f", rect.minY)), w=\(String(format: "%.1f", rect.width)), h=\(String(format: "%.1f", rect.height)))")
            if let prev = prevRect {
                lines.append("  与上一行物理间距：\(String(format: "%.1f", rect.minY - prev.maxY)) pt (含上下各 6pt 边距共 12pt)")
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
