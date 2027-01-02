import Foundation

enum APIProtocolMode: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case openAIChatCompletions = "openai_chat"
    case openAIResponses = "openai_responses"
    case anthropicMessages = "anthropic_messages"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动识别"
        case .openAIChatCompletions: return "OpenAI Chat"
        case .openAIResponses: return "OpenAI Responses"
        case .anthropicMessages: return "Anthropic Messages"
        }
    }
}

enum ReasoningEffortMode: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case low = "low"
    case medium = "medium"
    case high = "high"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }
}

enum WebSearchInjectionMode: String, Codable, CaseIterable, Identifiable {
    case enableSearch = "enable_search"
    case webSearchFlag = "web_search"
    case webSearchOptions = "web_search_options"
    case openRouterPlugin = "openrouter_plugin"
    case onlineModelSuffix = "online_suffix"
    case googleSearchTool = "google_search"
    case responsesWebSearch = "responses_web_search"
    case customJSON = "custom_json"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .enableSearch:
            return "enable_search"
        case .webSearchFlag:
            return "web_search"
        case .webSearchOptions:
            return "web_search_options"
        case .openRouterPlugin:
            return "plugins: [web]"
        case .onlineModelSuffix:
            return ":online 模型后缀"
        case .googleSearchTool:
            return "web_search 工具"
        case .responsesWebSearch:
            return "Responses 实时搜索"
        case .customJSON:
            return "自定义 JSON"
        }
    }

    var shortLabel: String {
        switch self {
        case .enableSearch: return "enable_search"
        case .webSearchFlag: return "web_search"
        case .webSearchOptions: return "web_search_options"
        case .openRouterPlugin: return "OpenRouter web"
        case .onlineModelSuffix: return ":online 后缀"
        case .googleSearchTool: return "web_search 工具"
        case .responsesWebSearch: return "Responses 实时"
        case .customJSON: return "自定义 JSON"
        }
    }

    var previewDescription: String {
        switch self {
        case .enableSearch:
            return "向请求体顶层注入 \"enable_search\": true"
        case .webSearchFlag:
            return "向请求体顶层注入 \"web_search\": true"
        case .webSearchOptions:
            return "向请求体顶层注入 \"web_search_options\": {\"search_context_size\": \"medium\"}"
        case .openRouterPlugin:
            return "向请求体顶层注入 \"plugins\": [{\"id\": \"web\"}]"
        case .onlineModelSuffix:
            return "请求时自动为 model 追加 \":online\" 后缀"
        case .googleSearchTool:
            return "向请求体 tools 数组追加 {\"type\": \"web_search\"}"
        case .responsesWebSearch:
            return "使用 /responses 接口并注入 {\"type\": \"web_search\"}，可实时显示搜索中状态与查询词"
        case .customJSON:
            return "解析下方自定义 JSON 对象并合并到 /chat/completions 请求体"
        }
    }
}

struct WebSearchModelRule: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var isEnabled: Bool = true
    var modelPattern: String = "*"
    var mode: WebSearchInjectionMode = .webSearchOptions
    var customJSON: String = "{\n  \"web_search_options\": {\n    \"search_context_size\": \"medium\"\n  }\n}"

    init(
        id: String = UUID().uuidString,
        isEnabled: Bool = true,
        modelPattern: String = "*",
        mode: WebSearchInjectionMode = .webSearchOptions,
        customJSON: String = "{\n  \"web_search_options\": {\n    \"search_context_size\": \"medium\"\n  }\n}"
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.modelPattern = modelPattern
        self.mode = mode
        self.customJSON = customJSON
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.modelPattern = try container.decodeIfPresent(String.self, forKey: .modelPattern) ?? "*"
        self.mode = try container.decodeIfPresent(WebSearchInjectionMode.self, forKey: .mode) ?? .webSearchOptions
        self.customJSON = try container.decodeIfPresent(String.self, forKey: .customJSON)
            ?? "{\n  \"web_search_options\": {\n    \"search_context_size\": \"medium\"\n  }\n}"
    }

    func matches(modelName: String) -> Bool {
        let target = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }

        let separators = CharacterSet(charactersIn: ",，;\n")
        let tokens = modelPattern
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return false }

        for token in tokens {
            if Self.globMatch(pattern: token, text: target) {
                return true
            }
        }
        return false
    }

    func matchedModels(in models: [String]) -> [String] {
        models.filter { matches(modelName: $0) }
    }

    private static func globMatch(pattern: String, text: String) -> Bool {
        if pattern == "*" { return true }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
            .replacingOccurrences(of: "\\?", with: ".")
        guard let regex = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive]) else {
            return pattern.caseInsensitiveCompare(text) == .orderedSame
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}

