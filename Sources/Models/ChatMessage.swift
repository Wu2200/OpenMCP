import Foundation

enum MessageRole: String, Codable, Hashable {
    case system
    case user
    case assistant
    case tool
}

enum AttachmentKind: String, Codable, Hashable {
    case image
    case file
    case longText
}

struct ChatAttachment: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var kind: AttachmentKind
    var fileName: String
    var mimeType: String
    var fileSize: Int
    var imageDataBase64: String? = nil
    var localMediaFileName: String? = nil
    var textContent: String? = nil
    var workspacePath: String? = nil
    var workspaceConversationId: String? = nil
    var cachedLineCount: Int? = nil

    var hasImagePayload: Bool {
        kind == .image && ((localMediaFileName?.isEmpty == false) || (imageDataBase64?.isEmpty == false))
    }

    var hasPDFBinaryPayload: Bool {
        mimeType.lowercased() == "application/pdf" && (localMediaFileName?.isEmpty == false)
    }

    func resolvedMediaData() -> Data? {
        if let key = localMediaFileName, !key.isEmpty,
           let diskData = MediaStorageManager.shared.loadData(for: key) {
            return diskData
        }
        if let b64 = imageDataBase64, !b64.isEmpty {
            return Data(base64Encoded: b64)
        }
        return nil
    }

    func resolvedImageBase64() -> String? {
        if let b64 = imageDataBase64, !b64.isEmpty {
            return b64
        }
        return MediaStorageManager.shared.loadBase64(for: localMediaFileName)
    }

    var formattedByteSize: String {
        if fileSize < 1024 {
            return "\(fileSize) B"
        } else if fileSize < 1024 * 1024 {
            return String(format: "%.1f KB", Double(fileSize) / 1024.0)
        } else {
            return String(format: "%.2f MB", Double(fileSize) / (1024.0 * 1024.0))
        }
    }

    var characterCount: Int {
        textContent?.count ?? 0
    }

    var lineCount: Int {
        if let text = textContent, !text.isEmpty {
            return text.components(separatedBy: .newlines).count
        }
        return cachedLineCount ?? 0
    }

    var metadataSummary: String {
        if let wp = workspacePath, !wp.isEmpty {
            let fallback: String
            if let lines = cachedLineCount, lines > 0 {
                fallback = "本地文件 · \(lines) 行 · \(formattedByteSize)"
            } else {
                fallback = "本地文件 · \(formattedByteSize)"
            }
            return LocalWorkspaceManager.liveSummaryText(
                for: wp,
                conversationId: workspaceConversationId,
                fallback: fallback
            )
        }
        if let text = textContent, !text.isEmpty {
            return "\(text.count) 字符 · \(lineCount) 行 · \(formattedByteSize)"
        }
        return formattedByteSize
    }

    var previewSnippet: String {
        guard let text = textContent else { return "" }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(2)
        return lines.joined(separator: " ")
    }

    var iconName: String {
        switch kind {
        case .image:
            return "photo.fill"
        case .longText:
            return "doc.text.fill"
        case .file:
            let lower = fileName.lowercased()
            if lower.hasSuffix(".pdf") {
                return "doc.richtext.fill"
            } else if lower.hasSuffix(".json") || lower.hasSuffix(".js") || lower.hasSuffix(".ts") || lower.hasSuffix(".swift") || lower.hasSuffix(".py") || lower.hasSuffix(".html") || lower.hasSuffix(".css") {
                return "chevron.left.forwardslash.chevron.right"
            }
            return "doc.fill"
        }
    }

    static func makeLongTextAttachment(from text: String, index: Int? = nil) -> ChatAttachment {
        let firstLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? "长文本内容"
        let sanitized = firstLine
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .prefix(14)
        let baseName = sanitized.isEmpty ? "长文本内容" : String(sanitized)
        let suffix = index.map { "_\($0)" } ?? ""
        return ChatAttachment(
            kind: .longText,
            fileName: "\(baseName)\(suffix).txt",
            mimeType: "text/plain",
            fileSize: text.utf8.count,
            textContent: text
        )
    }

    static func makeWorkspaceAttachment(from item: WorkspaceFileItem, conversationId: String? = nil) -> ChatAttachment {
        ChatAttachment(
            kind: .file,
            fileName: item.name,
            mimeType: "text/plain",
            fileSize: item.fileSize,
            textContent: nil,
            workspacePath: item.relativePath,
            workspaceConversationId: conversationId ?? item.conversationId,
            cachedLineCount: item.lineCount
        )
    }

    static func workspaceReferencePrompt(path: String, summary: String) -> String {
        "[本地工作区文件: \(path) | \(summary)]\n提示：若近期消息尚未包含该文件最新内容，对于 ≤ 150 KB 的文件请直接调用 \(LocalWorkspaceTools.readFileName)(path=\"\(path)\") 一次完整读取；仅当文件大于 150 KB 时再考虑先用 \(LocalWorkspaceTools.searchFilesName) 定位后分段读取。修改时优先调用 \(LocalWorkspaceTools.editFileName)（支持 edits 批量修改），完成后仅在回复中简述改动摘要，不要重复贴出完整文件。"
    }

    static func shouldPackageAsLongText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 400 {
            return true
        }
        let lineCount = trimmed.components(separatedBy: .newlines).count
        return lineCount >= 12
    }
}

struct ToolCallItem: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var name: String
    var arguments: String
    var result: String?
    var resultImages: [ChatAttachment]? = nil
    var isExecuting: Bool = false
    var error: String?
    var durationSeconds: TimeInterval? = nil
    var extraContentJSON: String? = nil
    var thoughtSignature: String? = nil
}

struct ChatMessage: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var role: MessageRole
    var content: String
    var reasoningContent: String? = nil
    var reasoningDuration: TimeInterval? = nil
    var attachments: [ChatAttachment]? = nil
    var toolCalls: [ToolCallItem]?
    var toolCallId: String?
    var createdAt: Date = Date()
    var generationDuration: TimeInterval? = nil
}
