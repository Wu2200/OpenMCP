import Foundation
import UIKit

enum WorkspaceLinkCodec {
    static let scheme = "openmcp-workspace"

    static func url(for relativePath: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        components.queryItems = [URLQueryItem(name: "path", value: relativePath)]
        return components.url
    }

    static func relativePath(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return components?.queryItems?.first(where: { $0.name == "path" })?.value
    }
}

private final class WorkspaceMetadataCacheBox: @unchecked Sendable {
    static let shared = WorkspaceMetadataCacheBox()

    struct Entry {
        let relativePath: String
        let name: String
        let lineCount: Int
        let fileSize: Int
    }

    private let lock = NSLock()
    private var hasPopulated = false
    private var version: Int = 0
    private var entriesByPath: [String: Entry] = [:]
    private var orderedEntries: [Entry] = []

    func update(from items: [WorkspaceFileItem]) {
        var nextMap: [String: Entry] = [:]
        nextMap.reserveCapacity(items.count)
        var nextList: [Entry] = []
        nextList.reserveCapacity(items.count)
        for item in items {
            let entry = Entry(
                relativePath: item.relativePath,
                name: item.name,
                lineCount: item.lineCount,
                fileSize: item.fileSize
            )
            nextMap[item.relativePath] = entry
            nextList.append(entry)
        }
        lock.lock()
        entriesByPath = nextMap
        orderedEntries = nextList
        hasPopulated = true
        version &+= 1
        lock.unlock()
    }

    func lookup(_ relativePath: String) -> (populated: Bool, entry: Entry?) {
        lock.lock()
        let result = (hasPopulated, entriesByPath[relativePath])
        lock.unlock()
        return result
    }

    func allEntries() -> [Entry] {
        lock.lock()
        let result = orderedEntries
        lock.unlock()
        return result
    }

    func currentVersion() -> Int {
        lock.lock()
        let v = version
        lock.unlock()
        return v
    }
}

struct WorkspaceFileItem: Identifiable, Equatable, Hashable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let fileSize: Int
    let lineCount: Int
    let updatedAt: Date

    var formattedByteSize: String {
        LocalWorkspaceManager.formatByteSize(fileSize)
    }

    var metadataSummary: String {
        "\(lineCount) 行 · \(formattedByteSize)"
    }

    var iconName: String {
        let lower = name.lowercased()
        if lower.hasSuffix(".pdf") {
            return "doc.richtext.fill"
        }
        if lower.hasSuffix(".py") || lower.hasSuffix(".sh") || lower.hasSuffix(".bash") || lower.hasSuffix(".zsh")
            || lower.hasSuffix(".js") || lower.hasSuffix(".ts") || lower.hasSuffix(".swift") || lower.hasSuffix(".go")
            || lower.hasSuffix(".rs") || lower.hasSuffix(".c") || lower.hasSuffix(".cpp") || lower.hasSuffix(".h")
            || lower.hasSuffix(".json") || lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") || lower.hasSuffix(".toml")
            || lower.hasSuffix(".html") || lower.hasSuffix(".css") || lower.hasSuffix(".sql") {
            return "chevron.left.forwardslash.chevron.right"
        }
        return "doc.text.fill"
    }
}

@MainActor
final class LocalWorkspaceManager: ObservableObject {
    static let shared = LocalWorkspaceManager()

    @Published private(set) var files: [WorkspaceFileItem] = []