struct AIProviderProfile: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var baseURL: String
    var apiKey: String
    var protocolMode: APIProtocolMode = .auto
    var availableModels: [String] = []
    var enabledModels: [String] = []
    var webSearchEnabled: Bool = false
    var webSearchRules: [WebSearchModelRule] = []
    var webSearchMode: WebSearchInjectionMode = .webSearchOptions
    var webSearchCustomJSON: String = "{\n  \"enable_search\": true\n}"

    init(
        id: String = UUID().uuidString,
        name: String = "默认接口配置",
        baseURL: String = "https://api.openai.com/v1",
        apiKey: String = "",
        protocolMode: APIProtocolMode = .auto,
        availableModels: [String] = [],
        enabledModels: [String] = [],
        webSearchEnabled: Bool = false,
        webSearchRules: [WebSearchModelRule] = [],
        webSearchMode: WebSearchInjectionMode = .webSearchOptions,
        webSearchCustomJSON: String = "{\n  \"enable_search\": true\n}"
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.protocolMode = protocolMode
        self.availableModels = availableModels
        self.enabledModels = enabledModels
        self.webSearchEnabled = webSearchEnabled
        self.webSearchRules = webSearchRules
        self.webSearchMode = webSearchMode
        self.webSearchCustomJSON = webSearchCustomJSON
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "默认接口配置"
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://api.openai.com/v1"
        self.apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        self.protocolMode = try container.decodeIfPresent(APIProtocolMode.self, forKey: .protocolMode) ?? .auto
        self.availableModels = try container.decodeIfPresent([String].self, forKey: .availableModels) ?? []
        if let explicitEnabled = try container.decodeIfPresent([String].self, forKey: .enabledModels) {
            self.enabledModels = explicitEnabled
        } else {
            self.enabledModels = self.availableModels
        }
        self.webSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .webSearchEnabled) ?? false
        self.webSearchRules = try container.decodeIfPresent([WebSearchModelRule].self, forKey: .webSearchRules) ?? []
        self.webSearchMode = try container.decodeIfPresent(WebSearchInjectionMode.self, forKey: .webSearchMode) ?? .webSearchOptions
        self.webSearchCustomJSON = try container.decodeIfPresent(String.self, forKey: .webSearchCustomJSON) ?? "{\n  \"enable_search\": true\n}"
    }
}

struct SystemPromptPreset: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var prompt: String

    static let builtInDefaults: [SystemPromptPreset] = [
        SystemPromptPreset(
            id: "preset_general",
            name: "通用高效助手",
            prompt: "You are a helpful assistant with tool calling capabilities. Be concise, accurate, and clear."
        ),
        SystemPromptPreset(
            id: "preset_coder",
            name: "代码架构与排障",
            prompt: "你是一位严谨的资深软件工程师。优先定位根因，给出精确的文件路径、符号名称与最小可验证改动；不了解或未核实的代码细节不要臆测。"
        ),
        SystemPromptPreset(
            id: "preset_translator",
            name: "信达雅翻译",
            prompt: "你是一位精通中英文技术与日常表达的翻译专家。准确传达原意，保持术语一致性与自然流畅的语序。"
        ),
        SystemPromptPreset(
            id: "preset_research",
            name: "深度调研分析",
            prompt: "你是一位系统化的研究分析助手。先给出清晰结论，再列出关键依据、边界条件与对比维度；不确定的信息明确标出。"
        )
    ]
}

