import SwiftUI
import UIKit
import WebKit

struct WorkspaceFilesSheet: View {
    private enum WorkspaceScope: String, CaseIterable {
        case current = "当前对话"
        case others = "其他对话"
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workspace = LocalWorkspaceManager.shared
    @ObservedObject private var storage = DataStorage.shared

    let conversationId: String
    let theme: AppThemePalette
    var onAttachFile: ((ChatAttachment) -> Void)? = nil

    @State private var scope: WorkspaceScope = .current
    @State private var searchQuery: String = ""
    @State private var showingImporter: Bool = false
    @State private var showingNewFileAlert: Bool = false
    @State private var newFileName: String = ""
    @State private var editingFile: WorkspaceFileItem? = nil
    @State private var renamingFile: WorkspaceFileItem? = nil
    @State private var renamePathText: String = ""
    @State private var deletingFile: WorkspaceFileItem? = nil
    @State private var errorMessage: String? = nil

    private var currentFiles: [WorkspaceFileItem] {
        workspace.files(for: conversationId)
    }

    private var filteredCurrentFiles: [WorkspaceFileItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return currentFiles }
        return currentFiles.filter {
            $0.relativePath.lowercased().contains(q) || $0.name.lowercased().contains(q)
        }
    }

    private var filteredOtherGroups: [WorkspaceConversationGroup] {
        let groups = workspace.otherWorkspaceGroups(
            excluding: conversationId,
            conversations: storage.conversations
        )
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return groups }
        return groups.compactMap { group in
            let matched = group.files.filter {
                $0.relativePath.lowercased().contains(q) ||
                $0.name.lowercased().contains(q) ||
                group.title.lowercased().contains(q)
            }
            guard !matched.isEmpty else { return nil }
            return WorkspaceConversationGroup(
                conversationId: group.conversationId,
                title: group.title,
                files: matched
            )
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    Picker("工作区范围", selection: $scope) {
                        ForEach(WorkspaceScope.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    searchBar
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 8)

                    if scope == .current {
                        if filteredCurrentFiles.isEmpty {
                            currentEmptyView
                        } else {
                            List {
                                ForEach(filteredCurrentFiles) { item in
                                    fileRow(item, isFromOtherConversation: false)
                                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                        .listRowSeparator(.hidden)
                                        .listRowBackground(Color.clear)
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button {
                                                withTransaction(Transaction(animation: nil)) {
                                                    deletingFile = item
                                                }
                                            } label: {
                                                Label("删除", systemImage: "trash")
                                            }
                                            .tint(theme.isDark ? Color(red: 0.78, green: 0.24, blue: 0.29) : Color(red: 0.76, green: 0.12, blue: 0.16))

                                            Button {
                                                renamePathText = item.relativePath
                                                renamingFile = item
                                            } label: {
                                                Label("重命名", systemImage: "pencil")
                                            }
                                            .tint(theme.accent)
                                        }
                                        .contextMenu {
                                            Button {
                                                editingFile = item
                                            } label: {
                                                Label("打开 / 编辑", systemImage: "doc.text")
                                            }

                                            if let onAttachFile {
                                                Button {
                                                    onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: item, conversationId: conversationId))
                                                    dismiss()
                                                } label: {
                                                    Label("引用到当前对话", systemImage: "paperclip")
                                                }
                                            }

                                            Button {
                                                renamePathText = item.relativePath
                                                renamingFile = item
                                            } label: {
                                                Label("重命名", systemImage: "pencil")
                                            }

                                            Button(role: .destructive) {
                                                deletingFile = item
                                            } label: {
                                                Label("删除", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                            .listStyle(.plain)
                            .scrollContentBackground(.hidden)
                        }
                    } else {
                        otherWorkspacesContent
                    }
                }
            }
            .navigationTitle("本地文件工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if scope == .current {
                        Menu {
                            Button {
                                showingImporter = true
                            } label: {
                                Label("导入本地文件", systemImage: "square.and.arrow.down")
                            }

                            Button {
                                newFileName = ""
                                showingNewFileAlert = true
                            } label: {
                                Label("新建空白文件", systemImage: "doc.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.accent)
                        }
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                workspace.refreshFiles(for: conversationId)
                workspace.refreshAllWorkspaces(knownConversationIds: storage.conversations.map(\.id))
            }
            .onChange(of: scope) { newScope in
                if newScope == .others {
                    workspace.refreshAllWorkspaces(knownConversationIds: storage.conversations.map(\.id))
                } else {
                    workspace.refreshFiles(for: conversationId)
                }
            }
            .sheet(isPresented: $showingImporter) {
                DocumentFilePicker { urls in
                    for url in urls {
                        if let att = AttachmentProcessor.processFileURLToWorkspace(url, conversationId: conversationId),
                           let onAttachFile {
                            onAttachFile(att)
                        }
                    }
                }
            }
            .sheet(item: $editingFile) { file in
                WorkspaceFileEditorSheet(
                    item: file,
                    currentConversationId: conversationId,
                    theme: theme,
                    onAttachFile: onAttachFile
                )
            }
            .alert("新建本地文件", isPresented: $showingNewFileAlert) {
                TextField("例如 script.py", text: $newFileName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let trimmed = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    do {
                        let normalized = try workspace.normalizeRelativePath(trimmed)
                        if workspace.item(for: normalized, conversationId: conversationId) != nil {
                            errorMessage = "文件「\(normalized)」已存在，请直接点击打开编辑或更换文件名。"
                            return
                        }
                        let created = try workspace.saveFile(
                            relativePath: normalized,
                            content: "",
                            conversationId: conversationId
                        )
                        editingFile = created
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } message: {
                Text("输入相对文件路径或文件名（仅保存在当前对话）")
            }
            .alert("重命名文件", isPresented: Binding(
                get: { renamingFile != nil },
                set: { if !$0 { renamingFile = nil } }
            )) {
                TextField("新文件名或路径", text: $renamePathText)
                Button("取消", role: .cancel) {
                    renamingFile = nil
                }
                Button("确定") {
                    guard let target = renamingFile else { return }
                    renamingFile = nil
                    do {
                        try workspace.renameFile(
                            from: target.relativePath,
                            to: renamePathText,
                            conversationId: target.conversationId ?? conversationId
                        )
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("确认删除文件？", isPresented: Binding(
                get: { deletingFile != nil },
                set: { if !$0 { deletingFile = nil } }
            )) {
                Button("取消", role: .cancel) {
                    deletingFile = nil
                }
                Button("删除", role: .destructive) {
                    guard let target = deletingFile else { return }
                    deletingFile = nil
                    do {
                        try workspace.deleteFile(
                            relativePath: target.relativePath,
                            conversationId: target.conversationId
                        )
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } message: {
                Text("将从本地工作区永久删除「\(deletingFile?.relativePath ?? "")」。")
            }
            .alert("操作失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var otherWorkspacesContent: some View {
        let groups = filteredOtherGroups
        if groups.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "folder.badge.questionmark")
                    .font(.system(size: 34))
                    .foregroundColor(theme.mutedText)
                Text(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "其他对话暂无本地文件" : "未找到匹配的文件")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(theme.primaryText)
                Text("各对话的工作区默认相互隔离；当其他对话生成或上传过文件时，可在此手动引用到当前对话。")
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Spacer()
            }
        } else {
            List {
                Text("各对话工作区默认相互隔离，点击「引用」可将目标文件复制到当前对话工作区并附带引用。")
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.secondaryText)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                ForEach(groups) { group in
                    Section {
                        ForEach(group.files) { item in
                            fileRow(item, isFromOtherConversation: true)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    Button {
                                        editingFile = item
                                    } label: {
                                        Label("查看内容", systemImage: "doc.text")
                                    }

                                    Button {
                                        importAndAttachFromOtherWorkspace(item)
                                    } label: {
                                        Label("引入并引用到当前对话", systemImage: "paperclip")
                                    }

                                    Button(role: .destructive) {
                                        deletingFile = item
                                    } label: {
                                        Label("删除原文件", systemImage: "trash")
                                    }
                                }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: group.conversationId == nil ? "tray.full" : "bubble.left.and.bubble.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.accent)
                            Text(group.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(theme.secondaryText)
                                .lineLimit(1)
                            Spacer()
                            Text("\(group.files.count) 个文件")
                                .font(.system(size: 11, design: .rounded))
                                .foregroundColor(theme.mutedText)
                        }
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func importAndAttachFromOtherWorkspace(_ item: WorkspaceFileItem) {
        do {
            let imported = try workspace.importFileFromOtherWorkspace(item, into: conversationId)
            if let onAttachFile {
                onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: imported, conversationId: conversationId))
                dismiss()
            } else {
                scope = .current
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundColor(theme.mutedText)
            TextField(scope == .current ? "搜索当前对话文件..." : "搜索其他对话文件名或标题...", text: $searchQuery)
                .font(.system(size: 13.5))
                .foregroundColor(theme.primaryText)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(theme.mutedText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var currentEmptyView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "folder")
                .font(.system(size: 34))
                .foregroundColor(theme.mutedText)
            Text(currentFiles.isEmpty ? "当前对话工作区暂无文件" : "未找到匹配的文件")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.primaryText)
            Text("不同对话的文件默认相互隔离；本对话上传或生成的代码会存放在此处，也可从「其他对话」手动引用。")
                .font(.system(size: 12.5))
                .foregroundColor(theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            HStack(spacing: 10) {
                Button {
                    showingImporter = true
                } label: {
                    Label("导入文件", systemImage: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(theme.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    newFileName = ""
                    showingNewFileAlert = true
                } label: {
                    Label("新建文件", systemImage: "doc.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
            Spacer()
        }
    }

    private func fileRow(_ item: WorkspaceFileItem, isFromOtherConversation: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                editingFile = item
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(theme.accent.opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: item.iconName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.relativePath)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(theme.primaryText)
                            .lineLimit(1)
                        Text(item.metadataSummary)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundColor(theme.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isFromOtherConversation {
                Button {
                    importAndAttachFromOtherWorkspace(item)
                } label: {
                    Text(onAttachFile == nil ? "引入" : "引用")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else if let onAttachFile {
                Button {
                    onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: item, conversationId: conversationId))
                    dismiss()
                } label: {
                    Text("引用")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }
}

enum WebPreviewKind: Equatable {
    case svg
    case html

    static func detect(fileName: String, content: String = "") -> WebPreviewKind? {
        let lower = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(".svg") || lower.hasSuffix(".svgz") {
            return .svg
        }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") || lower.hasSuffix(".xhtml") {
            return .html
        }
        let head = String(content.prefix(512)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg")) {
            return .svg
        }
        return nil
    }
}

struct WebContentPreviewView: UIViewRepresentable {
    let kind: WebPreviewKind
    let content: String
    let theme: AppThemePalette
    var baseURL: URL? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = (kind == .html)
        config.defaultWebpagePreferences = prefs

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(theme.background)
        webView.scrollView.backgroundColor = UIColor(theme.background)
        webView.scrollView.minimumZoomScale = 0.5
        webView.scrollView.maximumZoomScale = 6.0
        webView.scrollView.bouncesZoom = true
        webView.scrollView.showsVerticalScrollIndicator = true
        webView.scrollView.showsHorizontalScrollIndicator = true
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let signature = "\(kind)|\(theme.isDark ? 1 : 0)|\(content.utf8.count)|\(content.hashValue)|\(baseURL?.path ?? "")"
        guard context.coordinator.lastSignature != signature else { return }
        context.coordinator.lastSignature = signature

        let bgColor = UIColor(theme.background)
        webView.backgroundColor = bgColor
        webView.scrollView.backgroundColor = bgColor
        webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = (kind == .html)

        switch kind {
        case .svg:
            let html = Self.wrapSVG(content, isDark: theme.isDark)
            webView.loadHTMLString(html, baseURL: nil)
        case .html:
            webView.loadHTMLString(content, baseURL: baseURL)
        }
    }

    private static func wrapSVG(_ rawSVG: String, isDark: Bool) -> String {
        let outerBg = isDark ? "#1C1C1E" : "#F3F1EC"
        let checkerA = isDark ? "#2A2A2D" : "#FFFFFF"
        let checkerB = isDark ? "#232326" : "#F2F2F4"
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=6.0, user-scalable=yes">
        <style>
          html, body {
            margin: 0;
            padding: 16px;
            min-height: 100%;
            box-sizing: border-box;
            background: \(outerBg);
            display: flex;
            align-items: center;
            justify-content: center;
          }
          .canvas {
            width: 100%;
            max-width: 100%;
            border-radius: 12px;
            overflow: hidden;
            box-shadow: 0 2px 12px rgba(0, 0, 0, \(isDark ? "0.35" : "0.08"));
            background-color: \(checkerA);
            background-image:
              linear-gradient(45deg, \(checkerB) 25%, transparent 25%),
              linear-gradient(-45deg, \(checkerB) 25%, transparent 25%),
              linear-gradient(45deg, transparent 75%, \(checkerB) 75%),
              linear-gradient(-45deg, transparent 75%, \(checkerB) 75%);
            background-size: 16px 16px;
            background-position: 0 0, 0 8px, 8px -8px, -8px 0px;
          }
          .canvas > svg {
            display: block;
            width: 100%;
            height: auto;
            max-width: 100%;
          }
        </style>
        </head>
        <body>
          <div class="canvas">\(rawSVG)</div>
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastSignature: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

struct WorkspaceFileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: WorkspaceFileItem
    var currentConversationId: String? = nil
    let theme: AppThemePalette
    var onAttachFile: ((ChatAttachment) -> Void)? = nil

    @State private var text: String = ""
    @State private var isEditing: Bool = false
    @State private var showPreview: Bool = false
    @State private var didInitializePreviewMode: Bool = false
    @State private var isCopied: Bool = false
    @State private var wrapLines: Bool = true
    @State private var shareExportFile: ShareableExportFile? = nil
    @State private var errorMessage: String? = nil

    private var previewKind: WebPreviewKind? {
        WebPreviewKind.detect(fileName: item.name, content: text)
    }

    private var previewBaseURL: URL? {
        guard let normalized = try? LocalWorkspaceManager.normalizeRelativePath(item.relativePath),
              let url = try? LocalWorkspaceManager.resolvedURL(for: normalized, conversationId: fileScopeConversationId) else {
            return nil
        }
        return url.deletingLastPathComponent()
    }

    private var fileScopeConversationId: String? {
        item.conversationId
    }

    private var isFromOtherWorkspace: Bool {
        guard let cur = LocalWorkspaceManager.normalizedConversationId(currentConversationId) else {
            return false
        }
        return LocalWorkspaceManager.normalizedConversationId(item.conversationId) != cur
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if let kind = previewKind, !isEditing {
                            HStack(spacing: 2) {
                                previewModeButton(title: kind == .svg ? "预览" : "运行", isSelected: showPreview) {
                                    showPreview = true
                                }
                                previewModeButton(title: "源码", isSelected: !showPreview) {
                                    showPreview = false
                                }
                            }
                            .padding(2)
                            .background(theme.cardBackground)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        } else {
                            Label(item.metadataSummary, systemImage: item.iconName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.secondaryText)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if !isEditing && !(previewKind != nil && showPreview) {
                            Button {
                                wrapLines.toggle()
                            } label: {
                                Text(wrapLines ? "自动换行" : "横向滚动")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(theme.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            UIPasteboard.general.string = text
                            isCopied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                isCopied = false
                            }
                        } label: {
                            Text(isCopied ? "已复制" : "复制")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(isCopied ? .white : theme.primaryText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(isCopied ? theme.accent : theme.cardBackground)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        if !isFromOtherWorkspace {
                            Button {
                                if isEditing {
                                    saveChanges()
                                } else {
                                    showPreview = false
                                    isEditing = true
                                }
                            } label: {
                                Text(isEditing ? "保存" : "编辑")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(theme.accent)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(theme.elevatedBackground)

                    if isEditing {
                        TextEditor(text: $text)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(theme.primaryText)
                            .scrollContentBackground(.hidden)
                            .background(theme.background)
                            .padding(8)
                    } else if let kind = previewKind, showPreview {
                        WebContentPreviewView(
                            kind: kind,
                            content: text,
                            theme: theme,
                            baseURL: previewBaseURL
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        NativeCodeTextView(
                            text: text,
                            wrapLines: wrapLines,
                            theme: theme
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .navigationTitle(item.relativePath)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if let data = text.data(using: .utf8),
                           let file = ShareableExportFile.makeTemporaryFile(named: item.name, content: data) {
                            shareExportFile = file
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    HStack(spacing: 12) {
                        if let onAttachFile {
                            Button(isFromOtherWorkspace ? "引入并引用" : "引用") {
                                if isEditing {
                                    saveChanges()
                                }
                                if isFromOtherWorkspace,
                                   let targetConvId = currentConversationId {
                                    do {
                                        let imported = try LocalWorkspaceManager.shared.importFileFromOtherWorkspace(
                                            item,
                                            into: targetConvId
                                        )
                                        onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: imported, conversationId: targetConvId))
                                        dismiss()
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                } else {
                                    let latest = LocalWorkspaceManager.shared.item(
                                        for: item.relativePath,
                                        conversationId: fileScopeConversationId
                                    ) ?? item
                                    onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: latest, conversationId: fileScopeConversationId))
                                    dismiss()
                                }
                            }
                        }
                        Button("关闭") {
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                text = LocalWorkspaceManager.shared.readRawText(
                    relativePath: item.relativePath,
                    conversationId: fileScopeConversationId
                ) ?? ""
                if !didInitializePreviewMode {
                    didInitializePreviewMode = true
                    showPreview = (WebPreviewKind.detect(fileName: item.name, content: text) != nil)
                }
            }
            .sheet(item: $shareExportFile) { file in
                ActivityShareSheet(activityItems: [file.url])
            }
            .alert("保存失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func previewModeButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isSelected ? .white : theme.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(isSelected ? theme.accent : Color.clear)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func saveChanges() {
        do {
            try LocalWorkspaceManager.shared.saveFile(
                relativePath: item.relativePath,
                content: text,
                conversationId: fileScopeConversationId
            )
            isEditing = false
            if previewKind != nil {
                showPreview = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
