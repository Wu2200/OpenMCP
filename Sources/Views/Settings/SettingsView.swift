import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var storage: DataStorage
    @State private var isFetchingModels: Bool = false
    @State private var fetchErrorMessage: String? = nil
    @State private var fetchSuccessMessage: String? = nil
    @State private var showApiKey: Bool = false
    @State private var contextWindowInput: String = ""
    @State private var showingModelManagerSheet: Bool = false
    @State private var modelSearchText: String = ""
    @State private var customModelInput: String = ""
    @State private var showingAddProfileAlert: Bool = false
    @State private var newProfileName: String = ""
    @State private var isThemeSectionExpanded: Bool = false
    @State private var isWebSearchSectionExpanded: Bool = false
    @State private var showingLogViewerSheet: Bool = false
    @State private var showingPromptPresetsSheet: Bool = false
    @State private var promptDraft: String = ""
    @State private var selectedPresetId: String? = nil
    @State private var pendingSwitchPreset: SystemPromptPreset? = nil
    @State private var showingSavePresetAsAlert: Bool = false
    @State private var newPresetNameFromEditor: String = ""
    @State private var promptSaveNotice: String? = nil
    @State private var showingBackupExportOptions: Bool = false
    @State private var showingBackupImporter: Bool = false
    @State private var backupShareFile: ShareableExportFile? = nil
    @State private var backupStatusMessage: String? = nil
    @ObservedObject private var logger = AppLogManager.shared

    private enum SettingsField: Hashable {
        case profileName
        case baseURL
        case apiKey
        case contextWindow
        case systemPrompt
        case webSearchCustomJSON
        case webSearchRulePattern(String)
        case webSearchRuleCustomJSON(String)
        case modelSearch
        case customModel
    }

    @FocusState private var focusedField: SettingsField?

    private var theme: AppThemePalette {
        storage.settings.currentTheme
    }

    private var appVersionFooter: some View {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "2"
        return Text("OpenMCP v\(shortVersion) (\(buildNumber))")
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .foregroundColor(theme.mutedText)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
    }

    private var activeProfileNameBinding: Binding<String> {
        Binding(
            get: { storage.settings.activeProfile?.name ?? "默认接口配置" },
            set: { newName in
                storage.settings.updateActiveProfile { profile in
                    profile.name = newName
                }
            }
        )
    }

    private var activeBaseURLBinding: Binding<String> {
        Binding(
            get: { storage.settings.baseURL },
            set: { newURL in
                storage.settings.updateActiveProfile { profile in
                    profile.baseURL = newURL
                }
            }
        )
    }

    private var activeApiKeyBinding: Binding<String> {
        Binding(
            get: { storage.settings.apiKey },
            set: { newKey in
                storage.settings.updateActiveProfile { profile in
                    profile.apiKey = newKey
                }
            }
        )
    }

    private var activeProtocolModeBinding: Binding<APIProtocolMode> {
        Binding(
            get: { storage.settings.protocolMode },
            set: { newMode in
                storage.settings.updateActiveProfile { profile in
                    profile.protocolMode = newMode
                }
            }
        )
    }

    private var activeWebSearchEnabledBinding: Binding<Bool> {
        Binding(
            get: { storage.settings.isWebSearchEnabled },
            set: { newValue in
                storage.settings.updateActiveProfile { profile in
                    profile.webSearchEnabled = newValue
                }
            }
        )
    }

    private var webSearchSectionSummaryText: String {
        guard storage.settings.isWebSearchEnabled else {
            return isWebSearchSectionExpanded ? "已关闭" : "已关闭 · 点击展开"
        }
        let rules = storage.settings.webSearchRules
        let actionText = isWebSearchSectionExpanded ? "点击收起" : "点击展开"
        if rules.isEmpty {
            return "已开启 · 全部模型 · \(storage.settings.webSearchMode.shortLabel) · \(actionText)"
        }
        let enabledRules = rules.filter(\.isEnabled)
        let activeModels = storage.settings.enabledModels
        let matchedCount = activeModels.filter { model in
            enabledRules.contains { $0.matches(modelName: model) }
        }.count
        if matchedCount > 0 {
            return "已开启 · \(enabledRules.count)/\(rules.count) 条规则 · 命中 \(matchedCount) 个模型 · \(actionText)"
        }
        return "已开启 · \(enabledRules.count)/\(rules.count) 条规则 · \(actionText)"
    }

    private var activeWebSearchModeBinding: Binding<WebSearchInjectionMode> {
        Binding(
            get: { storage.settings.webSearchMode },
            set: { newMode in
                storage.settings.updateActiveProfile { profile in
                    profile.webSearchMode = newMode
                }
            }
        )
    }

    private var activeWebSearchCustomJSONBinding: Binding<String> {
        Binding(
            get: { storage.settings.webSearchCustomJSON },
            set: { newJSON in
                storage.settings.updateActiveProfile { profile in
                    profile.webSearchCustomJSON = newJSON
                }
            }
        )
    }

    private func isValidWebSearchJSON(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return !obj.isEmpty
    }

    private func addWebSearchRule(defaultPattern: String = "gemini*") {
        dismissKeyboard()
        let newRule = WebSearchModelRule(
            isEnabled: true,
            modelPattern: defaultPattern,
            mode: storage.settings.webSearchMode,
            customJSON: storage.settings.webSearchCustomJSON
        )
        storage.settings.updateActiveProfile { profile in
            profile.webSearchRules.append(newRule)
        }
    }

    private func updateWebSearchRule(id: String, _ mutate: (inout WebSearchModelRule) -> Void) {
        storage.settings.updateActiveProfile { profile in
            guard let idx = profile.webSearchRules.firstIndex(where: { $0.id == id }) else { return }
            mutate(&profile.webSearchRules[idx])
        }
    }

    private func removeWebSearchRule(id: String) {
        dismissKeyboard()
        storage.settings.updateActiveProfile { profile in
            profile.webSearchRules.removeAll { $0.id == id }
        }
    }

    private let customSoftSwatches: [(name: String, bg: String, accent: String)] = [
        ("杏仁暖奶", "F7F2EA", "9E6B43"),
        ("薄荷微风", "ECF5F0", "3B7A57"),
        ("丁香暮雾", "F2EEF7", "6C5B93"),
        ("冰川浅蓝", "ECF2F8", "3A6B94"),
        ("蜜桃柔粉", "F9EFEF", "A85B6B"),
        ("松烟暖灰", "EFEFEF", "4A5568")
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissKeyboard()
                    }

                ScrollView {
                    VStack(spacing: 18) {
                        themeCustomizationCard

                        apiAndModelCard

                        generationParametersCard

                        diagnosticLogCard

                        configurationBackupCard

                        appVersionFooter
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("外观与设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if focusedField != nil {
                        Button(action: dismissKeyboard) {
                            HStack(spacing: 4) {
                                Image(systemName: "keyboard.chevron.compact.down")
                                Text("完成")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(theme.accent.opacity(0.12))
                            .clipShape(Capsule())
                        }
                    }
                }
            }
            .sheet(isPresented: $showingModelManagerSheet) {
                modelManagerSheet
            }
            .sheet(isPresented: $showingLogViewerSheet) {
                LogViewerSheet(theme: theme)
            }
            .sheet(isPresented: $showingPromptPresetsSheet) {
                SystemPromptPresetManagerSheet(theme: theme)
            }
            .sheet(item: $backupShareFile) { file in
                ActivityShareSheet(activityItems: [file.url])
            }
            .confirmationDialog("导出配置备份", isPresented: $showingBackupExportOptions, titleVisibility: .visible) {
                Button("脱敏导出（不含 API Key 与 Token）") {
                    exportBackup(includeSecrets: false)
                }
                Button("完整导出（含 API Key 与 Token）") {
                    exportBackup(includeSecrets: true)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("导出内容包含接口配置、模型列表、系统提示词预设、联网规则及 MCP 服务列表。")
            }
            .fileImporter(
                isPresented: $showingBackupImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleBackupImport(result)
            }
            .alert("配置备份", isPresented: Binding(
                get: { backupStatusMessage != nil },
                set: { if !$0 { backupStatusMessage = nil } }
            )) {
                Button("好", role: .cancel) {
                    backupStatusMessage = nil
                }
            } message: {
                Text(backupStatusMessage ?? "")
            }
            .alert("新建接口配置", isPresented: $showingAddProfileAlert) {
                TextField("配置名称，如 OpenAI / DeepSeek / 反代", text: $newProfileName)
                Button("取消", role: .cancel) {
                    newProfileName = ""
                }
                Button("创建") {
                    let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                    storage.settings.addProfile(name: name.isEmpty ? "新配置 \(storage.settings.providerProfiles.count + 1)" : name)
                    newProfileName = ""
                    fetchErrorMessage = nil
                    fetchSuccessMessage = nil
                }
            }
        }
    }

    private var activePromptPreset: SystemPromptPreset? {
        if let id = selectedPresetId ?? storage.settings.selectedPromptPresetId,
           let matched = storage.settings.promptPresets.first(where: { $0.id == id }) {
            return matched
        }
        return storage.settings.promptPresets.first(where: { $0.prompt == storage.settings.systemPrompt })
    }

    private var hasUnsavedPromptDraft: Bool {
        if let preset = activePromptPreset {
            return promptDraft != preset.prompt
        }
        return promptDraft != storage.settings.systemPrompt
    }

    private func syncPromptDraftFromStorage() {
        let resolvedId: String?
        if let id = storage.settings.selectedPromptPresetId,
           storage.settings.promptPresets.contains(where: { $0.id == id }) {
            resolvedId = id
        } else {
            resolvedId = storage.settings.promptPresets.first(where: { $0.prompt == storage.settings.systemPrompt })?.id
        }
        selectedPresetId = resolvedId
        promptDraft = storage.settings.systemPrompt
    }

    private func showPromptSavedNotice(_ message: String) {
        promptSaveNotice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if promptSaveNotice == message {
                promptSaveNotice = nil
            }
        }
    }

    private func applyPromptPreset(_ preset: SystemPromptPreset) {
        selectedPresetId = preset.id
        promptDraft = preset.prompt
        storage.settings.selectedPromptPresetId = preset.id
        storage.settings.systemPrompt = preset.prompt
        promptSaveNotice = nil
        dismissKeyboard()
    }

    private func handleTapPresetPill(_ preset: SystemPromptPreset) {
        if activePromptPreset?.id == preset.id {
            if !hasUnsavedPromptDraft {
                dismissKeyboard()
                return
            }
            // 再点当前预设时仅提示确认，不直接静默覆盖修改
            dismissKeyboard()
            pendingSwitchPreset = preset
            return
        }
        if hasUnsavedPromptDraft {
            dismissKeyboard()
            pendingSwitchPreset = preset
        } else {
            applyPromptPreset(preset)
        }
    }

    private func savePromptDraft() {
        if let preset = activePromptPreset,
           let idx = storage.settings.promptPresets.firstIndex(where: { $0.id == preset.id }) {
            storage.settings.promptPresets[idx].prompt = promptDraft
            storage.settings.selectedPromptPresetId = preset.id
            storage.settings.systemPrompt = promptDraft
            selectedPresetId = preset.id
            dismissKeyboard()
            showPromptSavedNotice("已保存到「\(preset.name)」并应用")
        } else {
            storage.settings.selectedPromptPresetId = nil
            storage.settings.systemPrompt = promptDraft
            selectedPresetId = nil
            dismissKeyboard()
            showPromptSavedNotice("已保存为全局系统提示词")
        }
    }

    private func revertPromptDraft() {
        if let preset = activePromptPreset {
            promptDraft = preset.prompt
        } else {
            promptDraft = storage.settings.systemPrompt
        }
        promptSaveNotice = nil
        dismissKeyboard()
    }

    private func savePromptDraftAsNewPreset() {
        let name = newPresetNameFromEditor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            newPresetNameFromEditor = ""
            return
        }
        let created = SystemPromptPreset(name: name, prompt: promptDraft)
        storage.settings.promptPresets.append(created)
        storage.settings.selectedPromptPresetId = created.id
        storage.settings.systemPrompt = created.prompt
        selectedPresetId = created.id
        newPresetNameFromEditor = ""
        dismissKeyboard()
        showPromptSavedNotice("已新建预设「\(created.name)」并设为全局")
    }

    private func dismissKeyboard() {
        if focusedField == .contextWindow {
            commitContextWindowInput()
        }
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func formattedContextWindowWan(_ tokens: Int) -> String {
        ContextTokenStore.formatWanNumber(tokens, fractionDigits: 2)
    }

    private func sanitizeDecimalInput(_ raw: String) -> String {
        var result = ""
        var hasDot = false
        for ch in raw {
            if ch >= "0" && ch <= "9" {
                result.append(ch)
            } else if ch == "." && !hasDot {
                if result.isEmpty {
                    result.append("0")
                }
                result.append(ch)
                hasDot = true
            }
        }
        return result
    }

    private func commitContextWindowInput() {
        let currentDisplay = formattedContextWindowWan(storage.settings.contextWindowTokens)
        if contextWindowInput == currentDisplay {
            return
        }
        guard let wanValue = Double(contextWindowInput) else {
            contextWindowInput = currentDisplay
            return
        }
        let tokens = Int((wanValue * 10_000.0).rounded())
        guard tokens >= 4_096 else {
            contextWindowInput = currentDisplay
            return
        }
        storage.settings.contextWindowTokens = tokens
        contextWindowInput = formattedContextWindowWan(tokens)
    }

    private var currentThemeSummaryName: String {
        if storage.settings.useCustomBackground {
            return "自定义"
        }
        return (SoftThemePreset(rawValue: storage.settings.themePreset) ?? .warmOat).displayName
    }

    private var themeCustomizationCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: {
                dismissKeyboard()
                withAnimation(.easeInOut(duration: 0.2)) {
                    isThemeSectionExpanded.toggle()
                }
            }) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("全局柔和背景色")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(theme.primaryText)
                        Text("当前配色：\(currentThemeSummaryName)")
                            .font(.system(size: 12))
                            .foregroundColor(theme.secondaryText)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(theme.background)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .stroke(theme.accent.opacity(0.55), lineWidth: 1.5)
                                )
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 10, height: 10)
                        }
                        Image(systemName: isThemeSectionExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.secondaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isThemeSectionExpanded {
                Divider()
                    .overlay(theme.border)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(SoftThemePreset.allCases) { preset in
                        let isSelected = !storage.settings.useCustomBackground && storage.settings.themePreset == preset.rawValue
                        let previewPalette = AppThemePalette.make(backgroundHex: preset.backgroundHex, accentHex: preset.accentHex)

                        Button(action: {
                            dismissKeyboard()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                storage.settings.useCustomBackground = false
                                storage.settings.themePreset = preset.rawValue
                            }
                        }) {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(previewPalette.background)
                                        .frame(width: 32, height: 32)
                                        .overlay(
                                            Circle()
                                                .stroke(previewPalette.accent.opacity(0.5), lineWidth: 1.5)
                                        )
                                    Circle()
                                        .fill(previewPalette.accent)
                                        .frame(width: 12, height: 12)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.displayName)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(theme.primaryText)
                                        .lineLimit(1)
                                    Text(preset.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundColor(theme.secondaryText)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 0)

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundColor(theme.accent)
                                }
                            }
                            .padding(10)
                            .background(isSelected ? theme.accent.opacity(0.1) : theme.elevatedBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(isSelected ? theme.accent : theme.border, lineWidth: isSelected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()
                    .overlay(theme.border)

                Toggle(isOn: $storage.settings.useCustomBackground) {
                    Text("启用自定义全局柔和背景色")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(theme.primaryText)
                }
                .tint(theme.accent)

                if storage.settings.useCustomBackground {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            ColorPicker("全局背景颜色", selection: Binding(
                                get: { Color(hex: storage.settings.customBackgroundHex) },
                                set: { newColor in
                                    storage.settings.customBackgroundHex = newColor.toHex()
                                }
                            ), supportsOpacity: false)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(theme.primaryText)

                            Text("#\(storage.settings.customBackgroundHex)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(theme.secondaryText)
                        }

                        HStack {
                            ColorPicker("主题强调颜色", selection: Binding(
                                get: { Color(hex: storage.settings.customAccentHex) },
                                set: { newColor in
                                    storage.settings.customAccentHex = newColor.toHex()
                                }
                            ), supportsOpacity: false)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(theme.primaryText)

                            Text("#\(storage.settings.customAccentHex)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(theme.secondaryText)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(customSoftSwatches, id: \.name) { swatch in
                                    Button(action: {
                                        storage.settings.customBackgroundHex = swatch.bg
                                        storage.settings.customAccentHex = swatch.accent
                                    }) {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(Color(hex: swatch.bg))
                                                .frame(width: 14, height: 14)
                                                .overlay(Circle().stroke(Color(hex: swatch.accent), lineWidth: 1.5))
                                            Text(swatch.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(theme.primaryText)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(theme.cardBackground)
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(theme.elevatedBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var apiAndModelCard: some View {
        let enabledCount = storage.settings.enabledModels.count
        let totalCount = storage.settings.availableModels.count

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("AI 接口与模型管理")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.primaryText)
                Spacer()
                Button(action: {
                    dismissKeyboard()
                    newProfileName = ""
                    showingAddProfileAlert = true
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("新建配置")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.accent)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(storage.settings.providerProfiles) { profile in
                        let isSelected = (profile.id == storage.settings.activeProfileId)
                        Button(action: {
                            dismissKeyboard()
                            fetchErrorMessage = nil
                            fetchSuccessMessage = nil
                            withAnimation(.easeInOut(duration: 0.16)) {
                                storage.settings.selectProfile(id: profile.id)
                            }
                        }) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(isSelected ? Color.white : theme.accent)
                                    .frame(width: 7, height: 7)
                                Text(profile.name.isEmpty ? "未命名配置" : profile.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                if !profile.enabledModels.isEmpty {
                                    Text("\(profile.enabledModels.count)")
                                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(isSelected ? Color.white.opacity(0.22) : theme.cardBackground)
                                        .clipShape(Capsule())
                                }
                            }
                            .foregroundColor(isSelected ? .white : theme.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(isSelected ? theme.accent : theme.elevatedBackground)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? theme.accent : theme.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Divider()
                .overlay(theme.border)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("配置名称")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                    Spacer()
                    if storage.settings.providerProfiles.count > 1 {
                        Button(role: .destructive, action: {
                            dismissKeyboard()
                            storage.settings.deleteProfile(id: storage.settings.activeProfileId)
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "trash")
                                Text("删除此配置")
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.red.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    TextField("例如：主力中转、OpenAI、DeepSeek", text: activeProfileNameBinding)
                        .focused($focusedField, equals: .profileName)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(theme.primaryText)

                    if !activeProfileNameBinding.wrappedValue.isEmpty && focusedField == .profileName {
                        Button(action: { activeProfileNameBinding.wrappedValue = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(theme.mutedText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(theme.elevatedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(focusedField == .profileName ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture { focusedField = .profileName }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("接口地址")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.secondaryText)

                HStack(spacing: 8) {
                    TextField("https://api.openai.com/v1", text: activeBaseURLBinding)
                        .focused($focusedField, equals: .baseURL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundColor(theme.primaryText)

                    if !activeBaseURLBinding.wrappedValue.isEmpty && focusedField == .baseURL {
                        Button(action: { activeBaseURLBinding.wrappedValue = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(theme.mutedText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(theme.elevatedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(focusedField == .baseURL ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture { focusedField = .baseURL }
            }

            HStack(spacing: 8) {
                Text("接口协议模式")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.secondaryText)
                    .fixedSize()
                Spacer(minLength: 8)
                Menu {
                    ForEach(APIProtocolMode.allCases) { mode in
                        Button(action: {
                            dismissKeyboard()
                            activeProtocolModeBinding.wrappedValue = mode
                        }) {
                            HStack {
                                Text(mode.displayName)
                                if activeProtocolModeBinding.wrappedValue == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(activeProtocolModeBinding.wrappedValue.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(theme.accent.opacity(0.12))
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(theme.elevatedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(theme.border.opacity(0.6), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("接口密钥")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.secondaryText)

                HStack(spacing: 8) {
                    Group {
                        if showApiKey {
                            TextField("sk-...", text: activeApiKeyBinding)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .submitLabel(.done)
                                .onSubmit { focusedField = nil }
                        } else {
                            SecureField("sk-...", text: activeApiKeyBinding)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .submitLabel(.done)
                                .onSubmit { focusedField = nil }
                        }
                    }
                    .focused($focusedField, equals: .apiKey)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(theme.primaryText)

                    if !activeApiKeyBinding.wrappedValue.isEmpty && focusedField == .apiKey {
                        Button(action: { activeApiKeyBinding.wrappedValue = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(theme.mutedText)
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: { showApiKey.toggle() }) {
                        Image(systemName: showApiKey ? "eye.slash.fill" : "eye.fill")
                            .font(.system(size: 14))
                            .foregroundColor(theme.mutedText)
                            .padding(.leading, 2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(theme.elevatedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(focusedField == .apiKey ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture { focusedField = .apiKey }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("可用与已启用模型")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                    Spacer()
                    Text("已勾选 \(enabledCount) / 共 \(totalCount) 个")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                }

                HStack(spacing: 8) {
                    Button(action: fetchModels) {
                        HStack(spacing: 6) {
                            if isFetchingModels {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .tint(.white)
                                Text("正在拉取...")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text("拉取接口模型")
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(isFetchingModels ? theme.mutedText : theme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(isFetchingModels || storage.settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(action: {
                        dismissKeyboard()
                        showingModelManagerSheet = true
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "checklist")
                            Text("勾选管理模型")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.accent.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if !storage.settings.enabledModels.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("此配置已勾选模型")
                            .font(.system(size: 11))
                            .foregroundColor(theme.mutedText)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(storage.settings.enabledModels, id: \.self) { m in
                                    let isCurrent = (storage.settings.modelName == m)
                                    Button(action: {
                                        storage.settings.modelName = m
                                    }) {
                                        HStack(spacing: 4) {
                                            if isCurrent {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 11))
                                            }
                                            Text(m)
                                                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                                                .lineLimit(1)
                                        }
                                        .foregroundColor(isCurrent ? .white : theme.primaryText)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(isCurrent ? theme.accent : theme.elevatedBackground)
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                } else {
                    Text("尚未勾选任何模型，请点击「拉取接口模型」或「勾选管理模型」添加。仅勾选的模型会在对话页显示。")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.mutedText)
                }

                if let success = fetchSuccessMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(success)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.accent)
                }

                if let err = fetchErrorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(err)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.red)
                }
            }

            Divider()
                .overlay(theme.border)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button(action: {
                        dismissKeyboard()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isWebSearchSectionExpanded.toggle()
                        }
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "globe")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(storage.settings.isWebSearchEnabled ? theme.accent : theme.secondaryText)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text("联网搜索参数注入")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(theme.primaryText)
                                    Image(systemName: isWebSearchSectionExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(theme.secondaryText)
                                }
                                Text(webSearchSectionSummaryText)
                                    .font(.system(size: 11))
                                    .foregroundColor(theme.mutedText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Toggle("", isOn: activeWebSearchEnabledBinding)
                        .labelsHidden()
                        .tint(theme.accent)
                }

                if isWebSearchSectionExpanded && storage.settings.isWebSearchEnabled {
                    let rules = storage.settings.webSearchRules
                    let activeModels = storage.settings.enabledModels

                    if rules.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("全部模型默认方式")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)
                                Spacer()
                                Menu {
                                    ForEach(WebSearchInjectionMode.allCases) { mode in
                                        Button(action: {
                                            dismissKeyboard()
                                            activeWebSearchModeBinding.wrappedValue = mode
                                        }) {
                                            HStack {
                                                Text(mode.displayName)
                                                if storage.settings.webSearchMode == mode {
                                                    Image(systemName: "checkmark")
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(storage.settings.webSearchMode.shortLabel)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(theme.accent)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundColor(theme.accent)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                                }
                            }

                            if storage.settings.webSearchMode == .customJSON {
                                let valid = isValidWebSearchJSON(storage.settings.webSearchCustomJSON)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("自定义注入 JSON 对象")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundColor(theme.secondaryText)
                                        Spacer()
                                        HStack(spacing: 4) {
                                            Image(systemName: valid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                            Text(valid ? "JSON 格式有效" : "请输入非空 JSON 对象")
                                        }
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(valid ? theme.accent : .orange)
                                    }

                                    TextField("{\"enable_search\": true}", text: activeWebSearchCustomJSONBinding, axis: .vertical)
                                        .lineLimit(2...6)
                                        .focused($focusedField, equals: .webSearchCustomJSON)
                                        .textInputAutocapitalization(.never)
                                        .disableAutocorrection(true)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundColor(theme.primaryText)
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                        .background(theme.elevatedBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(focusedField == .webSearchCustomJSON ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .onTapGesture {
                                            focusedField = .webSearchCustomJSON
                                        }
                                }
                            }

                            Button(action: { addWebSearchRule(defaultPattern: "gemini*") }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "plus.circle.fill")
                                    Text("添加模型匹配规则")
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(theme.accent)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("模型匹配规则")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(theme.secondaryText)
                                Spacer()
                            }

                            ForEach(rules) { rule in
                                let matched = rule.matchedModels(in: activeModels)
                                let patternBinding = Binding<String>(
                                    get: { rule.modelPattern },
                                    set: { newPattern in
                                        updateWebSearchRule(id: rule.id) { $0.modelPattern = newPattern }
                                    }
                                )
                                let enabledBinding = Binding<Bool>(
                                    get: { rule.isEnabled },
                                    set: { newEnabled in
                                        updateWebSearchRule(id: rule.id) { $0.isEnabled = newEnabled }
                                    }
                                )
                                let modeBinding = Binding<WebSearchInjectionMode>(
                                    get: { rule.mode },
                                    set: { newMode in
                                        updateWebSearchRule(id: rule.id) { $0.mode = newMode }
                                    }
                                )
                                let jsonBinding = Binding<String>(
                                    get: { rule.customJSON },
                                    set: { newJSON in
                                        updateWebSearchRule(id: rule.id) { $0.customJSON = newJSON }
                                    }
                                )

                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        Toggle("", isOn: enabledBinding)
                                            .labelsHidden()
                                            .tint(theme.accent)

                                        TextField("gemini*, gpt-4o*", text: patternBinding)
                                            .focused($focusedField, equals: .webSearchRulePattern(rule.id))
                                            .textInputAutocapitalization(.never)
                                            .disableAutocorrection(true)
                                            .submitLabel(.done)
                                            .onSubmit { focusedField = nil }
                                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                                            .foregroundColor(rule.isEnabled ? theme.primaryText : theme.mutedText)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 6)
                                            .background(theme.cardBackground)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(focusedField == .webSearchRulePattern(rule.id) ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                            )

                                        Button(action: { removeWebSearchRule(id: rule.id) }) {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundColor(.red.opacity(0.8))
                                                .frame(width: 28, height: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    HStack(spacing: 8) {
                                        Menu {
                                            ForEach(WebSearchInjectionMode.allCases) { mode in
                                                Button(action: {
                                                    dismissKeyboard()
                                                    modeBinding.wrappedValue = mode
                                                }) {
                                                    HStack {
                                                        Text(mode.displayName)
                                                        if rule.mode == mode {
                                                            Image(systemName: "checkmark")
                                                        }
                                                    }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(rule.mode.shortLabel)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundColor(theme.accent)
                                                Image(systemName: "chevron.up.chevron.down")
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .foregroundColor(theme.accent)
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(theme.accent.opacity(0.12))
                                            .clipShape(Capsule())
                                        }

                                        Spacer(minLength: 4)

                                        Text(matched.isEmpty ? "未匹配已启用模型" : "匹配 \(matched.count) 个已启用模型")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(matched.isEmpty ? theme.mutedText : theme.accent)
                                            .lineLimit(1)
                                    }

                                    if rule.mode == .customJSON {
                                        let ruleJSONValid = isValidWebSearchJSON(rule.customJSON)
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                Text("自定义 JSON")
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundColor(theme.secondaryText)
                                                Spacer()
                                                HStack(spacing: 3) {
                                                    Image(systemName: ruleJSONValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                                    Text(ruleJSONValid ? "有效" : "格式无效")
                                                }
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundColor(ruleJSONValid ? theme.accent : .orange)
                                            }

                                            TextField("{\"web_search_options\": {\"search_context_size\": \"medium\"}}", text: jsonBinding, axis: .vertical)
                                                .lineLimit(2...5)
                                                .focused($focusedField, equals: .webSearchRuleCustomJSON(rule.id))
                                                .textInputAutocapitalization(.never)
                                                .disableAutocorrection(true)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundColor(theme.primaryText)
                                                .padding(8)
                                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                                .background(theme.cardBackground)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .stroke(focusedField == .webSearchRuleCustomJSON(rule.id) ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                                )
                                        }
                                    }

                                    if !matched.isEmpty {
                                        let previewList = matched.prefix(3).joined(separator: ", ")
                                        let suffix = matched.count > 3 ? " 等 \(matched.count) 个" : ""
                                        Text("命中：\(previewList)\(suffix)")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(theme.mutedText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(10)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(theme.border.opacity(0.65), lineWidth: 1)
                                )
                            }

                            Button(action: { addWebSearchRule(defaultPattern: "gpt-4o*, o3*") }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "plus.circle.fill")
                                    Text("添加匹配规则")
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(theme.accent)
                                .padding(.top, 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var generationParametersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("生成参数与系统提示词")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.primaryText)
                Spacer()
                if focusedField == .systemPrompt {
                    Button(action: dismissKeyboard) {
                        HStack(spacing: 4) {
                            Image(systemName: "keyboard.chevron.compact.down")
                            Text("收起键盘")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.accent.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("采样温度")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                    Spacer()
                    Text(String(format: "%.2f", storage.settings.temperature))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.accent)
                }
                Slider(value: $storage.settings.temperature, in: 0.0...2.0, step: 0.05)
                    .tint(theme.accent)
            }

            HStack {
                Text("推理深度")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.secondaryText)
                Spacer()
                Picker("推理深度", selection: $storage.settings.reasoningEffort) {
                    ForEach(ReasoningEffortMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)
            }

            HStack(spacing: 8) {
                Text("上下文窗口上限")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.secondaryText)
                Spacer(minLength: 4)
                TextField("100", text: $contextWindowInput)
                    .focused($focusedField, equals: .contextWindow)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.accent)
                    .frame(width: 110)
                    .onAppear {
                        contextWindowInput = formattedContextWindowWan(storage.settings.contextWindowTokens)
                    }
                    .onChange(of: storage.settings.contextWindowTokens) { newTokens in
                        if focusedField != .contextWindow {
                            contextWindowInput = formattedContextWindowWan(newTokens)
                        }
                    }
                    .onChange(of: contextWindowInput) { newValue in
                        let cleaned = sanitizeDecimalInput(newValue)
                        if cleaned != newValue {
                            contextWindowInput = cleaned
                        }
                    }
                    .onSubmit(dismissKeyboard)
                    .onChange(of: focusedField) { newValue in
                        if newValue != .contextWindow {
                            commitContextWindowInput()
                        }
                    }
                Text("万 tokens")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.mutedText)
            }

            Divider()
                .overlay(theme.border)

            Stepper(value: $storage.settings.maxAgentSteps, in: 10...100, step: 5) {
                HStack {
                    Text("单轮 Agent 最大步数")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.primaryText)
                    Spacer()
                    Text("\(storage.settings.maxAgentSteps) 步")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.accent)
                }
            }

            Divider()
                .overlay(theme.border)

            Toggle(isOn: $storage.settings.autoCompactionEnabled) {
                Text("自动上下文压缩")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.primaryText)
            }
            .tint(theme.accent)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("系统提示词")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                    Spacer()
                    Button(action: {
                        dismissKeyboard()
                        showingPromptPresetsSheet = true
                    }) {
                        Text("管理预设")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }
                    .buttonStyle(.plain)

                    if !promptDraft.isEmpty && focusedField == .systemPrompt {
                        Button(action: { promptDraft = "" }) {
                            Text("清空")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(theme.mutedText)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !storage.settings.promptPresets.isEmpty {
                    let currentPresetId = activePromptPreset?.id
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(storage.settings.promptPresets) { preset in
                                let isActive = (currentPresetId == preset.id)
                                Button {
                                    handleTapPresetPill(preset)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(preset.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                        if isActive && hasUnsavedPromptDraft {
                                            Circle()
                                                .fill(Color.white.opacity(0.95))
                                                .frame(width: 5, height: 5)
                                        }
                                    }
                                    .foregroundColor(isActive ? .white : theme.accent)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(isActive ? theme.accent : theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                ZStack(alignment: .topLeading) {
                    if promptDraft.isEmpty {
                        Text("输入全局系统提示词...")
                            .font(.system(size: 13.5))
                            .foregroundColor(theme.mutedText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $promptDraft)
                        .focused($focusedField, equals: .systemPrompt)
                        .font(.system(size: 13.5))
                        .foregroundColor(theme.primaryText)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(minHeight: 120, maxHeight: 240)
                }
                .background(theme.elevatedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            (focusedField == .systemPrompt || hasUnsavedPromptDraft) ? theme.accent : theme.border.opacity(0.6),
                            lineWidth: hasUnsavedPromptDraft ? 1.4 : 1
                        )
                )

                if hasUnsavedPromptDraft {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            activePromptPreset.map { "「\($0.name)」有未保存修改" }
                                ?? "系统提示词有未保存修改"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.accent)

                        HStack(spacing: 8) {
                            Button {
                                savePromptDraft()
                            } label: {
                                Text(
                                    activePromptPreset.map { "保存到「\($0.name)」" }
                                        ?? "保存为全局"
                                )
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(theme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                newPresetNameFromEditor = ""
                                showingSavePresetAsAlert = true
                            } label: {
                                Text("另存为预设")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(theme.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Spacer()

                            Button {
                                revertPromptDraft()
                            } label: {
                                Text("还原")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(theme.secondaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if let notice = promptSaveNotice {
                    Text(notice)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.accent)
                }
            }
            .onAppear {
                syncPromptDraftFromStorage()
            }
            .onChange(of: storage.settings.systemPrompt) { newValue in
                if showingPromptPresetsSheet || !hasUnsavedPromptDraft {
                    selectedPresetId = storage.settings.selectedPromptPresetId
                        ?? storage.settings.promptPresets.first(where: { $0.prompt == newValue })?.id
                    promptDraft = newValue
                } else if let extId = storage.settings.selectedPromptPresetId, extId != selectedPresetId {
                    selectedPresetId = extId
                    promptDraft = newValue
                }
            }
            .onChange(of: storage.settings.selectedPromptPresetId) { newId in
                if newId != selectedPresetId {
                    selectedPresetId = newId
                    if showingPromptPresetsSheet || !hasUnsavedPromptDraft {
                        promptDraft = storage.settings.systemPrompt
                    }
                }
            }
            .onChange(of: storage.settings.promptPresets) { presets in
                if let id = selectedPresetId, !presets.contains(where: { $0.id == id }) {
                    selectedPresetId = presets.first(where: { $0.prompt == storage.settings.systemPrompt })?.id
                }
                if showingPromptPresetsSheet {
                    promptDraft = storage.settings.systemPrompt
                } else if !hasUnsavedPromptDraft, promptDraft != storage.settings.systemPrompt {
                    promptDraft = storage.settings.systemPrompt
                }
            }
            .confirmationDialog(
                "当前有未保存的提示词修改",
                isPresented: Binding(
                    get: { pendingSwitchPreset != nil },
                    set: { if !$0 { pendingSwitchPreset = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = pendingSwitchPreset {
                    let isSamePreset = (activePromptPreset?.id == target.id)
                    if let current = activePromptPreset,
                       let idx = storage.settings.promptPresets.firstIndex(where: { $0.id == current.id }) {
                        Button(isSamePreset ? "保存至「\(current.name)」" : "保存至「\(current.name)」并切换") {
                            storage.settings.promptPresets[idx].prompt = promptDraft
                            pendingSwitchPreset = nil
                            if isSamePreset {
                                storage.settings.selectedPromptPresetId = current.id
                                storage.settings.systemPrompt = promptDraft
                                selectedPresetId = current.id
                                showPromptSavedNotice("已保存到「\(current.name)」并应用")
                            } else {
                                applyPromptPreset(target)
                            }
                        }
                    }
                    Button(isSamePreset ? "还原为已保存内容" : "放弃修改并切换", role: .destructive) {
                        pendingSwitchPreset = nil
                        applyPromptPreset(target)
                    }
                }
                Button("取消", role: .cancel) {
                    pendingSwitchPreset = nil
                }
            } message: {
                if let target = pendingSwitchPreset {
                    if activePromptPreset?.id == target.id {
                        Text("「\(target.name)」有未保存修改，请选择保存或还原。")
                    } else {
                        Text("切换到「\(target.name)」前，是否先保存当前编辑内容？")
                    }
                }
            }
            .alert("另存为新预设", isPresented: $showingSavePresetAsAlert) {
                TextField("输入预设名称", text: $newPresetNameFromEditor)
                Button("保存") {
                    savePromptDraftAsNewPreset()
                }
                Button("取消", role: .cancel) {
                    newPresetNameFromEditor = ""
                }
            } message: {
                Text("将当前编辑的系统提示词保存为新预设并设为全局。")
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var diagnosticLogCard: some View {
        let warningOrErrorCount = logger.logs.filter { $0.level != .info }.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运行与流式截断诊断日志")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.primaryText)
                Spacer()
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 18))
                    .foregroundColor(theme.accent)
            }

            Toggle(isOn: Binding(
                get: { logger.isLoggingEnabled },
                set: { logger.setLoggingEnabled($0) }
            )) {
                Text("启用诊断日志")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.primaryText)
            }
            .toggleStyle(SwitchToggleStyle(tint: theme.accent))

            HStack(spacing: 10) {
                Button(action: {
                    dismissKeyboard()
                    showingLogViewerSheet = true
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "list.bullet.rectangle.portrait")
                        Text("查看诊断日志 (\(logger.logs.count))")
                        if warningOrErrorCount > 0 {
                            Text("\(warningOrErrorCount) 异常/截断")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange)
                                .clipShape(Capsule())
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(theme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                if !logger.logs.isEmpty {
                    Button(role: .destructive, action: {
                        dismissKeyboard()
                        logger.clearLogs()
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Color.red.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var configurationBackupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("配置备份与迁移")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.primaryText)
                Spacer()
                Image(systemName: "externaldrive.badge.icloud")
                    .font(.system(size: 18))
                    .foregroundColor(theme.accent)
            }

            HStack(spacing: 10) {
                Button(action: {
                    dismissKeyboard()
                    showingBackupExportOptions = true
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                        Text("导出配置")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(theme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(action: {
                    dismissKeyboard()
                    showingBackupImporter = true
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.down")
                        Text("导入配置")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(theme.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private func exportBackup(includeSecrets: Bool) {
        guard let data = storage.exportConfigurationBackupData(includeSecrets: includeSecrets) else {
            backupStatusMessage = "生成备份文件失败。"
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmm"
        let suffix = includeSecrets ? "full" : "redacted"
        let fileName = "OpenMCP_Backup_\(formatter.string(from: Date()))_\(suffix).json"
        if let file = ShareableExportFile.makeTemporaryFile(named: fileName, content: data) {
            backupShareFile = file
        } else {
            backupStatusMessage = "写入临时导出文件失败。"
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            backupStatusMessage = "读取备份文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let summary = try storage.importConfigurationBackupData(data)
                contextWindowInput = formattedContextWindowWan(storage.settings.contextWindowTokens)
                backupStatusMessage = "导入成功：已恢复 \(summary.profilesCount) 个接口配置、\(summary.serversCount) 个 MCP 服务与 \(summary.presetsCount) 个提示词预设。"
            } catch {
                backupStatusMessage = "导入失败，请确认这是有效的 OpenMCP JSON 备份文件：\(error.localizedDescription)"
            }
        }
    }

    private var modelManagerSheet: some View {
        let allModels = storage.settings.availableModels
        let enabledSet = Set(storage.settings.enabledModels)
        let query = modelSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = allModels.filter { query.isEmpty || $0.lowercased().contains(query) }

        return NavigationStack {
            ZStack {
                theme.background
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissKeyboard()
                    }

                VStack(spacing: 12) {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(theme.mutedText)
                            TextField("搜索模型名称...", text: $modelSearchText)
                                .focused($focusedField, equals: .modelSearch)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .submitLabel(.search)
                                .onSubmit { focusedField = nil }
                                .font(.system(size: 14))
                                .foregroundColor(theme.primaryText)
                            if !modelSearchText.isEmpty {
                                Button(action: { modelSearchText = "" }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(theme.mutedText)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(11)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border, lineWidth: 1))

                        HStack(spacing: 8) {
                            TextField("手动添加自定义模型 ID...", text: $customModelInput)
                                .focused($focusedField, equals: .customModel)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .submitLabel(.done)
                                .onSubmit { addCustomModel() }
                                .font(.system(size: 13.5, design: .monospaced))
                                .foregroundColor(theme.primaryText)
                                .padding(10)
                                .background(theme.cardBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border, lineWidth: 1))

                            Button(action: addCustomModel) {
                                Text("添加并勾选")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? theme.mutedText : theme.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .disabled(customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !filtered.isEmpty {
                            HStack(spacing: 10) {
                                Button(action: {
                                    selectAllFiltered(filtered)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "checkmark.square.fill")
                                        Text(query.isEmpty ? "全选 (\(filtered.count))" : "全选筛选结果 (\(filtered.count))")
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                Button(action: {
                                    deselectAllFiltered(filtered)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "square")
                                        Text(query.isEmpty ? "全不选" : "取消筛选结果")
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(theme.elevatedBackground)
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                Text("已勾选 \(enabledSet.count) 个")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    if filtered.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "square.stack.3d.up.slash")
                                .font(.system(size: 28))
                                .foregroundColor(theme.mutedText)
                            Text(allModels.isEmpty ? "当前配置暂无模型列表" : "没有匹配的模型")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                            Text("可返回上一页点击「拉取接口模型」或在上方手动输入添加")
                                .font(.system(size: 12))
                                .foregroundColor(theme.secondaryText)
                        }
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(filtered, id: \.self) { model in
                                    let isChecked = enabledSet.contains(model)
                                    let isCurrentDefault = (storage.settings.modelName == model)

                                    HStack(spacing: 10) {
                                        Button(action: {
                                            toggleModelSelection(model)
                                        }) {
                                            HStack(spacing: 10) {
                                                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                                    .font(.system(size: 18, weight: .semibold))
                                                    .foregroundColor(isChecked ? theme.accent : theme.mutedText)

                                                Text(model)
                                                    .font(.system(size: 13.5, weight: isChecked ? .semibold : .regular, design: .monospaced))
                                                    .foregroundColor(theme.primaryText)
                                                    .multilineTextAlignment(.leading)

                                                Spacer()
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if isChecked {
                                            Button(action: {
                                                storage.settings.modelName = model
                                            }) {
                                                Text(isCurrentDefault ? "当前使用" : "设为当前")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundColor(isCurrentDefault ? .white : theme.accent)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(isCurrentDefault ? theme.accent : theme.accent.opacity(0.12))
                                                    .clipShape(Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 11)
                                    .background(isChecked ? theme.accent.opacity(0.08) : theme.cardBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(isChecked ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
            }
            .navigationTitle("勾选启用模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismissKeyboard()
                        showingModelManagerSheet = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addCustomModel() {
        let trimmed = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        storage.settings.updateActiveProfile { profile in
            if !profile.availableModels.contains(trimmed) {
                profile.availableModels.insert(trimmed, at: 0)
            }
            if !profile.enabledModels.contains(trimmed) {
                profile.enabledModels.insert(trimmed, at: 0)
            }
        }
        storage.settings.modelName = trimmed
        customModelInput = ""
    }

    private func toggleModelSelection(_ model: String) {
        storage.settings.updateActiveProfile { profile in
            if let idx = profile.enabledModels.firstIndex(of: model) {
                profile.enabledModels.remove(at: idx)
            } else {
                profile.enabledModels.append(model)
            }
        }
    }

    private func selectAllFiltered(_ models: [String]) {
        storage.settings.updateActiveProfile { profile in
            var set = Set(profile.enabledModels)
            for m in models {
                set.insert(m)
            }
            profile.enabledModels = profile.availableModels.filter { set.contains($0) }
            for m in set where !profile.enabledModels.contains(m) {
                profile.enabledModels.append(m)
            }
        }
    }

    private func deselectAllFiltered(_ models: [String]) {
        let removeSet = Set(models)
        storage.settings.updateActiveProfile { profile in
            profile.enabledModels.removeAll { removeSet.contains($0) }
        }
    }

    private func fetchModels() {
        dismissKeyboard()
        fetchErrorMessage = nil
        fetchSuccessMessage = nil
        isFetchingModels = true
        let targetSettings = storage.settings
        Task {
            do {
                let models = try await OpenAIService.shared.fetchModels(settings: targetSettings)
                await MainActor.run {
                    storage.settings.updateActiveProfile { profile in
                        profile.availableModels = models
                        let validPrevious = profile.enabledModels.filter { models.contains($0) }
                        if validPrevious.isEmpty {
                            profile.enabledModels = models
                        } else {
                            profile.enabledModels = validPrevious
                        }
                    }
                    if let firstEnabled = storage.settings.enabledModels.first,
                       !storage.settings.enabledModels.contains(storage.settings.modelName) {
                        storage.settings.modelName = firstEnabled
                    }
                    fetchSuccessMessage = "已获取 \(models.count) 个模型，已启用 \(storage.settings.enabledModels.count) 个"
                    isFetchingModels = false
                    showingModelManagerSheet = true
                }
            } catch {
                await MainActor.run {
                    fetchErrorMessage = error.localizedDescription
                    isFetchingModels = false
                }
            }
        }
    }
}

private struct SystemPromptPresetManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var storage = DataStorage.shared
    let theme: AppThemePalette

    @State private var newName: String = ""
    @State private var newPrompt: String = ""
    @State private var editingPresetId: String? = nil
    @State private var editingName: String = ""
    @State private var editingPrompt: String = ""

    private var trimmedEditingName: String {
        editingName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedEditingPrompt: String {
        editingPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSaveEditingPreset: Bool {
        !trimmedEditingName.isEmpty && !trimmedEditingPrompt.isEmpty
    }

    private func beginEditing(_ preset: SystemPromptPreset) {
        editingPresetId = preset.id
        editingName = preset.name
        editingPrompt = preset.prompt
    }

    private func cancelEditing() {
        editingPresetId = nil
        editingName = ""
        editingPrompt = ""
    }

    private func saveEditing(for presetId: String) {
        guard canSaveEditingPreset,
              let idx = storage.settings.promptPresets.firstIndex(where: { $0.id == presetId }) else {
            return
        }
        storage.settings.promptPresets[idx].name = trimmedEditingName
        storage.settings.promptPresets[idx].prompt = trimmedEditingPrompt
        if storage.settings.selectedPromptPresetId == presetId {
            storage.settings.systemPrompt = trimmedEditingPrompt
        }
        cancelEditing()
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("新增提示词预设")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(theme.primaryText)

                            TextField("预设名称（如 代码审查 / 英文翻译）", text: $newName)
                                .font(.system(size: 13.5))
                                .foregroundColor(theme.primaryText)
                                .padding(10)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            TextField("输入系统提示词内容...", text: $newPrompt, axis: .vertical)
                                .lineLimit(3...8)
                                .font(.system(size: 13.5))
                                .foregroundColor(theme.primaryText)
                                .padding(10)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Button {
                                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let prompt = newPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty, !prompt.isEmpty else { return }
                                storage.settings.promptPresets.append(
                                    SystemPromptPreset(name: name, prompt: prompt)
                                )
                                newName = ""
                                newPrompt = ""
                            } label: {
                                Text("添加到预设库")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        (newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                         || newPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                            ? theme.mutedText
                                            : theme.accent
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(
                                newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || newPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                        }
                        .padding(14)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )

                        ForEach(storage.settings.promptPresets) { preset in
                            VStack(alignment: .leading, spacing: 8) {
                                if editingPresetId == preset.id {
                                    Text("编辑预设")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(theme.accent)

                                    TextField("预设名称（如 代码审查 / 英文翻译）", text: $editingName)
                                        .font(.system(size: 13.5))
                                        .foregroundColor(theme.primaryText)
                                        .padding(10)
                                        .background(theme.elevatedBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    TextField("输入系统提示词内容...", text: $editingPrompt, axis: .vertical)
                                        .lineLimit(3...12)
                                        .font(.system(size: 13.5))
                                        .foregroundColor(theme.primaryText)
                                        .padding(10)
                                        .background(theme.elevatedBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    HStack(spacing: 10) {
                                        Button {
                                            cancelEditing()
                                        } label: {
                                            Text("取消")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(theme.secondaryText)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 9)
                                                .background(theme.elevatedBackground)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            saveEditing(for: preset.id)
                                        } label: {
                                            Text("保存修改")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(.white)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 9)
                                                .background(canSaveEditingPreset ? theme.accent : theme.mutedText)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!canSaveEditingPreset)
                                    }
                                } else {
                                    HStack(spacing: 10) {
                                        Text(preset.name)
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundColor(theme.primaryText)
                                        Spacer()
                                        Button("设为全局") {
                                            storage.settings.selectedPromptPresetId = preset.id
                                            storage.settings.systemPrompt = preset.prompt
                                        }
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(theme.accent)
                                        .buttonStyle(.plain)

                                        Button {
                                            beginEditing(preset)
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundColor(theme.secondaryText)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("编辑预设")

                                        if storage.settings.promptPresets.count > 1 {
                                            Button(role: .destructive) {
                                                if editingPresetId == preset.id {
                                                    cancelEditing()
                                                }
                                                if storage.settings.selectedPromptPresetId == preset.id {
                                                    storage.settings.selectedPromptPresetId = nil
                                                }
                                                storage.settings.promptPresets.removeAll { $0.id == preset.id }
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(.red.opacity(0.85))
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("删除预设")
                                        }
                                    }
                                    Text(preset.prompt)
                                        .font(.system(size: 12))
                                        .foregroundColor(theme.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(editingPresetId == preset.id ? theme.accent.opacity(0.6) : theme.border, lineWidth: 1)
                            )
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("系统提示词预设库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("恢复默认") {
                        for def in SystemPromptPreset.builtInDefaults where !storage.settings.promptPresets.contains(where: { $0.id == def.id }) {
                            storage.settings.promptPresets.append(def)
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