struct OpenAISettings: Codable, Equatable {
    var baseURL: String = "https://api.openai.com/v1"
    var apiKey: String = ""
    var protocolMode: APIProtocolMode = .auto
    var modelName: String = "gpt-4o"
    var availableModels: [String] = []
    var enabledModels: [String] = []
    var providerProfiles: [AIProviderProfile] = []
    var activeProfileId: String = ""
    var systemPrompt: String = "You are a helpful assistant with tool calling capabilities."
    var promptPresets: [SystemPromptPreset] = SystemPromptPreset.builtInDefaults
    var selectedPromptPresetId: String? = nil
    var contextWindowTokens: Int = 1_000_000
    private var contextWindowTokensMigrationVersion: Int = 1
    var autoCompactionEnabled: Bool = true
    var maxAgentSteps: Int = 50
    var reasoningEffort: ReasoningEffortMode = .auto
    var temperature: Double = 0.7
    var themePreset: String = SoftThemePreset.warmOat.rawValue
    var useCustomBackground: Bool = false
    var customBackgroundHex: String = "F6F1E7"
    var customAccentHex: String = "9C6B3B"
    var webSearchRules: [WebSearchModelRule] = []
    var webSearchMode: WebSearchInjectionMode = .webSearchOptions
    var webSearchCustomJSON: String = "{\n  \"enable_search\": true\n}"
    var isWebSearchEnabled: Bool = false

    init(
        baseURL: String = "https://api.openai.com/v1",
        apiKey: String = "",
        protocolMode: APIProtocolMode = .auto,
        modelName: String = "gpt-4o",
        availableModels: [String] = [],
        enabledModels: [String] = [],
        providerProfiles: [AIProviderProfile] = [],
        activeProfileId: String = "",
        systemPrompt: String = "You are a helpful assistant with tool calling capabilities.",
        promptPresets: [SystemPromptPreset] = SystemPromptPreset.builtInDefaults,
        selectedPromptPresetId: String? = nil,
        contextWindowTokens: Int = 1_000_000,
        autoCompactionEnabled: Bool = true,
        maxAgentSteps: Int = 50,
        reasoningEffort: ReasoningEffortMode = .auto,
        temperature: Double = 0.7,
        themePreset: String = SoftThemePreset.warmOat.rawValue,
        useCustomBackground: Bool = false,
        customBackgroundHex: String = "F6F1E7",
        customAccentHex: String = "9C6B3B"
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.protocolMode = protocolMode
        self.modelName = modelName
        self.availableModels = availableModels
        self.enabledModels = enabledModels
        self.systemPrompt = systemPrompt
        self.promptPresets = promptPresets
        self.selectedPromptPresetId = selectedPromptPresetId
        self.contextWindowTokens = max(4_096, contextWindowTokens)
        self.contextWindowTokensMigrationVersion = 1
        self.autoCompactionEnabled = autoCompactionEnabled
        self.maxAgentSteps = max(10, min(100, maxAgentSteps))
        self.reasoningEffort = reasoningEffort
        self.temperature = temperature
        self.themePreset = themePreset
        self.useCustomBackground = useCustomBackground
        self.customBackgroundHex = customBackgroundHex
        self.customAccentHex = customAccentHex

        if providerProfiles.isEmpty {
            let initialEnabled = enabledModels.isEmpty ? (availableModels.isEmpty ? [modelName] : availableModels) : enabledModels
            let defaultProfile = AIProviderProfile(
                name: "默认接口配置",
                baseURL: baseURL,
                apiKey: apiKey,
                protocolMode: protocolMode,
                availableModels: availableModels,
                enabledModels: initialEnabled
            )
            self.providerProfiles = [defaultProfile]
            self.activeProfileId = defaultProfile.id
            self.enabledModels = initialEnabled
        } else {
            self.providerProfiles = providerProfiles
            self.activeProfileId = activeProfileId.isEmpty ? providerProfiles[0].id : activeProfileId
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedBaseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://api.openai.com/v1"
        let decodedApiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        let decodedModelName = try container.decodeIfPresent(String.self, forKey: .modelName) ?? "gpt-4o"
        let decodedAvailable = try container.decodeIfPresent([String].self, forKey: .availableModels) ?? []
        let decodedEnabled = try container.decodeIfPresent([String].self, forKey: .enabledModels)
            ?? (decodedAvailable.isEmpty ? [decodedModelName] : decodedAvailable)

        self.baseURL = decodedBaseURL
        self.apiKey = decodedApiKey
        self.protocolMode = try container.decodeIfPresent(APIProtocolMode.self, forKey: .protocolMode) ?? .auto
        self.modelName = decodedModelName
        self.availableModels = decodedAvailable
        self.enabledModels = decodedEnabled
        self.systemPrompt = try container.decodeIfPresent(String.self, forKey: .systemPrompt) ?? "You are a helpful assistant with tool calling capabilities."
        self.promptPresets = try container.decodeIfPresent([SystemPromptPreset].self, forKey: .promptPresets) ?? SystemPromptPreset.builtInDefaults
        self.selectedPromptPresetId = try container.decodeIfPresent(String.self, forKey: .selectedPromptPresetId)
        let decodedContextWindowTokens = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? 1_000_000
        let decodedContextWindowTokensMigrationVersion = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokensMigrationVersion) ?? 0
        self.contextWindowTokens = max(
            4_096,
            decodedContextWindowTokensMigrationVersion == 0 && decodedContextWindowTokens == 32_768
                ? 1_000_000
                : decodedContextWindowTokens
        )
        self.contextWindowTokensMigrationVersion = 1
        self.autoCompactionEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoCompactionEnabled) ?? true
        let decodedMaxSteps = try container.decodeIfPresent(Int.self, forKey: .maxAgentSteps) ?? 50
        self.maxAgentSteps = max(10, min(100, decodedMaxSteps))
        self.reasoningEffort = try container.decodeIfPresent(ReasoningEffortMode.self, forKey: .reasoningEffort) ?? .auto
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        self.themePreset = try container.decodeIfPresent(String.self, forKey: .themePreset) ?? SoftThemePreset.warmOat.rawValue
        self.useCustomBackground = try container.decodeIfPresent(Bool.self, forKey: .useCustomBackground) ?? false
        self.customBackgroundHex = try container.decodeIfPresent(String.self, forKey: .customBackgroundHex) ?? "F6F1E7"
        self.customAccentHex = try container.decodeIfPresent(String.self, forKey: .customAccentHex) ?? "9C6B3B"

