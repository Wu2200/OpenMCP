import Foundation
import SwiftUI
import Security
import UIKit

class DataStorage: ObservableObject {
    static let shared = DataStorage()

    private enum SecureStore {
        enum LoadResult {
            case found(String)
            case notFound
            case failed(OSStatus)
        }

        private static let lock = NSLock()
        private static let expectedTokenServerIdsKey = "OpenMCP_MCPServerTokenIds"
        private static var unreadableKeys: Set<String> = []
        private static var explicitTokenClears: Set<String> = []
        private static var diagnosticNotes: [String] = []

        private static func recordNote(_ note: String) {
            lock.lock()
            if !diagnosticNotes.contains(note) {
                diagnosticNotes.append(note)
            }
            lock.unlock()
            NSLog("[OpenMCP][SecureStore] %@", note)
        }

        private static func recordUnreadable(key: String, status: OSStatus) {
            lock.lock()
            unreadableKeys.insert(key)
            let note = "Keychain 读取失败 (\(key)): OSStatus \(status)"
            if !diagnosticNotes.contains(note) {
                diagnosticNotes.append(note)
            }
            lock.unlock()
            NSLog("[OpenMCP][SecureStore] %@", note)
        }

        static func recordMissingToken(key: String, reason: String) {
            recordNote("Keychain 缺失已保存令牌 (\(key)): \(reason)")
        }

        private static func recordSaveFailure(key: String, operation: String, status: OSStatus) {
            let note = "Keychain 写入失败 (\(key), \(operation)): OSStatus \(status)"
            recordNote(note)
            DispatchQueue.main.async {
                let notes = consumeDiagnosticNotes()
                guard !notes.isEmpty else { return }
                _ = AppLogManager.shared.log(
                    category: .error,
                    level: .warning,
                    title: "Keychain 写入或读取异常",
                    summary: notes.first ?? "密钥存储操作失败",
                    details: notes.joined(separator: "\n")
                )
            }
        }

        private static func clearUnreadable(key: String) {
            lock.lock()
            unreadableKeys.remove(key)
            lock.unlock()
        }

        private static func isUnreadable(key: String) -> Bool {
            lock.lock()
            let blocked = unreadableKeys.contains(key)
            lock.unlock()
            return blocked
        }

        static func hasUnreadableKeys() -> Bool {
            lock.lock()
            let hasAny = !unreadableKeys.isEmpty
            lock.unlock()
            return hasAny
        }

        static func isTokenExpected(forServerId id: String) -> Bool {
            lock.lock()
            let list = UserDefaults.standard.stringArray(forKey: expectedTokenServerIdsKey) ?? []
            lock.unlock()
            return list.contains(id)
        }

        static func setTokenExpected(_ expected: Bool, forServerId id: String) {
            lock.lock()
            var ids = Set(UserDefaults.standard.stringArray(forKey: expectedTokenServerIdsKey) ?? [])
            if expected {
                if ids.insert(id).inserted {
                    UserDefaults.standard.set(Array(ids).sorted(), forKey: expectedTokenServerIdsKey)
                }
            } else {
                if ids.remove(id) != nil {
                    UserDefaults.standard.set(Array(ids).sorted(), forKey: expectedTokenServerIdsKey)
                }
            }
            lock.unlock()
        }

        static func markExplicitTokenClear(serverId: String) {
            lock.lock()
            explicitTokenClears.insert(serverId)
            lock.unlock()
        }

        static func clearExplicitTokenClear(serverId: String) {
            lock.lock()
            explicitTokenClears.remove(serverId)
            lock.unlock()
        }

        static func consumeExplicitTokenClear(serverId: String) -> Bool {
            lock.lock()
            let removed = explicitTokenClears.remove(serverId) != nil
            lock.unlock()
            return removed
        }

        static func consumeDiagnosticNotes() -> [String] {
            lock.lock()
            let notes = diagnosticNotes
            diagnosticNotes.removeAll()
            lock.unlock()
            return notes
        }

        static func loadResult(key: String, silent: Bool = false) -> LoadResult {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "OpenMCP",
                kSecAttrAccount as String: key,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess {
                guard let data = result as? Data,
                      let string = String(data: data, encoding: .utf8) else {
                    if !silent {
                        recordUnreadable(key: key, status: errSecDecode)
                    }
                    return .failed(errSecDecode)
                }
                clearUnreadable(key: key)
                return .found(string)
            }
            if status == errSecItemNotFound {
                clearUnreadable(key: key)
                return .notFound
            }
            if !silent {
                recordUnreadable(key: key, status: status)
            }
            return .failed(status)
        }

        static func load(key: String) -> String? {
            if case .found(let value) = loadResult(key: key) {
                return value
            }
            return nil
        }

