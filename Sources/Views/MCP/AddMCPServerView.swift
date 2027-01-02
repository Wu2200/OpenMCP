import SwiftUI
import UIKit

struct AddMCPServerView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var storage: DataStorage

    var server: MCPServer?

    @State private var name: String = ""
    @State private var url: String = ""
    @State private var token: String = ""
    @State private var initialToken: String = ""
    @State private var didLoadInitialServer: Bool = false
    @State private var customHeaders: [MCPHeaderItem] = []
    @State private var showToken: Bool = false
    @State private var isTesting: Bool = false
    @State private var testResult: String? = nil
    @State private var isSuccess: Bool = false
    @State private var fetchedTools: [MCPTool] = []
    @State private var fetchedResources: [MCPResource] = []
    @State private var fetchedPrompts: [MCPPrompt] = []

    private enum ServerField: Hashable {
        case name
        case url
        case token
    }

    @FocusState private var focusedField: ServerField?

    private var theme: AppThemePalette {
        storage.settings.currentTheme
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedURL: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFormValid: Bool {
        !trimmedName.isEmpty && !trimmedURL.isEmpty
    }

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
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 8) {
                                Text("服务连接配置")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(theme.primaryText)
                                Spacer()
                                Button(action: importFromClipboard) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.on.clipboard")
                                        Text("粘贴配置")
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(theme.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(theme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                if focusedField != nil {
                                    Button(action: dismissKeyboard) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "keyboard.chevron.compact.down")
                                            Text("收起")
                                        }
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(theme.accent)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(theme.accent.opacity(0.12))
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("服务名称")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)

                                HStack(spacing: 8) {
                                    TextField("例如 GitHub、Tavily、Cloudflare", text: $name)
                                        .focused($focusedField, equals: .name)
                                        .submitLabel(.next)
                                        .onSubmit { focusedField = .url }
                                        .font(.system(size: 15))
                                        .foregroundColor(theme.primaryText)

                                    if !name.isEmpty && focusedField == .name {
                                        Button(action: { name = "" }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(theme.mutedText)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(12)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(focusedField == .name ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .onTapGesture { focusedField = .name }
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("接口地址")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)

                                HStack(spacing: 8) {
                                    TextField("https://example.com/mcp 或 http://127.0.0.1:9979/mcp", text: $url)
                                        .focused($focusedField, equals: .url)
                                        .textInputAutocapitalization(.never)
                                        .disableAutocorrection(true)
                                        .keyboardType(.URL)
                                        .submitLabel(.next)
                                        .onSubmit { focusedField = .token }
                                        .font(.system(size: 14, design: .monospaced))
                                        .foregroundColor(theme.primaryText)

                                    if !url.isEmpty && focusedField == .url {
                                        Button(action: { url = "" }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(theme.mutedText)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(12)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(focusedField == .url ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .onTapGesture { focusedField = .url }

                                Text("支持远程 HTTPS 与本机/局域网/Tailscale HTTP；本机地址（127.0.0.1 / localhost）会自动绕过系统代理直连。")
                                    .font(.system(size: 11))
                                    .foregroundColor(theme.mutedText)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("认证令牌")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)

                                HStack(spacing: 8) {
                                    Group {
                                        if showToken {
                                            TextField("选填鉴权密钥", text: $token)
                                                .textInputAutocapitalization(.never)
                                                .disableAutocorrection(true)
                                                .submitLabel(.done)
                                                .onSubmit { focusedField = nil }
                                        } else {
                                            SecureField("选填鉴权密钥", text: $token)
                                                .textInputAutocapitalization(.never)
                                                .disableAutocorrection(true)
                                                .submitLabel(.done)
                                                .onSubmit { focusedField = nil }
                                        }
                                    }
                                    .focused($focusedField, equals: .token)
                                    .font(.system(size: 14))
                                    .foregroundColor(theme.primaryText)

                                    if !token.isEmpty && focusedField == .token {
                                        Button(action: { token = "" }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(theme.mutedText)
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    Button(action: { showToken.toggle() }) {
                                        Image(systemName: showToken ? "eye.slash.fill" : "eye.fill")
                                            .font(.system(size: 14))
                                            .foregroundColor(theme.mutedText)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(12)
                                .background(theme.elevatedBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(focusedField == .token ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .onTapGesture { focusedField = .token }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("自定义请求头")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(theme.secondaryText)
                                    Spacer()
                                    Button {
                                        customHeaders.append(MCPHeaderItem(key: "", value: ""))
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "plus.circle.fill")
                                            Text("添加")
                                        }
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                }

                                ForEach($customHeaders) { $header in
                                    HStack(spacing: 8) {
                                        TextField("Header 名（如 X-API-Key）", text: $header.key)
                                            .textInputAutocapitalization(.never)
                                            .disableAutocorrection(true)
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundColor(theme.primaryText)
                                            .padding(9)
                                            .background(theme.elevatedBackground)
                                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                                        TextField("Value", text: $header.value)
                                            .textInputAutocapitalization(.never)
                                            .disableAutocorrection(true)
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundColor(theme.primaryText)
                                            .padding(9)
                                            .background(theme.elevatedBackground)
                                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                                        Button {
                                            customHeaders.removeAll { $0.id == header.id }
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12))
                                                .foregroundColor(.red.opacity(0.8))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Button(action: testAndFetch) {
                                HStack(spacing: 8) {
                                    if isTesting {
                                        ProgressView()
                                            .scaleEffect(0.85)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "bolt.horizontal.fill")
                                    }
                                    Text(isTesting ? "正在握手并拉取工具..." : "测试连接并获取工具")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background((isTesting || !isFormValid) ? theme.mutedText : theme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .disabled(isTesting || !isFormValid)

                            if let res = testResult {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundColor(isSuccess ? theme.accent : .red)
                                    Text(res)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(isSuccess ? theme.accent : .red)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background((isSuccess ? theme.accent : Color.red).opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        .padding(16)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )

                        if !fetchedTools.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("已发现工具 (\(fetchedTools.count))")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(theme.primaryText)

                                ForEach(fetchedTools) { tool in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(tool.name)
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            .foregroundColor(theme.accent)
                                        Text(tool.description)
                                            .font(.system(size: 12))
                                            .foregroundColor(theme.secondaryText)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(theme.elevatedBackground)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                            .padding(16)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(theme.border, lineWidth: 1)
                            )
                        }
                    }
                    .padding(16)
                    .background(
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                dismissKeyboard()
                            }
                    )
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(server == nil ? "添加 MCP 服务" : "编辑 MCP 服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismissKeyboard()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveServer()
                    }
                    .disabled(!isFormValid)
                }
            }
            .onAppear {
                guard !didLoadInitialServer else { return }
                didLoadInitialServer = true
                if let s = server {
                    name = s.name
                    url = s.url
                    token = s.token
                    initialToken = s.token.trimmingCharacters(in: .whitespacesAndNewlines)
                    customHeaders = s.customHeaders
                    fetchedTools = s.tools
                    fetchedResources = s.resources
                    fetchedPrompts = s.prompts
                }
            }
        }
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func importFromClipboard() {
        dismissKeyboard()
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            isSuccess = false
            testResult = "剪贴板为空，请先复制客户端配置 JSON 或 MCP 地址。"
            return
        }

        guard let parsed = Self.parseClientConfig(raw) else {
            isSuccess = false
            testResult = "未识别出有效的 MCP 配置 JSON 或 HTTP(S) 地址。"
            return
        }

        if let parsedName = parsed.name, !parsedName.isEmpty, trimmedName.isEmpty || server == nil {
            name = parsedName
        }
        url = parsed.url
        if let parsedToken = parsed.token, !parsedToken.isEmpty {
            token = parsedToken
        }
        if !parsed.headers.isEmpty {
            customHeaders = parsed.headers
        }
        isSuccess = true
        testResult = "已从剪贴板导入配置，点击「测试连接并获取工具」即可验证。"
    }

    static func parseClientConfig(_ raw: String) -> (name: String?, url: String, token: String?, headers: [MCPHeaderItem])? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let directURL = URL(string: trimmed),
           let scheme = directURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           directURL.host != nil {
            return (directURL.host, trimmed, nil, [])
        }

        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var entryName: String? = nil
        var entryDict: [String: Any]? = nil

        if let serversDict = (json["mcpServers"] as? [String: Any]) ?? (json["servers"] as? [String: Any]),
           let first = serversDict.sorted(by: { $0.key < $1.key }).first(where: { $0.value is [String: Any] }),
           let dict = first.value as? [String: Any] {
            entryName = first.key
            entryDict = dict
        } else {
            entryName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            entryDict = json
        }

        guard let config = entryDict else { return nil }
        let rawURL = (config["url"] as? String)
            ?? (config["httpUrl"] as? String)
            ?? (config["serverUrl"] as? String)
            ?? (config["endpoint"] as? String)
        guard let urlStr = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsedURL = URL(string: urlStr),
              let scheme = parsedURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsedURL.host != nil else {
            return nil
        }

        var extractedToken: String? = ((config["token"] as? String) ?? (config["bearerToken"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var extraHeaders: [MCPHeaderItem] = []

        if let headersDict = config["headers"] as? [String: Any] {
            for key in headersDict.keys.sorted() {
                guard let valStr = headersDict[key] as? String else { continue }
                let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedVal = valStr.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedKey.isEmpty, !trimmedVal.isEmpty else { continue }
                if trimmedKey.lowercased() == "authorization" && (extractedToken == nil || extractedToken?.isEmpty == true) {
                    if trimmedVal.lowercased().hasPrefix("bearer ") {
                        extractedToken = String(trimmedVal.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        extractedToken = trimmedVal
                    }
                } else {
                    extraHeaders.append(MCPHeaderItem(key: trimmedKey, value: trimmedVal))
                }
            }
        }

        if let currentName = entryName, currentName.isEmpty {
            entryName = nil
        }
        return (entryName ?? parsedURL.host, urlStr, extractedToken, extraHeaders)
    }

    private func testAndFetch() {
        dismissKeyboard()
        let cleanName = trimmedName
        let cleanURL = trimmedURL
        let cleanToken = trimmedToken
        guard let parsedURL = URL(string: cleanURL),
              let scheme = parsedURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsedURL.host != nil else {
            isSuccess = false
            testResult = "接口地址格式无效，请输入以 http:// 或 https:// 开头的完整地址（如 http://127.0.0.1:9979/mcp）。"
            return
        }

        isTesting = true
        testResult = nil
        let sanitizedHeaders = customHeaders.filter { !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let target = MCPServer(name: cleanName, url: cleanURL, token: cleanToken, customHeaders: sanitizedHeaders)

        Task {
            do {
                let tools = try await MCPService.shared.fetchTools(from: target)
                let resources = (try? await MCPService.shared.fetchResources(from: target)) ?? []
                let prompts = (try? await MCPService.shared.fetchPrompts(from: target)) ?? []
                await MainActor.run {
                    let merged = MCPService.mergeTools(existing: fetchedTools, fetched: tools)
                    fetchedTools = merged
                    fetchedResources = resources
                    fetchedPrompts = prompts
                    isSuccess = true
                    var extra: [String] = []
                    if !resources.isEmpty { extra.append("\(resources.count) 个资源") }
                    if !prompts.isEmpty { extra.append("\(prompts.count) 个模板") }
                    let extraSuffix = extra.isEmpty ? "" : "（\(extra.joined(separator: "、"))）"
                    testResult = "连接成功，共发现 \(merged.count) 个可用工具\(extraSuffix)"
                    isTesting = false
                }
            } catch {
                await MainActor.run {
                    isSuccess = false
                    testResult = "连接失败: \(error.localizedDescription)"
                    isTesting = false
                }
            }
        }
    }

    private func saveServer() {
        dismissKeyboard()
        let cleanName = trimmedName
        let cleanURL = trimmedURL
        let cleanToken = trimmedToken
        var s = server ?? MCPServer(name: cleanName, url: cleanURL, token: cleanToken)
        s.name = cleanName
        s.url = cleanURL
        s.token = cleanToken
        s.customHeaders = customHeaders.filter { !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !fetchedTools.isEmpty || !fetchedResources.isEmpty || !fetchedPrompts.isEmpty {
            s.tools = fetchedTools
            s.resources = fetchedResources
            s.prompts = fetchedPrompts
            s.lastChecked = Date()
            s.statusMessage = "连接正常"
        }
        let allowClearingToken = (server != nil && !initialToken.isEmpty && cleanToken.isEmpty)
        storage.addOrUpdateServer(s, persistImmediately: true, allowClearingToken: allowClearingToken)
        dismiss()
    }
}