    nonisolated static var workspaceRootURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Workspace", isDirectory: true)
    }

    let rootURL: URL
    private var foregroundObserver: NSObjectProtocol?

    private init() {
        self.rootURL = Self.workspaceRootURL
        ensureRootDirectory()
        refreshFiles()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                LocalWorkspaceManager.shared.refreshFiles()
            }
        }
    }

    nonisolated static func formatByteSize(_ byteCount: Int) -> String {
        if byteCount < 1024 {
            return "\(byteCount) B"
        } else if byteCount < 1024 * 1024 {
            return String(format: "%.1f KB", Double(byteCount) / 1024.0)
        } else {
            return String(format: "%.2f MB", Double(byteCount) / (1024.0 * 1024.0))
        }
    }

    nonisolated static func liveSummaryText(for relativePath: String, fallback: String) -> String {
        guard let normalized = try? normalizeRelativePath(relativePath) else {
            return fallback
        }
        let snapshot = WorkspaceMetadataCacheBox.shared.lookup(normalized)

        if snapshot.populated {
            if let cached = snapshot.entry {
                return "本地文件 · \(cached.lineCount) 行 · \(formatByteSize(cached.fileSize))"
            }
            return "本地文件（已移除）"
        }

        if let url = try? resolvedURL(for: normalized),
           FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url) {
            return "本地文件 · \(countLines(in: data)) 行 · \(formatByteSize(data.count))"
        }
        return fallback
    }

    nonisolated static func workspaceVersion() -> Int {
        WorkspaceMetadataCacheBox.shared.currentVersion()
    }

    nonisolated static func cachedRelativePaths() -> [String] {
        WorkspaceMetadataCacheBox.shared.allEntries().map(\.relativePath)
    }

    nonisolated static func resolveMentionedWorkspacePath(_ rawToken: String) -> String? {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if token.hasPrefix("./") {
            token = String(token.dropFirst(2))
        }
        guard let normalized = try? normalizeRelativePath(token) else { return nil }
        let entries = WorkspaceMetadataCacheBox.shared.allEntries()
        if let exact = entries.first(where: { $0.relativePath == normalized }) {
            return exact.relativePath
        }
        let nameMatches = entries.filter { $0.name == normalized }
        if nameMatches.count == 1 {
            return nameMatches[0].relativePath
        }
        return nil
    }

    nonisolated static func workspaceLinkSearchTerms() -> [(term: String, relativePath: String)] {
        let entries = WorkspaceMetadataCacheBox.shared.allEntries()
        guard !entries.isEmpty else { return [] }
        var nameCounts: [String: Int] = [:]
        for entry in entries {
            nameCounts[entry.name, default: 0] += 1
        }
        var pairs: [(term: String, relativePath: String)] = []
        var seenTerms = Set<String>()
        for entry in entries {
            if seenTerms.insert(entry.relativePath).inserted {
                pairs.append((entry.relativePath, entry.relativePath))
            }
            if nameCounts[entry.name] == 1, seenTerms.insert(entry.name).inserted {
                pairs.append((entry.name, entry.relativePath))
            }
        }
        pairs.sort { $0.term.count > $1.term.count }
        return pairs
    }

    private func ensureRootDirectory() {
        if !FileManager.default.fileExists(atPath: rootURL.path) {
            try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        }
    }

    func refreshFiles() {
        ensureRootDirectory()
        var collected: [WorkspaceFileItem] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            files = []
            return
        }

        let basePath = rootURL.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(basePath) else { continue }
            var rel = String(fullPath.dropFirst(basePath.count))
            if rel.hasPrefix("/") {
                rel.removeFirst()
            }
            guard !rel.isEmpty else { continue }

            let data = (try? Data(contentsOf: fileURL)) ?? Data()
            let size = values?.fileSize ?? data.count
            let lineCount = Self.countLines(in: data)
            let updated = values?.contentModificationDate ?? Date()

            collected.append(
                WorkspaceFileItem(
                    name: fileURL.lastPathComponent,
                    relativePath: rel,
                    fileSize: size,
                    lineCount: lineCount,
                    updatedAt: updated
                )
            )
        }

        collected.sort {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        WorkspaceMetadataCacheBox.shared.update(from: collected)
        files = collected
    }

    nonisolated static func countLines(in data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        var lines = 1
        for byte in data where byte == 0x0A {
            lines += 1
        }
        if data.last == 0x0A && lines > 1 {
            lines -= 1
        }
        return lines
    }

    nonisolated static func countLines(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var lines = 1
        for byte in text.utf8 where byte == 0x0A {
            lines += 1
        }
        if text.utf8.last == 0x0A && lines > 1 {
            lines -= 1
        }
        return lines
    }

    nonisolated static func normalizeRelativePath(_ rawPath: String) throws -> String {
        let trimmed = rawPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        var parts: [String] = []
        for component in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            let s = String(component)
            if s == "." {
                continue
            }
            if s == ".." || s.contains("\0") {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "非法文件路径: \(rawPath)"]
                )
            }
            parts.append(s)
        }
        guard !parts.isEmpty else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "文件路径不能为空"]
            )
        }
        return parts.joined(separator: "/")
    }

    nonisolated static func resolvedURL(for normalizedPath: String) throws -> URL {
        let root = workspaceRootURL
        let candidate = root.appendingPathComponent(normalizedPath, isDirectory: false).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard candidate.path.hasPrefix(rootPath + "/") else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "文件路径越界: \(normalizedPath)"]
            )
        }
        return candidate
    }

    func normalizeRelativePath(_ rawPath: String) throws -> String {
        try Self.normalizeRelativePath(rawPath)
    }

    private func resolvedURL(for normalizedPath: String) throws -> URL {
        try Self.resolvedURL(for: normalizedPath)
    }

    func item(for relativePath: String) -> WorkspaceFileItem? {
        guard let normalized = try? normalizeRelativePath(relativePath) else { return nil }
        return files.first(where: { $0.relativePath == normalized })
    }

    func readRawText(relativePath: String) -> String? {
        guard let normalized = try? normalizeRelativePath(relativePath),
              let url = try? resolvedURL(for: normalized),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return Self.decodeText(from: data)
    }

    static func decodeText(from data: Data) -> String? {
        let encodings: [String.Encoding] = [.utf8, .gb18030, .utf16, .ascii, .isoLatin1]
        for enc in encodings {
            if let decoded = String(data: data, encoding: enc) {
                return decoded
            }
        }
        return nil
    }

    @discardableResult
    func saveFile(relativePath: String, content: String) throws -> WorkspaceFileItem {
        ensureRootDirectory()
        let normalized = try normalizeRelativePath(relativePath)
        let targetURL = try resolvedURL(for: normalized)
        let parent = targetURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        guard let data = content.data(using: .utf8) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法以 UTF-8 编码文件内容"]
            )
        }
        try data.write(to: targetURL, options: .atomic)
        refreshFiles()
        if let saved = files.first(where: { $0.relativePath == normalized }) {
            return saved
        }
        return WorkspaceFileItem(
            name: targetURL.lastPathComponent,
            relativePath: normalized,
            fileSize: data.count,
            lineCount: Self.countLines(in: data),
            updatedAt: Date()
        )
    }

    @discardableResult
    func saveImportedFile(preferredName: String, content: String) throws -> WorkspaceFileItem {
        let normalized = try normalizeRelativePath(preferredName)
        refreshFiles()
        if let existing = item(for: normalized) {
            if readRawText(relativePath: normalized) == content {
                return existing
            }
            let uniquePath = uniqueSuggestedPath(preferredName: normalized)
            return try saveFile(relativePath: uniquePath, content: content)
        }
        return try saveFile(relativePath: normalized, content: content)
    }

    func deleteFile(relativePath: String) throws {
        let normalized = try normalizeRelativePath(relativePath)
        let targetURL = try resolvedURL(for: normalized)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "文件不存在: \(normalized)"]
            )
        }
        try FileManager.default.removeItem(at: targetURL)
        refreshFiles()
    }

    @discardableResult
    func renameFile(from oldPath: String, to newPath: String) throws -> WorkspaceFileItem {
        let normalizedOld = try normalizeRelativePath(oldPath)
        let normalizedNew = try normalizeRelativePath(newPath)
        let oldURL = try resolvedURL(for: normalizedOld)
        let newURL = try resolvedURL(for: normalizedNew)
        guard FileManager.default.fileExists(atPath: oldURL.path) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "原文件不存在: \(normalizedOld)"]
            )
        }
        if normalizedOld != normalizedNew && FileManager.default.fileExists(atPath: newURL.path) {
            throw NSError(
                domain: "LocalWorkspace",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "目标文件已存在: \(normalizedNew)"]
            )
        }
        let parent = newURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if normalizedOld != normalizedNew {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
        }
        refreshFiles()
        if let updated = files.first(where: { $0.relativePath == normalizedNew }) {
            return updated
        }
        let data = (try? Data(contentsOf: newURL)) ?? Data()
        return WorkspaceFileItem(
            name: newURL.lastPathComponent,
            relativePath: normalizedNew,
            fileSize: data.count,
            lineCount: Self.countLines(in: data),
            updatedAt: Date()
        )
    }

    func readFileFormatted(relativePath: String, startLine: Int?, endLine: Int?) throws -> String {
        let normalized = try normalizeRelativePath(relativePath)
        let url = try resolvedURL(for: normalized)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "本地工作区中不存在文件: \(normalized)"]
            )
        }
        let data = try Data(contentsOf: url)
        guard let text = Self.decodeText(from: data) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "文件 \(normalized) 不是可读文本文件"]
            )
        }

        let lines = text.components(separatedBy: "\n")
        let total = lines.count
        let reqStart = max(1, startLine ?? 1)
        let defaultSpan = 300
        let reqEnd = min(total, max(reqStart, endLine ?? (reqStart + defaultSpan - 1)))

        guard reqStart <= total else {
            return "文件 \(normalized) 共 \(total) 行，请求的起始行 \(reqStart) 超出范围。"
        }

        var outputLines: [String] = []
        var totalChars = 0
        let maxChars = 24_000
        var actualEnd = reqStart - 1

        for lineNo in reqStart...reqEnd {
            let lineText = "L\(lineNo): \(lines[lineNo - 1])"
            if totalChars + lineText.count > maxChars && !outputLines.isEmpty {
                break
            }
            outputLines.append(lineText)
            totalChars += lineText.count + 1
            actualEnd = lineNo
        }

        var header = "文件: \(normalized) (第 \(reqStart)-\(actualEnd) 行 / 共 \(total) 行)"
        if actualEnd < total {
            header += " — 后续还有 \(total - actualEnd) 行，可继续传入 start_line=\(actualEnd + 1) 分段读取"
        }
        return header + "\n" + outputLines.joined(separator: "\n")
    }

    func searchFiles(query: String, relativePath: String?) throws -> String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 8,
                userInfo: [NSLocalizedDescriptionKey: "搜索关键词不能为空"]
            )
        }

        let targets: [WorkspaceFileItem]
        if let relativePath, !relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = try normalizeRelativePath(relativePath)
            guard let item = files.first(where: { $0.relativePath == normalized }) else {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "本地工作区中不存在文件: \(normalized)"]
                )
            }
            targets = [item]
        } else {
            refreshFiles()
            targets = files
        }

        var matches: [String] = []
        for file in targets {
            guard let text = readRawText(relativePath: file.relativePath) else { continue }
            let lines = text.components(separatedBy: "\n")
            for (idx, line) in lines.enumerated() {
                if line.localizedCaseInsensitiveContains(trimmedQuery) {
                    let preview = line.count > 200 ? String(line.prefix(200)) + "…" : line
                    matches.append("\(file.relativePath):L\(idx + 1): \(preview)")
                    if matches.count >= 60 {
                        return "匹配到前 60 条结果：\n" + matches.joined(separator: "\n")
                    }
                }
            }
        }

        if matches.isEmpty {
            return "未在本地工作区文件中找到「\(trimmedQuery)」。"
        }
        return "共找到 \(matches.count) 条匹配：\n" + matches.joined(separator: "\n")
    }

    func editFile(
        relativePath: String,
        oldText: String?,
        newText: String,
        startLine: Int?,
        endLine: Int?,
        replaceAll: Bool
    ) throws -> String {
        let normalized = try normalizeRelativePath(relativePath)
        guard let original = readRawText(relativePath: normalized) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "本地工作区中不存在可编辑文本文件: \(normalized)"]
            )
        }

        let normalizedSource = original.replacingOccurrences(of: "\r\n", with: "\n")
        let normalizedNew = newText.replacingOccurrences(of: "\r\n", with: "\n")
        var updated = normalizedSource
        var editSummary = ""

        if let oldRaw = oldText, !oldRaw.isEmpty {
            let normalizedOld = oldRaw.replacingOccurrences(of: "\r\n", with: "\n")
            var matchCount = 0
            var searchStart = updated.startIndex
            while let range = updated.range(of: normalizedOld, range: searchStart..<updated.endIndex) {
                matchCount += 1
                searchStart = range.upperBound
            }

            guard matchCount > 0 else {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 9,
                    userInfo: [NSLocalizedDescriptionKey: "在 \(normalized) 中未找到要替换的精确文本片段。请先使用 workspace_read_file 确认最新内容。"]
                )
            }
            if matchCount > 1 && !replaceAll {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "在 \(normalized) 中找到 \(matchCount) 处匹配；请补充更多上下文使其唯一，或设置 replace_all=true。"]
                )
            }

            if replaceAll {
                updated = updated.replacingOccurrences(of: normalizedOld, with: normalizedNew)
                editSummary = "替换全部 \(matchCount) 处匹配"
            } else if let range = updated.range(of: normalizedOld) {
                let prefixLines = updated[..<range.lowerBound].filter { $0 == "\n" }.count + 1
                updated.replaceSubrange(range, with: normalizedNew)
                let oldLineCount = Self.countLines(in: normalizedOld)
                let newLineCount = normalizedNew.isEmpty ? 0 : Self.countLines(in: normalizedNew)
                editSummary = "第 \(prefixLines) 行附近（原 \(oldLineCount) 行 -> 新 \(newLineCount) 行）"
            }
        } else if let sLine = startLine {
            var lines = normalizedSource.components(separatedBy: "\n")
            let total = lines.count
            let clampedStart = max(1, min(sLine, total + 1))
            let effectiveEnd = endLine ?? clampedStart

            if effectiveEnd == clampedStart - 1 {
                let insertLines = normalizedNew.isEmpty ? [] : normalizedNew.components(separatedBy: "\n")
                lines.insert(contentsOf: insertLines, at: clampedStart - 1)
                editSummary = "在第 \(clampedStart) 行前插入 \(insertLines.count) 行"
            } else {
                guard clampedStart <= total, effectiveEnd >= clampedStart, effectiveEnd <= total else {
                    throw NSError(
                        domain: "LocalWorkspace",
                        code: 11,
                        userInfo: [NSLocalizedDescriptionKey: "行号范围 L\(sLine)-L\(effectiveEnd) 超出文件总行数 \(total)"]
                    )
                }
                let replacementLines = normalizedNew.isEmpty ? [] : normalizedNew.components(separatedBy: "\n")
                lines.replaceSubrange((clampedStart - 1)..<effectiveEnd, with: replacementLines)
                editSummary = "替换第 \(clampedStart)-\(effectiveEnd) 行（新 \(replacementLines.count) 行）"
            }
            updated = lines.joined(separator: "\n")
        } else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 12,
                userInfo: [NSLocalizedDescriptionKey: "请提供 old_text 或 start_line/end_line 指定要修改的位置。"]
            )
        }

        let saved = try saveFile(relativePath: normalized, content: updated)
        return "已原地修改 \(saved.relativePath)：\(editSummary)。当前文件共 \(saved.lineCount) 行（\(saved.formattedByteSize)）。"
    }

    func catalogNotice() -> String? {
        let header = """
        [当前运行环境与本地文件工作区]
        你运行在 iOS 客户端 OpenMCP 中，没有桌面终端或 Shell 执行权限，无法直接访问设备系统路径或自动执行脚本；应用内嵌了持久化本地文件工作区（用户也可在系统「文件」App 中查看），并已直接为你挂载内置文件工具（workspace_list_files / workspace_read_file / workspace_search_files / workspace_write_file / workspace_edit_file / workspace_delete_file）。
        """

        let filesSection: String
        if files.isEmpty {
            filesSection = "当前工作区状态：暂无文件。"
        } else {
            let listed = files.prefix(40).map { file in
                "- \(file.relativePath) (\(file.lineCount) 行, \(file.formattedByteSize))"
            }
            let extra = files.count > 40 ? "\n- ... 另有 \(files.count - 40) 个文件可通过 workspace_list_files 查看" : ""
            filesSection = "当前工作区文件（\(files.count) 个）：\n\(listed.joined(separator: "\n"))\(extra)"
        }

        let rules = """
        自主文件协作规范：
        1. 当你需要为用户编写脚本、配置文件、多行代码或可复用文档时，请直接调用 workspace_write_file 自主创建并注入到本地工作区（不必等待用户手动点击保存或手动复制），在回复中告知保存路径与简要说明即可，不要重复贴出整份完整代码；
        2. 当用户上传、引用或要求修改已有本地文件时，先通过 workspace_read_file 按需读取相关片段，再调用 workspace_edit_file 原地局部修改，完成后只输出简短修改摘要（改动位置、行数、原因）；
        3. 禁止自动执行脚本；整文件覆写（overwrite=true）或删除（confirm=true）属于破坏性操作，仅在用户明确要求时执行，避免默认静默覆盖或删除。
        """

        return [header, filesSection, rules].joined(separator: "\n")
    }

    func urlForFile(relativePath: String) -> URL? {
        guard let normalized = try? normalizeRelativePath(relativePath),
              let url = try? resolvedURL(for: normalized),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func uniqueSuggestedPath(preferredName: String) -> String {
        let base = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = base.isEmpty ? "script.txt" : base
        guard item(for: safeBase) != nil else { return safeBase }
        let ext = (safeBase as NSString).pathExtension
        let stem = (safeBase as NSString).deletingPathExtension
        var idx = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)_\(idx)" : "\(stem)_\(idx).\(ext)"
            if item(for: candidate) == nil {
                return candidate
            }
            idx += 1
        }
    }
}