        static func save(_ value: String, key: String) -> Bool {
            // 若该键在启动读取时发生非 NotFound 错误（如锁屏/权限/签名变更临时不可读），拒绝用空值覆盖真实密钥
            if value.isEmpty && isUnreadable(key: key) {
                return false
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "OpenMCP",
                kSecAttrAccount as String: key
            ]
            guard let data = value.data(using: .utf8) else { return false }
            let attributes: [String: Any] = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecSuccess {
                if !value.isEmpty {
                    clearUnreadable(key: key)
                }
                return true
            }
            guard status == errSecItemNotFound else {
                recordSaveFailure(key: key, operation: "update", status: status)
                return false
            }
            var insertQuery = query
            insertQuery[kSecValueData as String] = data
            insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(insertQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                if !value.isEmpty {
                    clearUnreadable(key: key)
                }
                return true
            }
            recordSaveFailure(key: key, operation: "add", status: addStatus)
            return false
        }

        static func remove(key: String, force: Bool = false) {
            // 自动持久化时拒绝删除启动读取失败的 Keychain 项，防止临时故障永久抹掉用户密钥或请求头
            if !force && isUnreadable(key: key) {
                return
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Bundle.main.bundleIdentifier ?? "OpenMCP",
                kSecAttrAccount as String: key
            ]
            SecItemDelete(query as CFDictionary)
            clearUnreadable(key: key)
        }
    }

    @Published var settings: OpenAISettings {
        didSet { saveSettings() }
    }
    @Published var servers: [MCPServer] {
        didSet { saveServers() }
    }
    @Published var conversations: [Conversation] = []
    @Published var pendingOpenConversationId: String? = nil

    private let settingsKey = "OpenMCP_OpenAISettings"
    private let serversKey = "OpenMCP_MCPServers"
    private let conversationsKey = "OpenMCP_Conversations"
    private let persistenceQueue = DispatchQueue(label: "OpenMCP.DataStorage.persistence", qos: .utility)
    private var pendingServersSave: DispatchWorkItem?
    private var suppressNextServersSave: Bool = false
    private var pendingConversationsSave: DispatchWorkItem?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var lastPersistedById: [String: Conversation] = [:]
    private var lastPersistedOrder: [String] = []