        let decodedProfiles = try container.decodeIfPresent([AIProviderProfile].self, forKey: .providerProfiles) ?? []
        let decodedActiveId = try container.decodeIfPresent(String.self, forKey: .activeProfileId) ?? ""

        if decodedProfiles.isEmpty {
            let migratedProfile = AIProviderProfile(
                name: "默认接口配置",
                baseURL: decodedBaseURL,
                apiKey: decodedApiKey,
                availableModels: decodedAvailable,
                enabledModels: decodedEnabled
            )
            self.providerProfiles = [migratedProfile]
            self.activeProfileId = migratedProfile.id
        } else {
            self.providerProfiles = decodedProfiles
            if decodedProfiles.contains(where: { $0.id == decodedActiveId }) {
                self.activeProfileId = decodedActiveId
            } else {
                self.activeProfileId = decodedProfiles[0].id
            }
            if let active = self.providerProfiles.first(where: { $0.id == self.activeProfileId }) {
                self.baseURL = active.baseURL
                self.apiKey = active.apiKey
                self.protocolMode = active.protocolMode
                self.availableModels = active.availableModels
                self.enabledModels = active.enabledModels
                self.isWebSearchEnabled = active.webSearchEnabled
                self.webSearchRules = active.webSearchRules
                self.webSearchMode = active.webSearchMode
                self.webSearchCustomJSON = active.webSearchCustomJSON
            }
        }
    }

    func resolvedProtocolMode() -> APIProtocolMode {
        if protocolMode != .auto {
            return protocolMode
        }
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if resolvedWebSearchConfig()?.mode == .responsesWebSearch || trimmed.hasSuffix("/responses") {
            return .openAIResponses
        }
        if trimmed.contains("anthropic.com") || trimmed.hasSuffix("/messages") {
            return .anthropicMessages
        }
        return .openAIChatCompletions
    }

    var activeProfileIndex: Int? {
        providerProfiles.firstIndex(where: { $0.id == activeProfileId })
    }

    var activeProfile: AIProviderProfile? {
        guard let idx = activeProfileIndex else { return providerProfiles.first }
        return providerProfiles[idx]
    }

    var chatSelectableModels: [String] {
        var result: [String] = []
        for profile in providerProfiles {
            for model in profile.enabledModels where !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !result.contains(model) {
                    result.append(model)
                }
            }
        }
        if result.isEmpty {
            for model in enabledModels where !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !result.contains(model) {
                    result.append(model)
                }
            }
        }
        if result.isEmpty {
            let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result.append(trimmed)
            }
        }
        return result
    }

    var chatSelectableModelEntries: [(id: String, profileId: String, profileName: String, model: String)] {
        var entries: [(id: String, profileId: String, profileName: String, model: String)] = []
        for profile in providerProfiles {
            for model in profile.enabledModels where !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entries.append(("\(profile.id)::\(model)", profile.id, profile.name, model))
            }
        }
        if entries.isEmpty {
            let fallbackId = activeProfile?.id ?? ""
            let fallbackName = activeProfile?.name ?? "默认配置"
            let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                entries.append(("\(fallbackId)::\(trimmed)", fallbackId, fallbackName, trimmed))
            }
        }
        return entries
    }

    func resolvedWebSearchConfig() -> (mode: WebSearchInjectionMode, customJSON: String)? {
        guard isWebSearchEnabled else { return nil }
        if webSearchRules.isEmpty {
            return (webSearchMode, webSearchCustomJSON)
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { return nil }
        if let matched = webSearchRules.first(where: { $0.isEnabled && $0.matches(modelName: trimmedModel) }) {
            return (matched.mode, matched.customJSON)
        }
        return nil
    }

    func resolvedSettings(for conversation: Conversation?) -> OpenAISettings {
        guard let conv = conversation else { return self }
        var copy = self

        if let customPrompt = conv.customSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customPrompt.isEmpty {
            copy.systemPrompt = customPrompt
        }

        if let pid = conv.selectedProfileId,
           let profile = providerProfiles.first(where: { $0.id == pid }) {
            copy.activeProfileId = profile.id
            copy.baseURL = profile.baseURL
            copy.apiKey = profile.apiKey
            copy.protocolMode = profile.protocolMode
            copy.availableModels = profile.availableModels
            copy.enabledModels = profile.enabledModels
            copy.isWebSearchEnabled = profile.webSearchEnabled
            copy.webSearchRules = profile.webSearchRules
            copy.webSearchMode = profile.webSearchMode
            copy.webSearchCustomJSON = profile.webSearchCustomJSON
            if let m = conv.selectedModelName?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
                if profile.enabledModels.isEmpty || profile.enabledModels.contains(m) || profile.availableModels.contains(m) {
                    copy.modelName = m
                } else if profile.enabledModels.contains(self.modelName) {
                    copy.modelName = self.modelName
                } else if let first = profile.enabledModels.first {
                    copy.modelName = first
                } else {
                    copy.modelName = m
                }
            } else if let first = profile.enabledModels.first {
                copy.modelName = first
            }
            return copy
        }

        if let m = conv.selectedModelName?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            if let matchedProfile = providerProfiles.first(where: { $0.enabledModels.contains(m) || $0.availableModels.contains(m) }) {
                copy.activeProfileId = matchedProfile.id
                copy.baseURL = matchedProfile.baseURL
                copy.apiKey = matchedProfile.apiKey
                copy.protocolMode = matchedProfile.protocolMode
                copy.availableModels = matchedProfile.availableModels
                copy.enabledModels = matchedProfile.enabledModels
                copy.isWebSearchEnabled = matchedProfile.webSearchEnabled
                copy.webSearchRules = matchedProfile.webSearchRules
                copy.webSearchMode = matchedProfile.webSearchMode
                copy.webSearchCustomJSON = matchedProfile.webSearchCustomJSON
                copy.modelName = m
            } else if chatSelectableModels.isEmpty || chatSelectableModels.contains(m) {
                copy.modelName = m
            }
        }
        return copy
    }

    mutating func selectProfile(id: String) {
        guard let profile = providerProfiles.first(where: { $0.id == id }) else { return }
        activeProfileId = profile.id
        baseURL = profile.baseURL
        apiKey = profile.apiKey
        protocolMode = profile.protocolMode
        availableModels = profile.availableModels
        enabledModels = profile.enabledModels
        isWebSearchEnabled = profile.webSearchEnabled
        webSearchRules = profile.webSearchRules
        webSearchMode = profile.webSearchMode
        webSearchCustomJSON = profile.webSearchCustomJSON
        if !profile.enabledModels.isEmpty && !profile.enabledModels.contains(modelName) {
            modelName = profile.enabledModels[0]
        }
    }

    mutating func selectChatModel(profileId: String, model: String) {
        if let profile = providerProfiles.first(where: { $0.id == profileId }) {
            activeProfileId = profile.id
            baseURL = profile.baseURL
            apiKey = profile.apiKey
            protocolMode = profile.protocolMode
            availableModels = profile.availableModels
            enabledModels = profile.enabledModels
            isWebSearchEnabled = profile.webSearchEnabled
            webSearchRules = profile.webSearchRules
            webSearchMode = profile.webSearchMode
            webSearchCustomJSON = profile.webSearchCustomJSON
        }
        modelName = model
    }

    mutating func syncActiveProfileFromTopLevel() {
        guard let idx = activeProfileIndex else { return }
        providerProfiles[idx].baseURL = baseURL
        providerProfiles[idx].apiKey = apiKey
        providerProfiles[idx].protocolMode = protocolMode
        providerProfiles[idx].availableModels = availableModels
        providerProfiles[idx].enabledModels = enabledModels
        providerProfiles[idx].webSearchEnabled = isWebSearchEnabled
        providerProfiles[idx].webSearchRules = webSearchRules
        providerProfiles[idx].webSearchMode = webSearchMode
        providerProfiles[idx].webSearchCustomJSON = webSearchCustomJSON
    }

    mutating func updateActiveProfile(_ mutate: (inout AIProviderProfile) -> Void) {
        if providerProfiles.isEmpty {
            let p = AIProviderProfile(
                name: "默认接口配置",
                baseURL: baseURL,
                apiKey: apiKey,
                protocolMode: protocolMode,
                availableModels: availableModels,
                enabledModels: enabledModels,
                webSearchEnabled: isWebSearchEnabled,
                webSearchRules: webSearchRules,
                webSearchMode: webSearchMode,
                webSearchCustomJSON: webSearchCustomJSON
            )
            providerProfiles = [p]
            activeProfileId = p.id
        }
        let idx = activeProfileIndex ?? 0
        mutate(&providerProfiles[idx])
        let updated = providerProfiles[idx]
        activeProfileId = updated.id
        baseURL = updated.baseURL
        apiKey = updated.apiKey
        protocolMode = updated.protocolMode
        availableModels = updated.availableModels
        enabledModels = updated.enabledModels
        isWebSearchEnabled = updated.webSearchEnabled
        webSearchRules = updated.webSearchRules
        webSearchMode = updated.webSearchMode
        webSearchCustomJSON = updated.webSearchCustomJSON
        if !updated.enabledModels.isEmpty && !updated.enabledModels.contains(modelName) {
            modelName = updated.enabledModels[0]
        }
    }

    @discardableResult
    mutating func addProfile(name: String, baseURL: String = "https://api.openai.com/v1", apiKey: String = "") -> AIProviderProfile {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = AIProviderProfile(
            name: trimmedName.isEmpty ? "配置 \(providerProfiles.count + 1)" : trimmedName,
            baseURL: baseURL,
            apiKey: apiKey,
            availableModels: [],
            enabledModels: []
        )
        providerProfiles.append(profile)
        selectProfile(id: profile.id)
        return profile
    }

    mutating func deleteProfile(id: String) {
        guard providerProfiles.count > 1 else { return }
        providerProfiles.removeAll { $0.id == id }
        if !providerProfiles.contains(where: { $0.id == activeProfileId }),
           let first = providerProfiles.first {
            selectProfile(id: first.id)
        }
    }

    var currentTheme: AppThemePalette {
        if useCustomBackground {
            return AppThemePalette.make(backgroundHex: customBackgroundHex, accentHex: customAccentHex)
        }
        let preset = SoftThemePreset(rawValue: themePreset) ?? .warmOat
        return AppThemePalette.make(backgroundHex: preset.backgroundHex, accentHex: preset.accentHex)
    }
}
