import Foundation
import UIKit

enum WorkspaceLinkCodec {
    static let scheme = "openmcp-workspace"

    static func url(for relativePath: String, conversationId: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        var items = [URLQueryItem(name: "path", value: relativePath)]
        if let conversationId, !conversationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "conv", value: conversationId))
        }
        components.queryItems = items
        return components.url
    }

    static func relativePath(from url: URL) -> String? {
        decoded(from: url)?.path
    }

    static func decoded(from url: URL) -> (path: String, conversationId: String?)? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let path = components?.queryItems?.first(where: { $0.name == "path" })?.value else {
            return nil
        }
        let conv = components?.queryItems?.first(where: { $0.name == "conv" })?.value
        return (path, (conv?.isEmpty == true) ? nil : conv)
    }
}

private final class WorkspaceMetadataCacheBox: @unchecked Sendable {
    static let shared = WorkspaceMetadataCacheBox()

    struct Entry: Equatable {
        let relativePath: String
        let name: String
        let lineCount: Int
        let fileSize: Int
        let updatedAt: Date
    }

    private struct ScopeBucket {
        var hasPopulated = false
        var version: Int = 0
        var entriesByPath: [String: Entry] = [:]
        var orderedEntries: [Entry] = []
    }

    private let lock = NSLock()
    private var buckets: [String: ScopeBucket] = [:]

    private static func scopeKey(for conversationId: String?) -> String {
        if let id = LocalWorkspaceManager.normalizedConversationId(conversationId) {
            return id
        }
        return "__legacy__"
    }

    private static func makeMaps(from items: [WorkspaceFileItem]) -> ([String: Entry], [Entry]) {
        var nextMap: [String: Entry] = [:]
        nextMap.reserveCapacity(items.count)
        var nextList: [Entry] = []
        nextList.reserveCapacity(items.count)
        for item in items {
            let entry = Entry(
                relativePath: item.relativePath,
                name: item.name,
                lineCount: item.lineCount,
                fileSize: item.fileSize,
                updatedAt: item.updatedAt
            )
            nextMap[item.relativePath] = entry
            nextList.append(entry)
        }
        return (nextMap, nextList)
    }

    func update(from items: [WorkspaceFileItem], for conversationId: String?) {
        let key = Self.scopeKey(for: conversationId)
        let (nextMap, nextList) = Self.makeMaps(from: items)
        lock.lock()
        var bucket = buckets[key] ?? ScopeBucket()
        if bucket.hasPopulated && bucket.orderedEntries == nextList {
            lock.unlock()
            return
        }
        bucket.entriesByPath = nextMap
        bucket.orderedEntries = nextList
        bucket.hasPopulated = true
        bucket.version &+= 1
        buckets[key] = bucket
        lock.unlock()
    }

    func ensurePopulated(for conversationId: String?, scan: () -> [WorkspaceFileItem]) {
        let key = Self.scopeKey(for: conversationId)
        lock.lock()
        let alreadyPopulated = buckets[key]?.hasPopulated ?? false
        lock.unlock()
        guard !alreadyPopulated else { return }

        let scanned = scan()
        let (nextMap, nextList) = Self.makeMaps(from: scanned)
        lock.lock()
        if !(buckets[key]?.hasPopulated ?? false) {
            var bucket = buckets[key] ?? ScopeBucket()
            bucket.entriesByPath = nextMap
            bucket.orderedEntries = nextList
            bucket.hasPopulated = true
            bucket.version &+= 1
            buckets[key] = bucket
        }
        lock.unlock()
    }

    func lookup(_ relativePath: String, conversationId: String?) -> (populated: Bool, entry: Entry?) {
        let key = Self.scopeKey(for: conversationId)
        lock.lock()
        let bucket = buckets[key]
        let result = (bucket?.hasPopulated ?? false, bucket?.entriesByPath[relativePath])
        lock.unlock()
        return result
    }

    func allEntries(for conversationId: String?) -> [Entry] {
        let key = Self.scopeKey(for: conversationId)
        lock.lock()
        let result = buckets[key]?.orderedEntries ?? []
        lock.unlock()
        return result
    }

    func currentVersion(for conversationId: String?) -> Int {
        let key = Self.scopeKey(for: conversationId)
        lock.lock()
        let v = buckets[key]?.version ?? 0
        lock.unlock()
        return v
    }

    func removeBucket(for conversationId: String?) {
        let key = Self.scopeKey(for: conversationId)
        lock.lock()
        buckets.removeValue(forKey: key)
        lock.unlock()
    }
}

struct WorkspaceFileItem: Identifiable, Equatable, Hashable {
    var id: String { "\(conversationId ?? "__legacy__")::\(relativePath)" }
    var conversationId: String? = nil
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

struct WorkspaceConversationGroup: Identifiable, Equatable {
    var id: String { conversationId ?? "__legacy__" }
    let conversationId: String?
    let title: String
    let files: [WorkspaceFileItem]
}

@MainActor
final class LocalWorkspaceManager: ObservableObject {
    static let shared = LocalWorkspaceManager()

    @Published private(set) var filesByConversation: [String: [WorkspaceFileItem]] = [:]
    @Published private(set) var legacyFiles: [WorkspaceFileItem] = []

    nonisolated static let conversationsDirectoryName = "Conversations"

    nonisolated static var workspaceRootURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Workspace", isDirectory: true)
    }