    private init() {
        let loadedSettings: OpenAISettings
        var startupDiagnostics: [String] = []
        if let data = UserDefaults.standard.data(forKey: settingsKey) {
            if let decoded = try? JSONDecoder().decode(OpenAISettings.self, from: data) {
                var migratedSettings = decoded
                let didMigrate = Self.migrateSettingsCredentials(&migratedSettings)
                loadedSettings = migratedSettings
                // 仅当 UserDefaults 中确实存在旧版明文密钥需迁移时才写回 Keychain，避免启动时把不可读项覆盖为空
                if didMigrate {
                    var persistedSettings = migratedSettings
                    Self.saveSettingsCredentials(&persistedSettings)
                    if let encoded = try? JSONEncoder().encode(persistedSettings) {
                        UserDefaults.standard.set(encoded, forKey: settingsKey)
                    }
                }
            } else {
                UserDefaults.standard.set(data, forKey: "\(settingsKey).corrupt_backup")
                startupDiagnostics.append("settings 解码失败，已将原始字节备份至 \(settingsKey).corrupt_backup")
                loadedSettings = OpenAISettings()
            }
        } else {
            loadedSettings = OpenAISettings()
        }
        self.settings = loadedSettings

        if let data = UserDefaults.standard.data(forKey: serversKey) {
            if let decoded = try? JSONDecoder().decode([MCPServer].self, from: data) {
                var migratedServers = decoded
                let didMigrate = Self.migrateServerCredentials(&migratedServers)
                self.servers = migratedServers
                if didMigrate {
                    var persistedServers = migratedServers
                    Self.saveServerCredentials(&persistedServers)
                    if let encoded = try? JSONEncoder().encode(persistedServers) {
                        UserDefaults.standard.set(encoded, forKey: serversKey)
                    }
                }
            } else {
                UserDefaults.standard.set(data, forKey: "\(serversKey).corrupt_backup")
                startupDiagnostics.append("servers 解码失败，已将原始字节备份至 \(serversKey).corrupt_backup")
                self.servers = []
            }
        } else {
            self.servers = []
        }

        startupDiagnostics.append(contentsOf: SecureStore.consumeDiagnosticNotes())
        if !startupDiagnostics.isEmpty {
            let details = startupDiagnostics.joined(separator: "\n")
            DispatchQueue.main.async {
                _ = AppLogManager.shared.log(
                    category: .error,
                    level: .warning,
                    title: "启动读取配置或 Keychain 异常",
                    summary: startupDiagnostics.first ?? "部分密钥读取失败（已保护避免被空值覆盖）",
                    details: details
                )
            }
        }

        let loadedConversations = Self.loadConversationsFromDiskOrLegacy(
            legacyKey: conversationsKey,
            defaultProfileId: loadedSettings.activeProfileId,
            defaultModelName: loadedSettings.modelName
        )
        self.conversations = loadedConversations
        self.lastPersistedById = Dictionary(uniqueKeysWithValues: loadedConversations.map { ($0.id, $0) })
        self.lastPersistedOrder = loadedConversations.map(\.id)

        let center = NotificationCenter.default
        let resignObserver = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushPendingSavesSynchronously()
        }
        let terminateObserver = center.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushPendingSavesSynchronously()
        }
        let activeObserver = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadUnreadableCredentialsIfNeeded()
        }
        lifecycleObservers = [resignObserver, terminateObserver, activeObserver]
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func saveSettings() {
        var persistedSettings = settings
        Self.saveSettingsCredentials(&persistedSettings)
        if let data = try? JSONEncoder().encode(persistedSettings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    func saveServers() {
        guard !suppressNextServersSave else { return }
        pendingServersSave?.cancel()
        let snapshot = servers
        let key = serversKey
        let item = DispatchWorkItem { [weak self] in
            var persistedServers = snapshot
            DataStorage.saveServerCredentials(&persistedServers)
            if let data = try? JSONEncoder().encode(persistedServers) {
                UserDefaults.standard.set(data, forKey: key)
            }
            DispatchQueue.main.async {
                self?.pendingServersSave = nil
            }
        }
        pendingServersSave = item
        persistenceQueue.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    private func flushServersSaveSynchronously() {
        pendingServersSave?.cancel()
        pendingServersSave = nil
        let snapshot = servers
        let key = serversKey
        persistenceQueue.sync {
            var persistedServers = snapshot
            DataStorage.saveServerCredentials(&persistedServers)
            if let data = try? JSONEncoder().encode(persistedServers) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func reloadUnreadableCredentialsIfNeeded() {
        guard SecureStore.hasUnreadableKeys() else { return }
        var updatedServers = servers
        var serversChanged = false
        for index in updatedServers.indices where updatedServers[index].token.isEmpty {
            let serverId = updatedServers[index].id
            let key = "server.\(serverId).token"
            if case .found(let saved) = SecureStore.loadResult(key: key, silent: true), !saved.isEmpty {
                updatedServers[index].token = saved
                SecureStore.setTokenExpected(true, forServerId: serverId)
                serversChanged = true
            }
        }
        if serversChanged {
            suppressNextServersSave = true
            servers = updatedServers
            suppressNextServersSave = false
        }
    }

    private static func saveSettingsCredentials(_ value: inout OpenAISettings) {
        if SecureStore.save(value.apiKey, key: "settings.apiKey") {
            value.apiKey = ""
        }
        for index in value.providerProfiles.indices {
            let key = "profile.\(value.providerProfiles[index].id).apiKey"
            if SecureStore.save(value.providerProfiles[index].apiKey, key: key) {
                value.providerProfiles[index].apiKey = ""
            }
        }
    }

    @discardableResult
    private static func migrateSettingsCredentials(_ value: inout OpenAISettings) -> Bool {
        var didMigratePlaintext = false
        if case .found(let saved) = SecureStore.loadResult(key: "settings.apiKey") {
            value.apiKey = saved
        } else if !value.apiKey.isEmpty {
            if SecureStore.save(value.apiKey, key: "settings.apiKey") {
                didMigratePlaintext = true
            }
        }
        for index in value.providerProfiles.indices {
            let key = "profile.\(value.providerProfiles[index].id).apiKey"
            if case .found(let saved) = SecureStore.loadResult(key: key) {
                value.providerProfiles[index].apiKey = saved
            } else if !value.providerProfiles[index].apiKey.isEmpty {
                if SecureStore.save(value.providerProfiles[index].apiKey, key: key) {
                    didMigratePlaintext = true
                }
            }
        }
        value.syncActiveProfileFromTopLevel()
        return didMigratePlaintext
    }

    private static func saveServerCredentials(_ value: inout [MCPServer]) {
        let encoder = JSONEncoder()
        for index in value.indices {
            let serverId = value[index].id
            let key = "server.\(serverId).token"
            let currentToken = value[index].token
            if !currentToken.isEmpty {
                SecureStore.clearExplicitTokenClear(serverId: serverId)
                if SecureStore.save(currentToken, key: key) {
                    value[index].token = ""
                    SecureStore.setTokenExpected(true, forServerId: serverId)
                }
            } else if SecureStore.consumeExplicitTokenClear(serverId: serverId) {
                SecureStore.remove(key: key, force: true)
                SecureStore.setTokenExpected(false, forServerId: serverId)
            }
            let headerKey = "server.\(serverId).customHeaders"
            if value[index].customHeaders.isEmpty {
                SecureStore.remove(key: headerKey)
            } else if let data = try? encoder.encode(value[index].customHeaders),
                      let json = String(data: data, encoding: .utf8),
                      SecureStore.save(json, key: headerKey) {
                value[index].customHeaders = []
            }
        }
    }

    @discardableResult
    private static func migrateServerCredentials(_ value: inout [MCPServer]) -> Bool {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var didMigratePlaintext = false
        for index in value.indices {
            let serverId = value[index].id
            let key = "server.\(serverId).token"
            switch SecureStore.loadResult(key: key) {
            case .found(let saved):
                if !saved.isEmpty {
                    value[index].token = saved
                    SecureStore.setTokenExpected(true, forServerId: serverId)
                } else if !value[index].token.isEmpty {
                    if SecureStore.save(value[index].token, key: key) {
                        SecureStore.setTokenExpected(true, forServerId: serverId)
                        didMigratePlaintext = true
                    }
                } else if SecureStore.isTokenExpected(forServerId: serverId) {
                    SecureStore.recordMissingToken(key: key, reason: "Keychain 中该令牌为空字符串")
                }
            case .notFound:
                if !value[index].token.isEmpty {
                    if SecureStore.save(value[index].token, key: key) {
                        SecureStore.setTokenExpected(true, forServerId: serverId)
                        didMigratePlaintext = true
                    }
                } else if SecureStore.isTokenExpected(forServerId: serverId) {
                    SecureStore.recordMissingToken(key: key, reason: "OSStatus -25300 (errSecItemNotFound)")
                }
            case .failed:
                if !value[index].token.isEmpty {
                    if SecureStore.save(value[index].token, key: key) {
                        SecureStore.setTokenExpected(true, forServerId: serverId)
                        didMigratePlaintext = true
                    }
                }
            }

            let headerKey = "server.\(serverId).customHeaders"
            if !value[index].customHeaders.isEmpty {
                if let data = try? encoder.encode(value[index].customHeaders),
                   let json = String(data: data, encoding: .utf8),
                   SecureStore.save(json, key: headerKey) {
                    didMigratePlaintext = true
                }
            } else if case .found(let savedJSON) = SecureStore.loadResult(key: headerKey),
                      let data = savedJSON.data(using: .utf8),
                      let decodedHeaders = try? decoder.decode([MCPHeaderItem].self, from: data) {
                value[index].customHeaders = decodedHeaders
            }
        }
        return didMigratePlaintext
    }

    private static func appSupportRootURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenMCP", isDirectory: true)
    }

    private static func conversationsDirectoryURL() -> URL {
        appSupportRootURL().appendingPathComponent("Conversations", isDirectory: true)
    }

    private static func conversationOrderFileURL() -> URL {
        appSupportRootURL().appendingPathComponent("conversations_order.json", isDirectory: false)
    }

    private static func sanitizeConversationFileName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let name = String(cleaned)
        return name.isEmpty ? UUID().uuidString : name
    }

    private static func loadConversationsFromDiskOrLegacy(
        legacyKey: String,
        defaultProfileId: String,
        defaultModelName: String
    ) -> [Conversation] {
        let fm = FileManager.default
        let dirURL = conversationsDirectoryURL()
        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let decoder = JSONDecoder()
        var loadedById: [String: Conversation] = [:]
        if let fileURLs = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) {
            for fileURL in fileURLs where fileURL.pathExtension == "json" {
                guard let data = try? Data(contentsOf: fileURL),
                      let conv = try? decoder.decode(Conversation.self, from: data) else { continue }
                loadedById[conv.id] = conv
            }
        }

        if !loadedById.isEmpty {
            var ordered: [Conversation] = []
            if let orderData = try? Data(contentsOf: conversationOrderFileURL()),
               let orderIds = try? decoder.decode([String].self, from: orderData) {
                var seen: Set<String> = []
                for id in orderIds {
                    if let conv = loadedById[id], seen.insert(id).inserted {
                        ordered.append(conv)
                    }
                }
                let leftovers = loadedById.values
                    .filter { !seen.contains($0.id) }
                    .sorted { $0.updatedAt > $1.updatedAt }
                ordered.append(contentsOf: leftovers)
            } else {
                ordered = loadedById.values.sorted { $0.updatedAt > $1.updatedAt }
            }
            return ordered
        }

        if let data = UserDefaults.standard.data(forKey: legacyKey),
           var migrated = try? decoder.decode([Conversation].self, from: data),
           !migrated.isEmpty {
            for idx in migrated.indices {
                if migrated[idx].selectedProfileId == nil && migrated[idx].selectedModelName == nil {
                    migrated[idx].selectedProfileId = defaultProfileId
                    migrated[idx].selectedModelName = defaultModelName
                }
            }
            var dummyById: [String: Conversation] = [:]
            var dummyOrder: [String] = []
            if persistConversationsSnapshot(migrated, lastPersistedById: &dummyById, lastPersistedOrder: &dummyOrder) {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
            return migrated
        }

        let initial = [
            Conversation(
                title: "新对话",
                messages: [],
                selectedProfileId: defaultProfileId,
                selectedModelName: defaultModelName
            )
        ]
        var dummyById: [String: Conversation] = [:]
        var dummyOrder: [String] = []
        _ = persistConversationsSnapshot(initial, lastPersistedById: &dummyById, lastPersistedOrder: &dummyOrder)
        return initial
    }

    @discardableResult
    private static func persistConversationsSnapshot(
        _ snapshot: [Conversation],
        lastPersistedById: inout [String: Conversation],
        lastPersistedOrder: inout [String]
    ) -> Bool {
        let fm = FileManager.default
        let dirURL = conversationsDirectoryURL()
        do {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let encoder = JSONEncoder()
        var allSucceeded = true
        var currentIds: Set<String> = []

        for conv in snapshot {
            currentIds.insert(conv.id)
            if lastPersistedById[conv.id] != conv {
                var diskConv = conv
                for mIdx in diskConv.messages.indices {
                    if var atts = diskConv.messages[mIdx].attachments {
                        var didMigrate = false
                        for aIdx in atts.indices {
                            if MediaStorageManager.shared.externalizeAttachment(&atts[aIdx], conversationId: conv.id) {
                                didMigrate = true
                            }
                        }
                        if didMigrate {
                            diskConv.messages[mIdx].attachments = atts
                        }
                    }
                    if var calls = diskConv.messages[mIdx].toolCalls {
                        var didMigrateCalls = false
                        for cIdx in calls.indices {
                            if var callImgs = calls[cIdx].resultImages {
                                var changedImgs = false
                                for imgIdx in callImgs.indices {
                                    if MediaStorageManager.shared.externalizeAttachment(&callImgs[imgIdx], conversationId: conv.id) {
                                        changedImgs = true
                                    }
                                }
                                if changedImgs {
                                    calls[cIdx].resultImages = callImgs
                                    didMigrateCalls = true
                                }
                            }
                        }
                        if didMigrateCalls {
                            diskConv.messages[mIdx].toolCalls = calls
                        }
                    }
                }
                let fileURL = dirURL.appendingPathComponent("\(sanitizeConversationFileName(conv.id)).json", isDirectory: false)
                do {
                    let data = try encoder.encode(diskConv)
                    try data.write(to: fileURL, options: .atomic)
                    lastPersistedById[conv.id] = conv
                } catch {
                    allSucceeded = false
                }
            }
        }

        let staleIds = lastPersistedById.keys.filter { !currentIds.contains($0) }
        for staleId in staleIds {
            let fileURL = dirURL.appendingPathComponent("\(sanitizeConversationFileName(staleId)).json", isDirectory: false)
            try? fm.removeItem(at: fileURL)
            lastPersistedById.removeValue(forKey: staleId)
        }

        let nextOrder = snapshot.map(\.id)
        if nextOrder != lastPersistedOrder {
            do {
                let orderData = try encoder.encode(nextOrder)
                try orderData.write(to: conversationOrderFileURL(), options: .atomic)
                lastPersistedOrder = nextOrder
            } catch {
                allSucceeded = false
            }
        }

        return allSucceeded
    }

    func saveConversations() {
        pendingConversationsSave?.cancel()
        let snapshot = conversations
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            _ = Self.persistConversationsSnapshot(
                snapshot,
                lastPersistedById: &self.lastPersistedById,
                lastPersistedOrder: &self.lastPersistedOrder
            )
            DispatchQueue.main.async {
                self.pendingConversationsSave = nil
            }
        }
        pendingConversationsSave = item
        persistenceQueue.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    private func flushPendingSavesSynchronously() {
        if pendingConversationsSave != nil {
            pendingConversationsSave?.cancel()
            pendingConversationsSave = nil
            let snapshot = conversations
            persistenceQueue.sync {
                _ = Self.persistConversationsSnapshot(
                    snapshot,
                    lastPersistedById: &self.lastPersistedById,
                    lastPersistedOrder: &self.lastPersistedOrder
                )
            }
        }
        if pendingServersSave != nil {
            pendingServersSave?.cancel()
            pendingServersSave = nil
            let snapshot = servers
            let key = serversKey
            persistenceQueue.sync {
                var persistedServers = snapshot
                DataStorage.saveServerCredentials(&persistedServers)
                if let data = try? JSONEncoder().encode(persistedServers) {
                    UserDefaults.standard.set(data, forKey: key)
                }
            }
        }
    }

    func beginConversationUpdateBatch() {}

    func endConversationUpdateBatch() {}

    func updateConversation(_ conv: Conversation, persistImmediately: Bool = true) {
        if let idx = conversations.firstIndex(where: { $0.id == conv.id }) {
            conversations[idx] = conv
        } else {
            conversations.insert(conv, at: 0)
        }
        if persistImmediately {
            saveConversations()
        }
    }

    func updateConversationModel(conversationId: String, profileId: String, modelName: String) {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
        conversations[idx].selectedProfileId = profileId
        conversations[idx].selectedModelName = modelName
        saveConversations()
    }

    @discardableResult
    func addConversation(title: String = "新对话") -> Conversation {
        let conv = Conversation(
            title: title,
            messages: [],
            selectedProfileId: settings.activeProfileId,
            selectedModelName: settings.modelName
        )
        conversations.insert(conv, at: 0)
        saveConversations()
        return conv
    }

    func createNewConversation() -> Conversation {
        return addConversation(title: "新对话")
    }

    func deleteConversation(id: String) {
        conversations.removeAll { $0.id == id }
        MediaStorageManager.shared.deleteMediaForConversation(id)
        Task { @MainActor in
            ContextTokenStore.shared.remove(id)
            LocalWorkspaceManager.shared.deleteWorkspace(for: id)
            RuntimeInspectionService.shared.clearSession(for: id)
        }
        if conversations.isEmpty {
            conversations.append(
                Conversation(
                    title: "新对话",
                    messages: [],
                    selectedProfileId: settings.activeProfileId,
                    selectedModelName: settings.modelName
                )
            )
        }
        saveConversations()
    }

    func renameConversation(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].title = trimmed
        conversations[idx].updatedAt = Date()
        saveConversations()
    }

    func clearConversationMessages(id: String) {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].messages.removeAll()
        conversations[idx].compactionCheckpoint = nil
        MediaStorageManager.shared.deleteMediaForConversation(id)
        Task { @MainActor in
            ContextTokenStore.shared.remove(id)
        }
        conversations[idx].updatedAt = Date()
        saveConversations()
    }

    func deleteMessageTurn(conversationId: String, messageIds: [String]) {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
        let idSet = Set(messageIds)
        if let cp = conversations[idx].compactionCheckpoint {
            if let cpIdx = conversations[idx].messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }) {
                let deletedAffectsCompacted = conversations[idx].messages[0...cpIdx].contains { idSet.contains($0.id) }
                if deletedAffectsCompacted {
                    conversations[idx].compactionCheckpoint = nil
                }
            } else {
                conversations[idx].compactionCheckpoint = nil
            }
        }
        conversations[idx].messages.removeAll { idSet.contains($0.id) }
        conversations[idx].updatedAt = Date()
        saveConversations()
    }

    func updateMessageContent(conversationId: String, messageId: String, newContent: String) {
        let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let cIdx = conversations.firstIndex(where: { $0.id == conversationId }),
              let mIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == messageId }) else { return }

        if conversations[cIdx].messages[mIdx].role == .user {
            let nonLongAttachments = (conversations[cIdx].messages[mIdx].attachments ?? []).filter { $0.kind != .longText }
            if ChatAttachment.shouldPackageAsLongText(trimmed) {
                var newAtts = nonLongAttachments
                newAtts.append(ChatAttachment.makeLongTextAttachment(from: trimmed))
                conversations[cIdx].messages[mIdx].content = ""
                conversations[cIdx].messages[mIdx].attachments = newAtts
            } else {
                conversations[cIdx].messages[mIdx].content = trimmed
                conversations[cIdx].messages[mIdx].attachments = nonLongAttachments.isEmpty ? nil : nonLongAttachments
            }
        } else {
            conversations[cIdx].messages[mIdx].content = trimmed
        }
        if let cp = conversations[cIdx].compactionCheckpoint {
            if let cpIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }) {
                if mIdx <= cpIdx {
                    conversations[cIdx].compactionCheckpoint = nil
                }
            } else {
                conversations[cIdx].compactionCheckpoint = nil
            }
        }
        conversations[cIdx].updatedAt = Date()
        saveConversations()
    }

    func togglePinConversation(id: String) {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].isPinned.toggle()
        saveConversations()
    }

    func updateConversationSystemPrompt(id: String, systemPrompt: String?) {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        conversations[idx].customSystemPrompt = (trimmed?.isEmpty == false) ? trimmed : nil
        conversations[idx].updatedAt = Date()
        saveConversations()
    }

    @discardableResult
    func forkConversation(from conversationId: String, throughMessageIds: [String]) -> Conversation? {
        guard let source = conversations.first(where: { $0.id == conversationId }),
              !source.messages.isEmpty else { return nil }
        let targetSet = Set(throughMessageIds)
        guard let cutIndex = source.messages.lastIndex(where: { targetSet.contains($0.id) }) else {
            return nil
        }

        let slicedMessages = Array(source.messages[0...cutIndex])
        var forkedCheckpoint: CompactionCheckpoint? = nil
        if let cp = source.compactionCheckpoint,
           let cpIdx = source.messages.firstIndex(where: { $0.id == cp.compactedThroughMessageId }),
           cpIdx <= cutIndex {
            forkedCheckpoint = cp
        }

        let baseTitle = source.title.hasSuffix(" · 分支")
            ? source.title
            : "\(source.title) · 分支"
        var uniqueTitle = baseTitle
        var suffixNum = 2
        while conversations.contains(where: { $0.title == uniqueTitle }) {
            uniqueTitle = "\(baseTitle) (\(suffixNum))"
            suffixNum += 1
        }

        let now = Date()
        let forked = Conversation(
            title: uniqueTitle,
            messages: slicedMessages,
            createdAt: now,
            updatedAt: now,
            selectedProfileId: source.selectedProfileId,
            selectedModelName: source.selectedModelName,
            isWebSearchEnabled: source.isWebSearchEnabled,
            isPinned: false,
            customSystemPrompt: source.customSystemPrompt,
            compactionCheckpoint: forkedCheckpoint
        )
        conversations.insert(forked, at: 0)
        saveConversations()
        return forked
    }

    func exportConversationMarkdown(id: String) -> String? {
        guard let conv = conversations.first(where: { $0.id == id }) else { return nil }
        let resolved = settings.resolvedSettings(for: conv)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            "# \(conv.title)",
            "",
            "- 模型：`\(resolved.modelName)`",
            "- 更新时间：\(formatter.string(from: conv.updatedAt))"
        ]
        if let customPrompt = conv.customSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customPrompt.isEmpty {
            lines.append("- 独立系统提示词：\(customPrompt)")
        }
        if let cp = conv.compactionCheckpoint {
            lines.append("")
            lines.append("> **上下文压缩检查点（涵盖前 \(cp.compactedMessageCount) 条历史）**")
            lines.append(">")
            for summaryLine in cp.summaryContent.components(separatedBy: .newlines) {
                lines.append("> \(summaryLine)")
            }
        }
        lines.append("")
        lines.append("---")

        for msg in conv.messages where msg.role != .tool {
            let roleTitle: String
            switch msg.role {
            case .user: roleTitle = "用户"
            case .assistant: roleTitle = "助手"
            case .system: roleTitle = "系统"
            case .tool: continue
            }

            lines.append("")
            lines.append("### \(roleTitle) · \(formatter.string(from: msg.createdAt))")

            if let reasoning = msg.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reasoning.isEmpty {
                lines.append("")
                lines.append("<details>")
                lines.append("<summary>思考过程</summary>")
                lines.append("")
                lines.append(reasoning)
                lines.append("")
                lines.append("</details>")
            }

            if let calls = msg.toolCalls, !calls.isEmpty {
                lines.append("")
                for call in calls {
                    lines.append("- 工具调用 `\(call.name)`")
                    if let err = call.error, !err.isEmpty {
                        lines.append("  - 错误：\(err)")
                    }
                }
            }

            let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append("")
                lines.append(trimmed)
            }

            if let atts = msg.attachments, !atts.isEmpty {
                lines.append("")
                for att in atts {
                    lines.append("- 附件：`\(att.fileName)` (\(att.formattedByteSize))")
                    if let text = att.textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty, att.kind == .longText {
                        lines.append("")
                        lines.append("```text")
                        lines.append(text)
                        lines.append("```")
                    }
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    struct OpenMCPBackupPayload: Codable {
        var version: Int = 1
        var exportedAt: Date = Date()
        var includeSecrets: Bool
        var settings: OpenAISettings
        var servers: [MCPServer]
    }

    func exportConfigurationBackupData(includeSecrets: Bool) -> Data? {
        var exportedSettings = settings
        var exportedServers = servers
        if !includeSecrets {
            exportedSettings.apiKey = ""
            for idx in exportedSettings.providerProfiles.indices {
                exportedSettings.providerProfiles[idx].apiKey = ""
            }
            for idx in exportedServers.indices {
                exportedServers[idx].token = ""
                exportedServers[idx].customHeaders = exportedServers[idx].customHeaders.map {
                    MCPHeaderItem(id: $0.id, key: $0.key, value: "")
                }
            }
        }
        let payload = OpenMCPBackupPayload(
            includeSecrets: includeSecrets,
            settings: exportedSettings,
            servers: exportedServers
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(payload)
    }

    func importConfigurationBackupData(_ data: Data) throws -> (profilesCount: Int, serversCount: Int, presetsCount: Int) {
        let payload = try JSONDecoder().decode(OpenMCPBackupPayload.self, from: data)
        var importedSettings = payload.settings
        var importedServers = payload.servers

        // 若导入为脱敏备份（未带密钥），则自动保留本机同 ID 配置/服务的既有密钥
        if !payload.includeSecrets {
            let existingKeysByProfileId = Dictionary(
                uniqueKeysWithValues: settings.providerProfiles.map { ($0.id, $0.apiKey) }
            )
            for idx in importedSettings.providerProfiles.indices {
                if importedSettings.providerProfiles[idx].apiKey.isEmpty,
                   let prevKey = existingKeysByProfileId[importedSettings.providerProfiles[idx].id],
                   !prevKey.isEmpty {
                    importedSettings.providerProfiles[idx].apiKey = prevKey
                }
            }
            if importedSettings.apiKey.isEmpty,
               let activeKey = existingKeysByProfileId[importedSettings.activeProfileId],
               !activeKey.isEmpty {
                importedSettings.apiKey = activeKey
            } else if importedSettings.apiKey.isEmpty, !settings.apiKey.isEmpty {
                importedSettings.apiKey = settings.apiKey
            }

            let existingTokensByServerId = Dictionary(
                uniqueKeysWithValues: servers.map { ($0.id, $0.token) }
            )
            let existingHeadersByServerId = Dictionary(
                uniqueKeysWithValues: servers.map { ($0.id, $0.customHeaders) }
            )
            for idx in importedServers.indices {
                if importedServers[idx].token.isEmpty,
                   let prevToken = existingTokensByServerId[importedServers[idx].id],
                   !prevToken.isEmpty {
                    importedServers[idx].token = prevToken
                }
                if let prevHeaders = existingHeadersByServerId[importedServers[idx].id],
                   !prevHeaders.isEmpty {
                    let prevValuesByKey = Dictionary(
                        uniqueKeysWithValues: prevHeaders.map { ($0.key.lowercased(), $0.value) }
                    )
                    importedServers[idx].customHeaders = importedServers[idx].customHeaders.map { header in
                        if header.value.isEmpty,
                           let prevVal = prevValuesByKey[header.key.lowercased()],
                           !prevVal.isEmpty {
                            return MCPHeaderItem(id: header.id, key: header.key, value: prevVal)
                        }
                        return header
                    }
                }
            }
        }

        if let active = importedSettings.providerProfiles.first(where: { $0.id == importedSettings.activeProfileId }) {
            importedSettings.baseURL = active.baseURL
            importedSettings.apiKey = active.apiKey
            importedSettings.availableModels = active.availableModels
            importedSettings.enabledModels = active.enabledModels
        }

        self.settings = importedSettings
        self.servers = importedServers
        return (
            profilesCount: importedSettings.providerProfiles.count,
            serversCount: importedServers.count,
            presetsCount: importedSettings.promptPresets.count
        )
    }

    func addOrUpdateServer(_ server: MCPServer, persistImmediately: Bool = false, allowClearingToken: Bool = false) {
        let trimmedToken = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowClearingToken && trimmedToken.isEmpty {
            SecureStore.markExplicitTokenClear(serverId: server.id)
        } else if !trimmedToken.isEmpty {
            SecureStore.clearExplicitTokenClear(serverId: server.id)
        }
        if persistImmediately {
            suppressNextServersSave = true
        }
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        if persistImmediately {
            suppressNextServersSave = false
            flushServersSaveSynchronously()
        }
    }

    func deleteServer(id: String) {
        SecureStore.clearExplicitTokenClear(serverId: id)
        SecureStore.setTokenExpected(false, forServerId: id)
        servers.removeAll { $0.id == id }
        SecureStore.remove(key: "server.\(id).token", force: true)
        SecureStore.remove(key: "server.\(id).customHeaders", force: true)
    }

    func moveServers(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        servers.move(fromOffsets: offsets, toOffset: destination)
    }
}