enum LocalWorkspaceTools {
    static let listFilesName = "workspace_list_files"
    static let readFileName = "workspace_read_file"
    static let searchFilesName = "workspace_search_files"
    static let writeFileName = "workspace_write_file"
    static let editFileName = "workspace_edit_file"
    static let deleteFileName = "workspace_delete_file"

    static let allToolNames: Set<String> = [
        listFilesName,
        readFileName,
        searchFilesName,
        writeFileName,
        editFileName,
        deleteFileName
    ]

    static let allDefinitions: [[String: Any]] = [
        [
            "type": "function",
            "function": [
                "name": listFilesName,
                "description": "列出本地工作区中保存的所有文件及其路径、行数、大小。",
                "parameters": [
                    "type": "object",
                    "properties": [:] as [String: Any]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": readFileName,
                "description": "读取本地工作区中的指定文本或脚本文件内容，支持按行号范围分段读取。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "本地工作区中的相对文件路径，例如 script.py"
                        ],
                        "start_line": [
                            "type": "integer",
                            "description": "可选，1 起始的起始行号"
                        ],
                        "end_line": [
                            "type": "integer",
                            "description": "可选，1 起始的结束行号"
                        ]
                    ],
                    "required": ["path"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": searchFilesName,
                "description": "在本地工作区文件或指定文件中搜索关键词并返回所在行号与片段。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "要搜索的关键词或符号名"
                        ],
                        "path": [
                            "type": "string",
                            "description": "可选，限定搜索的相对文件路径；省略则搜索全部工作区文件"
                        ]
                    ],
                    "required": ["query"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": writeFileName,
                "description": "在本地工作区创建新文件；若目标文件已存在且确需整文件覆盖，必须显式传入 overwrite=true（局部修改请优先使用 workspace_edit_file）。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "相对文件路径，例如 tools/check.py"
                        ],
                        "content": [
                            "type": "string",
                            "description": "完整的文件文本内容"
                        ],
                        "overwrite": [
                            "type": "boolean",
                            "description": "可选，目标文件已存在时必须传入 true 才允许整文件覆盖；默认 false"
                        ]
                    ],
                    "required": ["path", "content"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": editFileName,
                "description": "原地局部修改本地工作区中的现有文件，优先使用 old_text + new_text 精确替换，或使用 start_line + end_line + new_text 按行范围修改。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "要修改的本地工作区文件相对路径"
                        ],
                        "old_text": [
                            "type": "string",
                            "description": "原文件中需要替换的精确文本片段（建议包含前后几行保证唯一）"
                        ],
                        "new_text": [
                            "type": "string",
                            "description": "替换后的新文本（传空字符串可删除目标内容）"
                        ],
                        "start_line": [
                            "type": "integer",
                            "description": "可选，按行范围修改时的起始行号（1 起始）"
                        ],
                        "end_line": [
                            "type": "integer",
                            "description": "可选，按行范围修改时的结束行号（设为 start_line - 1 可在 start_line 前插入）"
                        ],
                        "replace_all": [
                            "type": "boolean",
                            "description": "可选，为 true 时替换全部匹配的 old_text"
                        ]
                    ],
                    "required": ["path", "new_text"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": deleteFileName,
                "description": "从本地工作区删除指定文件（破坏性操作，仅在用户明确要求删除时调用并传入 confirm=true）。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "要删除的文件相对路径"
                        ],
                        "confirm": [
                            "type": "boolean",
                            "description": "必须传入 true 才执行删除；默认禁止静默删除"
                        ]
                    ],
                    "required": ["path", "confirm"]
                ]
            ]
        ]
    ]

    static func isWorkspaceTool(_ name: String) -> Bool {
        allToolNames.contains(name)
    }

    static func readableName(_ rawName: String) -> String {
        switch rawName {
        case listFilesName: return "列出本地文件"
        case readFileName: return "读取本地文件"
        case searchFilesName: return "搜索本地文件"
        case writeFileName: return "写入本地文件"
        case editFileName: return "修改本地文件"
        case deleteFileName: return "删除本地文件"
        default: return rawName
        }
    }

    @MainActor
    static func execute(name: String, argumentsJSON: String) -> (output: String, error: String?) {
        let args = parseJSON(argumentsJSON)
        let manager = LocalWorkspaceManager.shared

        do {
            switch name {
            case listFilesName:
                manager.refreshFiles()
                if manager.files.isEmpty {
                    return ("本地工作区当前没有保存任何文件。", nil)
                }
                let lines = manager.files.map {
                    "- \($0.relativePath) (\($0.lineCount) 行, \($0.formattedByteSize))"
                }
                return ("本地工作区共有 \(manager.files.count) 个文件：\n" + lines.joined(separator: "\n"), nil)

            case readFileName:
                let path = (args["path"] as? String) ?? ""
                let startLine = intValue(args["start_line"])
                let endLine = intValue(args["end_line"])
                let text = try manager.readFileFormatted(relativePath: path, startLine: startLine, endLine: endLine)
                return (text, nil)

            case searchFilesName:
                let query = (args["query"] as? String) ?? ""
                let path = args["path"] as? String
                let result = try manager.searchFiles(query: query, relativePath: path)
                return (result, nil)

            case writeFileName:
                let path = (args["path"] as? String) ?? ""
                let content = (args["content"] as? String) ?? ""
                let overwrite = (args["overwrite"] as? Bool) ?? false
                let normalized = try manager.normalizeRelativePath(path)
                manager.refreshFiles()
                let existed = manager.item(for: normalized) != nil
                if existed && !overwrite {
                    let msg = "目标文件 \(normalized) 已存在。为避免默认静默覆盖，局部修改请改用 \(editFileName)；如确需整文件覆盖，请显式传入 overwrite=true。"
                    return ("Error: \(msg)", msg)
                }
                let saved = try manager.saveFile(relativePath: normalized, content: content)
                let verb = existed ? "已覆盖写入本地工作区文件" : "已创建本地工作区文件"
                return ("\(verb)：\(saved.relativePath)（\(saved.lineCount) 行，\(saved.formattedByteSize)）。", nil)

            case editFileName:
                let path = (args["path"] as? String) ?? ""
                let oldText = args["old_text"] as? String
                let newText = (args["new_text"] as? String) ?? ""
                let startLine = intValue(args["start_line"])
                let endLine = intValue(args["end_line"])
                let replaceAll = (args["replace_all"] as? Bool) ?? false
                let result = try manager.editFile(
                    relativePath: path,
                    oldText: oldText,
                    newText: newText,
                    startLine: startLine,
                    endLine: endLine,
                    replaceAll: replaceAll
                )
                return (result, nil)

            case deleteFileName:
                let path = (args["path"] as? String) ?? ""
                let confirmed = (args["confirm"] as? Bool) ?? false
                guard confirmed else {
                    let msg = "删除本地文件属于破坏性操作，默认禁止静默删除。请先向用户确认，或在用户明确要求删除后传入 confirm=true。"
                    return ("Error: \(msg)", msg)
                }
                let normalized = try manager.normalizeRelativePath(path)
                try manager.deleteFile(relativePath: normalized)
                return ("已删除本地工作区文件：\(normalized)。", nil)

            default:
                let err = "未知本地文件工具: \(name)"
                return ("Error: \(err)", err)
            }
        } catch {
            let msg = error.localizedDescription
            return ("Error: \(msg)", msg)
        }
    }

    private static func parseJSON(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String, let v = Int(s) { return v }
        return nil
    }
}
