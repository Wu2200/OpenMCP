import SwiftUI
import UIKit

struct WorkspaceFilesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workspace = LocalWorkspaceManager.shared
    let theme: AppThemePalette
    var onAttachFile: ((ChatAttachment) -> Void)? = nil

    @State private var searchQuery: String = ""
    @State private var showingImporter: Bool = false
    @State private var showingNewFileAlert: Bool = false
    @State private var newFileName: String = ""
    @State private var editingFile: WorkspaceFileItem? = nil
    @State private var renamingFile: WorkspaceFileItem? = nil
    @State private var renamePathText: String = ""
    @State private var deletingFile: WorkspaceFileItem? = nil
    @State private var errorMessage: String? = nil

    private var filteredFiles: [WorkspaceFileItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return workspace.files }
        return workspace.files.filter {
            $0.relativePath.lowercased().contains(q) || $0.name.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    searchBar
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 8)

                    if filteredFiles.isEmpty {
                        emptyView
                    } else {
                        List {
                            ForEach(filteredFiles) { item in
                                fileRow(item)
                                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            deletingFile = item
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }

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
                                                onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: item))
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
                }
            }
            .navigationTitle("本地文件工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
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

                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                workspace.refreshFiles()
            }
            .sheet(isPresented: $showingImporter) {
                DocumentFilePicker { urls in
                    for url in urls {
                        if let att = AttachmentProcessor.processFileURLToWorkspace(url),
                           let onAttachFile {
                            onAttachFile(att)
                        }
                    }
                }
            }
            .sheet(item: $editingFile) { file in
                WorkspaceFileEditorSheet(
                    item: file,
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
                        if workspace.item(for: normalized) != nil {
                            errorMessage = "文件「\(normalized)」已存在，请直接点击打开编辑或更换文件名。"
                            return
                        }
                        let created = try workspace.saveFile(relativePath: normalized, content: "")
                        editingFile = created
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } message: {
                Text("输入相对文件路径或文件名")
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
                        try workspace.renameFile(from: target.relativePath, to: renamePathText)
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
                        try workspace.deleteFile(relativePath: target.relativePath)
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

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundColor(theme.mutedText)
            TextField("搜索本地文件...", text: $searchQuery)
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

    private var emptyView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "folder")
                .font(.system(size: 34))
                .foregroundColor(theme.mutedText)
            Text(workspace.files.isEmpty ? "本地工作区暂无文件" : "未找到匹配的文件")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.primaryText)
            Text("上传的脚本、AI 生成并保存的代码会存放在此处，后续对话可直接原地修改而不重复占用上下文。")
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

    private func fileRow(_ item: WorkspaceFileItem) -> some View {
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

            if let onAttachFile {
                Button {
                    onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: item))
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

struct WorkspaceFileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: WorkspaceFileItem
    let theme: AppThemePalette
    var onAttachFile: ((ChatAttachment) -> Void)? = nil

    @State private var text: String = ""
    @State private var isEditing: Bool = false
    @State private var isCopied: Bool = false
    @State private var wrapLines: Bool = true
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Label(item.metadataSummary, systemImage: item.iconName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.secondaryText)
                            .lineLimit(1)

                        Spacer()

                        if !isEditing {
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

                        Button {
                            if isEditing {
                                saveChanges()
                            } else {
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
                    ShareLink(item: text, subject: Text(item.name)) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    HStack(spacing: 12) {
                        if let onAttachFile {
                            Button("引用") {
                                if isEditing {
                                    saveChanges()
                                }
                                let latest = LocalWorkspaceManager.shared.item(for: item.relativePath) ?? item
                                onAttachFile(ChatAttachment.makeWorkspaceAttachment(from: latest))
                                dismiss()
                            }
                        }
                        Button("关闭") {
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                text = LocalWorkspaceManager.shared.readRawText(relativePath: item.relativePath) ?? ""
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

    private func saveChanges() {
        do {
            try LocalWorkspaceManager.shared.saveFile(relativePath: item.relativePath, content: text)
            isEditing = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