    nonisolated static func normalizedConversationId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
        return trimmed
    }

    nonisolated static func rootURL(for conversationId: String?) -> URL {
        if let safeId = normalizedConversationId(conversationId) {
            return workspaceRootURL
                .appendingPathComponent(conversationsDirectoryName, isDirectory: true)
                .appendingPathComponent(safeId, isDirectory: true)
        }
        return workspaceRootURL
    }

    let rootURL: URL
    private struct CachedCatalogNotice {
        let version: Int
        let inputBudgetTokens: Int
        let notice: String
    }
    private var catalogNoticeCache: [String: CachedCatalogNotice] = [:]
    private var foregroundObserver: NSObjectProtocol?

    private init() {
        self.rootURL = Self.workspaceRootURL
        ensureRootDirectory()
        refreshAllWorkspaces()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                LocalWorkspaceManager.shared.refreshAllWorkspaces()
            }
        }
    }

    func files(for conversationId: String?) -> [WorkspaceFileItem] {
        if let id = Self.normalizedConversationId(conversationId) {
            return filesByConversation[id] ?? []
        }
        return legacyFiles
    }

    func deleteWorkspace(for conversationId: String) {
        guard let safeId = Self.normalizedConversationId(conversationId) else { return }
        let dirURL = Self.rootURL(for: safeId)
        try? FileManager.default.removeItem(at: dirURL)
        filesByConversation.removeValue(forKey: safeId)
        catalogNoticeCache.removeValue(forKey: safeId)
        WorkspaceMetadataCacheBox.shared.removeBucket(for: safeId)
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

    nonisolated static func liveSummaryText(
        for relativePath: String,
        conversationId: String? = nil,
        fallback: String
    ) -> String {
        guard let normalized = try? normalizeRelativePath(relativePath) else {
            return fallback
        }
        ensureCachePopulated(for: conversationId)
        let snapshot = WorkspaceMetadataCacheBox.shared.lookup(normalized, conversationId: conversationId)

        if snapshot.populated {
            if let cached = snapshot.entry {
                return "本地文件 · \(cached.lineCount) 行 · \(formatByteSize(cached.fileSize))"
            }
            return "本地文件（已移除）"
        }

        if let url = try? resolvedURL(for: normalized, conversationId: conversationId),
           FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url) {
            return "本地文件 · \(countLines(in: data)) 行 · \(formatByteSize(data.count))"
        }
        return fallback
    }

    nonisolated static func ensureCachePopulated(for conversationId: String?) {
        WorkspaceMetadataCacheBox.shared.ensurePopulated(for: conversationId) {
            scanFiles(for: conversationId)
        }
    }

    nonisolated static func workspaceVersion(for conversationId: String? = nil) -> Int {
        ensureCachePopulated(for: conversationId)
        return WorkspaceMetadataCacheBox.shared.currentVersion(for: conversationId)
    }

    nonisolated static func cachedRelativePaths(for conversationId: String? = nil) -> [String] {
        ensureCachePopulated(for: conversationId)
        return WorkspaceMetadataCacheBox.shared.allEntries(for: conversationId).map(\.relativePath)
    }

    nonisolated static func resolveMentionedWorkspacePath(
        _ rawToken: String,
        conversationId: String? = nil
    ) -> String? {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if token.hasPrefix("./") {
            token = String(token.dropFirst(2))
        }
        guard let normalized = try? normalizeRelativePath(token) else { return nil }
        ensureCachePopulated(for: conversationId)
        let entries = WorkspaceMetadataCacheBox.shared.allEntries(for: conversationId)
        if let exact = entries.first(where: { $0.relativePath == normalized }) {
            return exact.relativePath
        }
        let nameMatches = entries.filter { $0.name == normalized }
        if nameMatches.count == 1 {
            return nameMatches[0].relativePath
        }
        return nil
    }

    nonisolated static func workspaceLinkSearchTerms(
        for conversationId: String? = nil
    ) -> [(term: String, relativePath: String)] {
        ensureCachePopulated(for: conversationId)
        let entries = WorkspaceMetadataCacheBox.shared.allEntries(for: conversationId)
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

    nonisolated static func scanFiles(for conversationId: String?) -> [WorkspaceFileItem] {
        let normalizedId = normalizedConversationId(conversationId)
        let targetRoot = rootURL(for: normalizedId)
        let fm = FileManager.default
        guard fm.fileExists(atPath: targetRoot.path) else {
            return []
        }
        guard let enumerator = fm.enumerator(
            at: targetRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var collected: [WorkspaceFileItem] = []
        let basePath = targetRoot.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            if normalizedId == nil,
               values?.isDirectory == true,
               fileURL.lastPathComponent == conversationsDirectoryName,
               fileURL.deletingLastPathComponent().standardizedFileURL.path == basePath {
                enumerator.skipDescendants()
                continue
            }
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
                    conversationId: normalizedId,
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
        return collected
    }

    func refreshFiles(for conversationId: String? = nil) {
        ensureRootDirectory()
        let normalizedId = Self.normalizedConversationId(conversationId)
        let collected = Self.scanFiles(for: normalizedId)
        WorkspaceMetadataCacheBox.shared.update(from: collected, for: normalizedId)
        if let id = normalizedId {
            if filesByConversation[id] != collected {
                filesByConversation[id] = collected
            }
        } else {
            if legacyFiles != collected {
                legacyFiles = collected
            }
        }
    }

    func refreshFilesInBackground(for conversationId: String? = nil) async {
        ensureRootDirectory()
        let normalizedId = Self.normalizedConversationId(conversationId)
        let collected = await Task.detached(priority: .utility) {
            Self.scanFiles(for: normalizedId)
        }.value
        guard !Task.isCancelled else { return }
        WorkspaceMetadataCacheBox.shared.update(from: collected, for: normalizedId)
        if let id = normalizedId {
            if filesByConversation[id] != collected {
                filesByConversation[id] = collected
            }
        } else {
            if legacyFiles != collected {
                legacyFiles = collected
            }
        }
    }

    func refreshAllWorkspaces(knownConversationIds: [String] = []) {
        ensureRootDirectory()
        refreshFiles(for: nil)

        var targetIds = Set(knownConversationIds.compactMap { Self.normalizedConversationId($0) })
        targetIds.formUnion(filesByConversation.keys)

        let convsRoot = Self.workspaceRootURL.appendingPathComponent(Self.conversationsDirectoryName, isDirectory: true)
        if let subdirs = try? FileManager.default.contentsOfDirectory(
            at: convsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in subdirs {
                let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir, let safeId = Self.normalizedConversationId(dir.lastPathComponent) {
                    targetIds.insert(safeId)
                }
            }
        }

        for id in targetIds {
            refreshFiles(for: id)
        }
    }

    func otherWorkspaceGroups(
        excluding currentConversationId: String,
        conversations: [Conversation]
    ) -> [WorkspaceConversationGroup] {
        let currentNormalized = Self.normalizedConversationId(currentConversationId)
        var groups: [WorkspaceConversationGroup] = []
        var visitedIds = Set<String>()

        for conv in conversations {
            guard let id = Self.normalizedConversationId(conv.id),
                  id != currentNormalized else { continue }
            visitedIds.insert(id)
            let items = files(for: id)
            guard !items.isEmpty else { continue }
            let trimmedTitle = conv.title.trimmingCharacters(in: .whitespacesAndNewlines)
            groups.append(
                WorkspaceConversationGroup(
                    conversationId: id,
                    title: trimmedTitle.isEmpty ? "未命名对话" : trimmedTitle,
                    files: items
                )
            )
        }

        let extraIds = filesByConversation.keys
            .filter { $0 != currentNormalized && !visitedIds.contains($0) }
            .sorted()
        for id in extraIds {
            let items = files(for: id)
            guard !items.isEmpty else { continue }
            groups.append(
                WorkspaceConversationGroup(
                    conversationId: id,
                    title: "其他对话 (\(id.prefix(6)))",
                    files: items
                )
            )
        }

        if !legacyFiles.isEmpty {
            groups.append(
                WorkspaceConversationGroup(
                    conversationId: nil,
                    title: "公共 / 历史文件",
                    files: legacyFiles
                )
            )
        }

        return groups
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

    nonisolated static func resolvedURL(for normalizedPath: String, conversationId: String? = nil) throws -> URL {
        let root = rootURL(for: conversationId)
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

    private func resolvedURL(for normalizedPath: String, conversationId: String? = nil) throws -> URL {
        try Self.resolvedURL(for: normalizedPath, conversationId: conversationId)
    }

    func item(for relativePath: String, conversationId: String? = nil) -> WorkspaceFileItem? {
        guard let normalized = try? normalizeRelativePath(relativePath) else { return nil }
        return files(for: conversationId).first(where: { $0.relativePath == normalized })
    }

    func readRawText(relativePath: String, conversationId: String? = nil) -> String? {
        guard let normalized = try? normalizeRelativePath(relativePath),
              let url = try? resolvedURL(for: normalized, conversationId: conversationId),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return Self.decodeText(from: data)
    }

    nonisolated static func decodeText(from data: Data) -> String? {
        let encodings: [String.Encoding] = [.utf8, .gb18030, .utf16, .ascii, .isoLatin1]
        for enc in encodings {
            if let decoded = String(data: data, encoding: enc) {
                return decoded
            }
        }
        return nil
    }

    @discardableResult
    func saveFileData(relativePath: String, data: Data, conversationId: String? = nil) throws -> WorkspaceFileItem {
        ensureRootDirectory()
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalized = try normalizeRelativePath(relativePath)
        let targetURL = try resolvedURL(for: normalized, conversationId: normalizedId)
        let parent = targetURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try data.write(to: targetURL, options: .atomic)
        refreshFiles(for: normalizedId)
        if let saved = files(for: normalizedId).first(where: { $0.relativePath == normalized }) {
            return saved
        }
        return WorkspaceFileItem(
            conversationId: normalizedId,
            name: targetURL.lastPathComponent,
            relativePath: normalized,
            fileSize: data.count,
            lineCount: Self.countLines(in: data),
            updatedAt: Date()
        )
    }

    @discardableResult
    func saveFile(relativePath: String, content: String, conversationId: String? = nil) throws -> WorkspaceFileItem {
        guard let data = content.data(using: .utf8) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "无法以 UTF-8 编码文件内容"]
            )
        }
        return try saveFileData(relativePath: relativePath, data: data, conversationId: conversationId)
    }

    @discardableResult
    func saveImportedFile(preferredName: String, content: String, conversationId: String? = nil) throws -> WorkspaceFileItem {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalized = try normalizeRelativePath(preferredName)
        refreshFiles(for: normalizedId)
        if let existing = item(for: normalized, conversationId: normalizedId) {
            if readRawText(relativePath: normalized, conversationId: normalizedId) == content {
                return existing
            }
            let uniquePath = uniqueSuggestedPath(preferredName: normalized, conversationId: normalizedId)
            return try saveFile(relativePath: uniquePath, content: content, conversationId: normalizedId)
        }
        return try saveFile(relativePath: normalized, content: content, conversationId: normalizedId)
    }

    @discardableResult
    func importFileFromOtherWorkspace(_ sourceItem: WorkspaceFileItem, into targetConversationId: String) throws -> WorkspaceFileItem {
        let sourceId = Self.normalizedConversationId(sourceItem.conversationId)
        let targetId = Self.normalizedConversationId(targetConversationId)
        if sourceId == targetId {
            return sourceItem
        }
        let normalized = try normalizeRelativePath(sourceItem.relativePath)
        let sourceURL = try resolvedURL(for: normalized, conversationId: sourceId)
        let data = try Data(contentsOf: sourceURL)
        if let text = Self.decodeText(from: data) {
            return try saveImportedFile(preferredName: normalized, content: text, conversationId: targetId)
        }
        refreshFiles(for: targetId)
        if let existing = item(for: normalized, conversationId: targetId),
           let existingURL = try? resolvedURL(for: normalized, conversationId: targetId),
           let existingData = try? Data(contentsOf: existingURL),
           existingData == data {
            return existing
        }
        let uniquePath = uniqueSuggestedPath(preferredName: normalized, conversationId: targetId)
        return try saveFileData(relativePath: uniquePath, data: data, conversationId: targetId)
    }

    func deleteFile(relativePath: String, conversationId: String? = nil) throws {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalized = try normalizeRelativePath(relativePath)
        let targetURL = try resolvedURL(for: normalized, conversationId: normalizedId)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "文件不存在: \(normalized)"]
            )
        }
        try FileManager.default.removeItem(at: targetURL)
        refreshFiles(for: normalizedId)
    }

    @discardableResult
    func renameFile(from oldPath: String, to newPath: String, conversationId: String? = nil) throws -> WorkspaceFileItem {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalizedOld = try normalizeRelativePath(oldPath)
        let normalizedNew = try normalizeRelativePath(newPath)
        let oldURL = try resolvedURL(for: normalizedOld, conversationId: normalizedId)
        let newURL = try resolvedURL(for: normalizedNew, conversationId: normalizedId)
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
        refreshFiles(for: normalizedId)
        if let updated = files(for: normalizedId).first(where: { $0.relativePath == normalizedNew }) {
            return updated
        }
        let data = (try? Data(contentsOf: newURL)) ?? Data()
        return WorkspaceFileItem(
            conversationId: normalizedId,
            name: newURL.lastPathComponent,
            relativePath: normalizedNew,
            fileSize: data.count,
            lineCount: Self.countLines(in: data),
            updatedAt: Date()
        )
    }

    func readFileFormatted(
        relativePath: String,
        startLine: Int?,
        endLine: Int?,
        conversationId: String? = nil
    ) throws -> String {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalized = try normalizeRelativePath(relativePath)
        let url = try resolvedURL(for: normalized, conversationId: normalizedId)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "当前对话工作区中不存在文件: \(normalized)"]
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
        let reqEnd = min(total, max(reqStart, endLine ?? total))

        guard reqStart <= total else {
            return "文件 \(normalized) 共 \(total) 行，请求的起始行 \(reqStart) 超出范围。"
        }

        var outputLines: [String] = []
        var totalChars = 0
        let maxChars = 250_000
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
            header += " — 后续还有 \(total - actualEnd) 行，可继续传入 start_line=\(actualEnd + 1) 读取剩余内容。"
        }
        return header + "\n" + outputLines.joined(separator: "\n")
    }

    func searchFiles(
        query: String,
        relativePath: String?,
        contextLines: Int = 2,
        conversationId: String? = nil
    ) throws -> String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 8,
                userInfo: [NSLocalizedDescriptionKey: "搜索关键词不能为空"]
            )
        }

        let normalizedId = Self.normalizedConversationId(conversationId)
        refreshFiles(for: normalizedId)
        let scopedFiles = files(for: normalizedId)

        let targets: [WorkspaceFileItem]
        let isSingleFileScope: Bool
        if let relativePath, !relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = try normalizeRelativePath(relativePath)
            guard let item = scopedFiles.first(where: { $0.relativePath == normalized }) else {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "当前对话工作区中不存在文件: \(normalized)"]
                )
            }
            targets = [item]
            isSingleFileScope = true
        } else {
            targets = scopedFiles
            isSingleFileScope = false
        }

        let clampedContext = max(0, min(8, contextLines))
        let maxLinePreviewChars = isSingleFileScope ? 500 : 280
        let maxTotalChars = 16_000
        let maxMatchBlocks = 40

        var matchBlockCount = 0
        var totalMatchLines = 0
        var outputChunks: [String] = []
        var accumulatedChars = 0
        var truncatedByBudget = false

        for file in targets {
            guard let text = readRawText(relativePath: file.relativePath, conversationId: normalizedId) else { continue }
            let lines = text.components(separatedBy: "\n")
            var hitIndices: [Int] = []
            for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(trimmedQuery) {
                hitIndices.append(idx)
            }
            guard !hitIndices.isEmpty else { continue }
            totalMatchLines += hitIndices.count

            // 合并相邻或重叠的上下文窗口，避免重复输出同一片段
            var windows: [ClosedRange<Int>] = []
            for idx in hitIndices {
                let low = max(0, idx - clampedContext)
                let high = min(lines.count - 1, idx + clampedContext)
                if let last = windows.last, low <= last.upperBound + 1 {
                    windows[windows.count - 1] = last.lowerBound...max(last.upperBound, high)
                } else {
                    windows.append(low...high)
                }
            }

            for window in windows {
                if matchBlockCount >= maxMatchBlocks || accumulatedChars >= maxTotalChars {
                    truncatedByBudget = true
                    break
                }
                var windowLines: [String] = ["[\(file.relativePath) L\(window.lowerBound + 1)-\(window.upperBound + 1)]"]
                for idx in window {
                    let rawLine = lines[idx]
                    let preview = rawLine.count > maxLinePreviewChars
                        ? String(rawLine.prefix(maxLinePreviewChars)) + "…"
                        : rawLine
                    windowLines.append("L\(idx + 1): \(preview)")
                }
                let block = windowLines.joined(separator: "\n")
                if accumulatedChars + block.count > maxTotalChars && !outputChunks.isEmpty {
                    truncatedByBudget = true
                    break
                }
                outputChunks.append(block)
                accumulatedChars += block.count + 2
                matchBlockCount += 1
            }

            if truncatedByBudget {
                break
            }
        }

        if outputChunks.isEmpty {
            return "未在当前对话工作区文件中找到「\(trimmedQuery)」。"
        }
        let header = truncatedByBudget
            ? "共找到 \(totalMatchLines) 行匹配（已展示前 \(matchBlockCount) 处片段，建议缩小搜索关键词）："
            : "共找到 \(totalMatchLines) 行匹配（\(matchBlockCount) 处片段）："
        return header + "\n" + outputChunks.joined(separator: "\n\n")
    }

    struct EditOperation {
        let oldText: String?
        let newText: String
        let startLine: Int?
        let endLine: Int?
        let replaceAll: Bool
    }

    private static func truncateLinePreview(_ line: String, maxChars: Int = 140) -> String {
        line.count > maxChars ? String(line.prefix(maxChars)) + "…" : line
    }

    private static func closestSnippetHint(for target: String, in content: String) -> String? {
        let fileLines = content.components(separatedBy: "\n")
        guard !fileLines.isEmpty else { return nil }
        let targetLines = target
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !targetLines.isEmpty else { return nil }

        let targetSet = Set(targetLines)
        let firstAnchor = targetLines[0]
        var bestIndex: Int? = nil
        var bestScore = 0

        for idx in fileLines.indices {
            let trimmed = fileLines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var score = 0
            if trimmed == firstAnchor {
                score += 10
            } else if firstAnchor.count >= 4 && (trimmed.contains(firstAnchor) || firstAnchor.contains(trimmed)) {
                score += 6
            } else if targetSet.contains(trimmed) {
                score += 4
            } else {
                continue
            }

            let windowEnd = min(fileLines.count, idx + min(12, targetLines.count + 3))
            if windowEnd > idx + 1 {
                for j in (idx + 1)..<windowEnd {
                    let cand = fileLines[j].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cand.isEmpty && targetSet.contains(cand) {
                        score += 3
                    }
                }
            }

            if score > bestScore {
                bestScore = score
                bestIndex = idx
            }
        }

        guard let anchorIdx = bestIndex else { return nil }
        let start = max(0, anchorIdx - 1)
        let end = min(fileLines.count - 1, anchorIdx + min(4, max(2, targetLines.count)))
        var previewLines: [String] = []
        var totalChars = 0
        for idx in start...end {
            let lineText = "L\(idx + 1): \(truncateLinePreview(fileLines[idx], maxChars: 120))"
            if totalChars + lineText.count > 520 && !previewLines.isEmpty {
                break
            }
            previewLines.append(lineText)
            totalChars += lineText.count + 1
        }
        return previewLines.isEmpty ? nil : previewLines.joined(separator: "\n")
    }

    private static func formatCompactDiffBlock(
        oldLines: [String],
        newLines: [String],
        startLine: Int,
        maxPerSide: Int = 3
    ) -> String {
        var parts: [String] = []
        if !oldLines.isEmpty {
            let slice = oldLines.prefix(maxPerSide)
            for (offset, line) in slice.enumerated() {
                parts.append("  - L\(startLine + offset): \(truncateLinePreview(line))")
            }
            if oldLines.count > maxPerSide {
                parts.append("  - ...（其余 \(oldLines.count - maxPerSide) 行已省略）")
            }
        }
        if !newLines.isEmpty {
            let slice = newLines.prefix(maxPerSide)
            for (offset, line) in slice.enumerated() {
                parts.append("  + L\(startLine + offset): \(truncateLinePreview(line))")
            }
            if newLines.count > maxPerSide {
                parts.append("  + ...（其余 \(newLines.count - maxPerSide) 行已省略）")
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func applyEditOperation(
        _ op: EditOperation,
        to updated: inout String,
        normalizedPath: String
    ) throws -> (summary: String, diff: String?) {
        let normalizedNew = op.newText.replacingOccurrences(of: "\r\n", with: "\n")

        if let oldRaw = op.oldText, !oldRaw.isEmpty {
            let normalizedOld = oldRaw.replacingOccurrences(of: "\r\n", with: "\n")
            var matchCount = 0
            var searchStart = updated.startIndex
            while let range = updated.range(of: normalizedOld, range: searchStart..<updated.endIndex) {
                matchCount += 1
                searchStart = range.upperBound
            }

            guard matchCount > 0 else {
                var errMsg = "在 \(normalizedPath) 中未找到要替换的精确文本片段。请核对缩进、空格与换行后再匹配。"
                if let hint = closestSnippetHint(for: normalizedOld, in: updated) {
                    errMsg += "\n最接近的现有片段：\n\(hint)"
                }
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 9,
                    userInfo: [NSLocalizedDescriptionKey: errMsg]
                )
            }
            if matchCount > 1 && !op.replaceAll {
                throw NSError(
                    domain: "LocalWorkspace",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "在 \(normalizedPath) 中找到 \(matchCount) 处匹配；请补充更多上下文使其唯一，或设置 replace_all=true。"]
                )
            }

            if op.replaceAll {
                updated = updated.replacingOccurrences(of: normalizedOld, with: normalizedNew)
                return ("替换全部 \(matchCount) 处匹配", nil)
            } else if let range = updated.range(of: normalizedOld) {
                let prefixLines = updated[..<range.lowerBound].filter { $0 == "\n" }.count + 1
                updated.replaceSubrange(range, with: normalizedNew)
                let oldLines = normalizedOld.components(separatedBy: "\n")
                let newLines = normalizedNew.isEmpty ? [] : normalizedNew.components(separatedBy: "\n")
                let diff = formatCompactDiffBlock(oldLines: oldLines, newLines: newLines, startLine: prefixLines)
                return ("第 \(prefixLines) 行附近（原 \(oldLines.count) 行 -> 新 \(newLines.count) 行）", diff.isEmpty ? nil : diff)
            }
            return ("", nil)
        } else if let sLine = op.startLine {
            var lines = updated.components(separatedBy: "\n")
            let total = lines.count
            let clampedStart = max(1, min(sLine, total + 1))
            let effectiveEnd = op.endLine ?? clampedStart
            let summary: String
            let diff: String?

            if effectiveEnd == clampedStart - 1 {
                let insertLines = normalizedNew.isEmpty ? [] : normalizedNew.components(separatedBy: "\n")
                lines.insert(contentsOf: insertLines, at: clampedStart - 1)
                summary = "在第 \(clampedStart) 行前插入 \(insertLines.count) 行"
                let d = formatCompactDiffBlock(oldLines: [], newLines: insertLines, startLine: clampedStart)
                diff = d.isEmpty ? nil : d
            } else {
                guard clampedStart <= total, effectiveEnd >= clampedStart, effectiveEnd <= total else {
                    throw NSError(
                        domain: "LocalWorkspace",
                        code: 11,
                        userInfo: [NSLocalizedDescriptionKey: "行号范围 L\(sLine)-L\(effectiveEnd) 超出文件总行数 \(total)"]
                    )
                }
                let removedLines = Array(lines[(clampedStart - 1)..<effectiveEnd])
                let replacementLines = normalizedNew.isEmpty ? [] : normalizedNew.components(separatedBy: "\n")
                lines.replaceSubrange((clampedStart - 1)..<effectiveEnd, with: replacementLines)
                summary = "替换第 \(clampedStart)-\(effectiveEnd) 行（新 \(replacementLines.count) 行）"
                let d = formatCompactDiffBlock(oldLines: removedLines, newLines: replacementLines, startLine: clampedStart)
                diff = d.isEmpty ? nil : d
            }
            updated = lines.joined(separator: "\n")
            return (summary, diff)
        } else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 12,
                userInfo: [NSLocalizedDescriptionKey: "请提供 old_text 或 start_line/end_line 指定要修改的位置。"]
            )
        }
    }

    func editFile(
        relativePath: String,
        oldText: String?,
        newText: String,
        startLine: Int?,
        endLine: Int?,
        replaceAll: Bool,
        edits: [EditOperation]? = nil,
        conversationId: String? = nil
    ) throws -> String {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let normalized = try normalizeRelativePath(relativePath)
        guard let original = readRawText(relativePath: normalized, conversationId: normalizedId) else {
            throw NSError(
                domain: "LocalWorkspace",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "当前对话工作区中不存在可编辑文本文件: \(normalized)"]
            )
        }

        let operations: [EditOperation]
        if let edits, !edits.isEmpty {
            operations = edits
        } else {
            operations = [
                EditOperation(
                    oldText: oldText,
                    newText: newText,
                    startLine: startLine,
                    endLine: endLine,
                    replaceAll: replaceAll
                )
            ]
        }

        var updated = original.replacingOccurrences(of: "\r\n", with: "\n")
        var summaries: [String] = []
        var diffBlocks: [String] = []
        var diffCharBudget = 1_800
        summaries.reserveCapacity(operations.count)

        for (idx, op) in operations.enumerated() {
            do {
                let result = try Self.applyEditOperation(op, to: &updated, normalizedPath: normalized)
                if !result.summary.isEmpty {
                    summaries.append(result.summary)
                }
                if let diff = result.diff, diffCharBudget > 0 {
                    let header = operations.count > 1 ? "[第 \(idx + 1) 处]" : nil
                    let block = header.map { "\($0)\n\(diff)" } ?? diff
                    if block.count <= diffCharBudget || diffBlocks.isEmpty {
                        diffBlocks.append(block)
                        diffCharBudget -= block.count
                    }
                }
            } catch {
                if operations.count > 1 {
                    throw NSError(
                        domain: "LocalWorkspace",
                        code: (error as NSError).code,
                        userInfo: [NSLocalizedDescriptionKey: "批量修改第 \(idx + 1)/\(operations.count) 处失败（整文件未改动）：\(error.localizedDescription)"]
                    )
                }
                throw error
            }
        }

        let saved = try saveFile(relativePath: normalized, content: updated, conversationId: normalizedId)
        let baseMessage: String
        if operations.count > 1 {
            baseMessage = "已批量原地修改 \(saved.relativePath)（共 \(operations.count) 处：\(summaries.joined(separator: "；"))）。当前文件共 \(saved.lineCount) 行（\(saved.formattedByteSize)）。"
        } else {
            baseMessage = "已原地修改 \(saved.relativePath)：\(summaries.first ?? "")。当前文件共 \(saved.lineCount) 行（\(saved.formattedByteSize)）。"
        }
        guard !diffBlocks.isEmpty else {
            return baseMessage
        }
        return baseMessage + "\n变更预览：\n" + diffBlocks.joined(separator: "\n")
    }

    func catalogNotice(for conversationId: String? = nil, inputBudgetTokens: Int = 128_000) -> String? {
        let normalizedId = Self.normalizedConversationId(conversationId)
        Self.ensureCachePopulated(for: normalizedId)
        let cacheKey = normalizedId ?? "__legacy__"
        let currentVersion = WorkspaceMetadataCacheBox.shared.currentVersion(for: normalizedId)
        if let cached = catalogNoticeCache[cacheKey],
           cached.version == currentVersion,
           cached.inputBudgetTokens == inputBudgetTokens {
            return cached.notice
        }
        let scopedFiles = files(for: normalizedId)
        let result = Self.buildCatalogNotice(
            scopedFiles: scopedFiles,
            normalizedId: normalizedId,
            inputBudgetTokens: inputBudgetTokens
        )
        catalogNoticeCache[cacheKey] = CachedCatalogNotice(
            version: currentVersion,
            inputBudgetTokens: inputBudgetTokens,
            notice: result
        )
        return result
    }

    func catalogNoticeInBackground(for conversationId: String? = nil, inputBudgetTokens: Int = 128_000) async -> String? {
        let normalizedId = Self.normalizedConversationId(conversationId)
        let cacheKey = normalizedId ?? "__legacy__"
        let currentVersion = WorkspaceMetadataCacheBox.shared.currentVersion(for: normalizedId)
        if let cached = catalogNoticeCache[cacheKey],
           cached.version == currentVersion,
           cached.inputBudgetTokens == inputBudgetTokens {
            return cached.notice
        }
        let scopedFiles = files(for: normalizedId)
        let result = await Task.detached(priority: .userInitiated) {
            Self.buildCatalogNotice(
                scopedFiles: scopedFiles,
                normalizedId: normalizedId,
                inputBudgetTokens: inputBudgetTokens
            )
        }.value
        guard !Task.isCancelled else { return result }
        catalogNoticeCache[cacheKey] = CachedCatalogNotice(
            version: WorkspaceMetadataCacheBox.shared.currentVersion(for: normalizedId),
            inputBudgetTokens: inputBudgetTokens,
            notice: result
        )
        return result
    }

    nonisolated private static func buildCatalogNotice(
        scopedFiles: [WorkspaceFileItem],
        normalizedId: String?,
        inputBudgetTokens: Int
    ) -> String {
        ensureCachePopulated(for: normalizedId)

        let header = """
        [当前运行环境与本对话独立工作区]
        你运行在 iOS 客户端 OpenMCP 中，没有桌面终端或 Shell 执行权限，无法直接访问设备系统路径或自动执行脚本；应用为当前对话独立分配了持久化本地文件工作区（默认与其他对话隔离，仅包含本对话文件及用户手动引入的文件；用户也可在系统「文件」App 中查看），并已直接为你挂载内置文件工具（workspace_list_files / workspace_read_file / workspace_search_files / workspace_write_file / workspace_edit_file / workspace_delete_file）。
        """

        // 自动将当前对话中非溢出、可读且不超出上下文总预算的本地文件全文注入上下文
        let autoInjectBudgetChars = max(16_000, inputBudgetTokens * 2)
        var injectedCharTotal = 0
        var injectedPaths: Set<String> = []
        var injectedBlocks: [String] = []

        let candidateFiles = scopedFiles
            .filter { !$0.relativePath.hasPrefix("tool_outputs/") }
            .sorted { $0.updatedAt > $1.updatedAt }

        for file in candidateFiles {
            guard file.fileSize <= autoInjectBudgetChars * 3,
                  let normalized = try? normalizeRelativePath(file.relativePath),
                  let url = try? resolvedURL(for: normalized, conversationId: normalizedId),
                  let data = try? Data(contentsOf: url),
                  let rawText = decodeText(from: data) else {
                continue
            }
            let normalizedText = rawText.replacingOccurrences(of: "\r\n", with: "\n")
            let lines = normalizedText.components(separatedBy: "\n")
            var numberedLines: [String] = []
            numberedLines.reserveCapacity(lines.count)
            for (idx, line) in lines.enumerated() {
                numberedLines.append("L\(idx + 1): \(line)")
            }
            let body = numberedLines.joined(separator: "\n")
            let block = """
            === 文件: \(file.relativePath) (共 \(file.lineCount) 行, \(file.formattedByteSize)) ===
            \(body)
            === 文件结束: \(file.relativePath) ===
            """
            guard block.count <= autoInjectBudgetChars,
                  injectedCharTotal + block.count <= autoInjectBudgetChars else {
                continue
            }
            injectedPaths.insert(file.relativePath)
            injectedBlocks.append(block)
            injectedCharTotal += block.count
        }

        let filesSection: String
        if scopedFiles.isEmpty {
            filesSection = "当前对话工作区状态：暂无文件。"
        } else {
            let listed = scopedFiles.prefix(40).map { file in
                let tag: String
                if injectedPaths.contains(file.relativePath) {
                    tag = " [全文已直接注入下文]"
                } else if file.relativePath.hasPrefix("tool_outputs/") {
                    tag = " [溢出结果，按需搜索/分段读取]"
                } else {
                    tag = " [未全文注入，按需搜索/局部读取]"
                }
                return "- \(file.relativePath) (\(file.lineCount) 行, \(file.formattedByteSize))\(tag)"
            }
            let extra = scopedFiles.count > 40 ? "\n- ... 另有 \(scopedFiles.count - 40) 个文件可通过 workspace_list_files 查看" : ""
            filesSection = "当前对话工作区文件（\(scopedFiles.count) 个）：\n\(listed.joined(separator: "\n"))\(extra)"
        }

        let rules = """
        自主文件协作规范：
        1. 当你需要为用户编写脚本、配置文件、多行代码或可复用文档时，请直接调用 workspace_write_file 自主创建并注入到当前对话工作区（不必等待用户手动点击保存或手动复制），在回复中告知保存路径与简要说明即可，不要重复贴出整份完整代码；
        2. 对于下方「当前对话工作区文件全文」中已完整注入的文件，你已直接拥有最新完整内容与行号——严禁再调用 workspace_read_file 重复读取！请直接分析或调用 workspace_edit_file 原地局部修改；若同一文件需修改多处位置，务必优先在单次 workspace_edit_file 调用中通过 edits 数组批量提交全部改动，不要拆成几十次零碎调用；
        3. 仅当目标文件未全文注入（如超大文件或 tool_outputs/ 溢出文件）时，先用 workspace_search_files 定位关键行号后再按需局部读取；
        4. 禁止自动执行脚本；整文件覆写（overwrite=true）或删除（confirm=true）属于破坏性操作，仅在用户明确要求时执行，避免默认静默覆盖或删除。
        """

        var sections = [header, filesSection, rules]
        if !injectedBlocks.isEmpty {
            sections.append("[当前对话工作区文件全文（实时最新内容）]\n" + injectedBlocks.joined(separator: "\n\n"))
        }
        return sections.joined(separator: "\n")
    }

    func urlForFile(relativePath: String, conversationId: String? = nil) -> URL? {
        guard let normalized = try? normalizeRelativePath(relativePath),
              let url = try? resolvedURL(for: normalized, conversationId: conversationId),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func uniqueSuggestedPath(preferredName: String, conversationId: String? = nil) -> String {
        let base = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = base.isEmpty ? "script.txt" : base
        guard item(for: safeBase, conversationId: conversationId) != nil else { return safeBase }
        let ext = (safeBase as NSString).pathExtension
        let stem = (safeBase as NSString).deletingPathExtension
        var idx = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)_\(idx)" : "\(stem)_\(idx).\(ext)"
            if item(for: candidate, conversationId: conversationId) == nil {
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
                "description": "读取本地工作区中的指定文本或脚本文件内容，支持按 start_line/end_line 局部读取。修改大文件前请先用 workspace_search_files 定位行号，禁止对同一文件连续翻页通读。",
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
                "description": "在本地工作区文件或指定文件中搜索关键词并返回所在行号及前后上下文片段（修改文件前优先使用此工具直接定位，避免多次分段读取）。",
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
                        ],
                        "context_lines": [
                            "type": "integer",
                            "description": "可选，每条匹配前后附带的上下文行数（默认 2，范围 0-8）"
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
                "description": "原地局部修改本地工作区中的现有文件。单处修改可传 old_text + new_text（或 start_line + end_line + new_text）；若需修改同一文件的多处位置，请传入 edits 数组在单次调用中批量完成，避免拆成多次调用。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "要修改的本地工作区文件相对路径"
                        ],
                        "edits": [
                            "type": "array",
                            "description": "可选，批量修改列表；单次调用可按顺序执行多处局部替换（优先使用 old_text + new_text；若使用 start_line/end_line 建议按行号从大到小排列）",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "old_text": [
                                        "type": "string",
                                        "description": "原文件中需要替换的精确文本片段"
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
                                "required": ["new_text"]
                            ]
                        ],
                        "old_text": [
                            "type": "string",
                            "description": "单处修改时：原文件中需要替换的精确文本片段（建议包含前后几行保证唯一）"
                        ],
                        "new_text": [
                            "type": "string",
                            "description": "单处修改时：替换后的新文本（传空字符串可删除目标内容）"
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
                    "required": ["path"]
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
    static func execute(
        name: String,
        argumentsJSON: String,
        conversationId: String? = nil
    ) -> (output: String, error: String?) {
        let args = parseJSON(argumentsJSON)
        let manager = LocalWorkspaceManager.shared
        let scopeId = LocalWorkspaceManager.normalizedConversationId(conversationId)

        do {
            switch name {
            case listFilesName:
                manager.refreshFiles(for: scopeId)
                let scopedFiles = manager.files(for: scopeId)
                if scopedFiles.isEmpty {
                    return ("当前对话工作区暂时没有保存任何文件。", nil)
                }
                let lines = scopedFiles.map {
                    "- \($0.relativePath) (\($0.lineCount) 行, \($0.formattedByteSize))"
                }
                return ("当前对话工作区共有 \(scopedFiles.count) 个文件：\n" + lines.joined(separator: "\n"), nil)

            case readFileName:
                let path = (args["path"] as? String) ?? ""
                let startLine = intValue(args["start_line"])
                let endLine = intValue(args["end_line"])
                let text = try manager.readFileFormatted(
                    relativePath: path,
                    startLine: startLine,
                    endLine: endLine,
                    conversationId: scopeId
                )
                return (text, nil)

            case searchFilesName:
                let query = (args["query"] as? String) ?? ""
                let path = args["path"] as? String
                let contextLines = intValue(args["context_lines"]) ?? 2
                let result = try manager.searchFiles(
                    query: query,
                    relativePath: path,
                    contextLines: contextLines,
                    conversationId: scopeId
                )
                return (result, nil)

            case writeFileName:
                let path = (args["path"] as? String) ?? ""
                let content = (args["content"] as? String) ?? ""
                let overwrite = (args["overwrite"] as? Bool) ?? false
                let normalized = try manager.normalizeRelativePath(path)
                manager.refreshFiles(for: scopeId)
                let existed = manager.item(for: normalized, conversationId: scopeId) != nil
                if existed && !overwrite {
                    let msg = "目标文件 \(normalized) 已存在。为避免默认静默覆盖，局部修改请改用 \(editFileName)；如确需整文件覆盖，请显式传入 overwrite=true。"
                    return ("Error: \(msg)", msg)
                }
                let saved = try manager.saveFile(relativePath: normalized, content: content, conversationId: scopeId)
                let verb = existed ? "已覆盖写入当前对话工作区文件" : "已创建当前对话工作区文件"
                return ("\(verb)：\(saved.relativePath)（\(saved.lineCount) 行，\(saved.formattedByteSize)）。", nil)

            case editFileName:
                let path = (args["path"] as? String) ?? ""
                let oldText = args["old_text"] as? String
                let newText = (args["new_text"] as? String) ?? ""
                let startLine = intValue(args["start_line"])
                let endLine = intValue(args["end_line"])
                let replaceAll = (args["replace_all"] as? Bool) ?? false
                let batchEdits: [LocalWorkspaceManager.EditOperation]? = (args["edits"] as? [[String: Any]])?.map { item in
                    LocalWorkspaceManager.EditOperation(
                        oldText: item["old_text"] as? String,
                        newText: (item["new_text"] as? String) ?? "",
                        startLine: intValue(item["start_line"]),
                        endLine: intValue(item["end_line"]),
                        replaceAll: (item["replace_all"] as? Bool) ?? false
                    )
                }
                let result = try manager.editFile(
                    relativePath: path,
                    oldText: oldText,
                    newText: newText,
                    startLine: startLine,
                    endLine: endLine,
                    replaceAll: replaceAll,
                    edits: batchEdits,
                    conversationId: scopeId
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
                try manager.deleteFile(relativePath: normalized, conversationId: scopeId)
                return ("已删除当前对话工作区文件：\(normalized)。", nil)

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
