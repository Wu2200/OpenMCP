import Foundation
import JavaScriptCore
import WebKit

enum RuntimeInspectionTools {
    static let evalJSName = "sandbox_eval_js"
    static let webInspectName = "web_inspect_page"

    static let allToolNames: Set<String> = [
        evalJSName,
        webInspectName
    ]

    static let allDefinitions: [[String: Any]] = [
        [
            "type": "function",
            "function": [
                "name": evalJSName,
                "description": "在 iOS 内置 JavaScriptCore 隔离沙盒中执行或校验 JS 代码（零网络、零设备文件系统权限，毫秒级返回 console 输出、返回值与报错行号）。写完或改完 JS/用户脚本后，可用 syntax_only=true 做无副作用语法检查，或直接运行纯逻辑测试。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "code": [
                            "type": "string",
                            "description": "可选：要执行的 JavaScript 代码片段。与 workspace_path 二选一。"
                        ],
                        "workspace_path": [
                            "type": "string",
                            "description": "可选：当前对话本地工作区中的 JS 文件相对路径（如 script.js 或 auto-pager.user.js）。与 code 二选一。"
                        ],
                        "syntax_only": [
                            "type": "boolean",
                            "description": "可选：设为 true 时仅做语法解析校验（不执行顶层副作用），默认 false。"
                        ]
                    ]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": webInspectName,
                "description": "使用 iOS 内置 WKWebView 渲染本地工作区 HTML/SVG 页面或指定 http(s) 网页，自动捕获 console 日志、JS 运行时报错、页面标题与渲染后的可读正文（支持 SPA 动态页面），用于自检页面或读取动态网页。",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "workspace_path": [
                            "type": "string",
                            "description": "可选：当前对话本地工作区中的 HTML/SVG 文件相对路径。与 url 二选一。"
                        ],
                        "url": [
                            "type": "string",
                            "description": "可选：要打开的 http:// 或 https:// 网页地址。与 workspace_path 二选一。"
                        ],
                        "wait_ms": [
                            "type": "integer",
                            "description": "可选：页面加载完成后额外等待异步 JS 渲染的毫秒数（默认 300，范围 0-3000）。"
                        ],
                        "include_links": [
                            "type": "boolean",
                            "description": "可选：是否附加提取页面前 25 个链接（默认 false）。"
                        ]
                    ]
                ]
            ]
        ]
    ]

    static func isInspectionTool(_ name: String) -> Bool {
        allToolNames.contains(name)
    }

    static func readableName(_ rawName: String) -> String {
        switch rawName {
        case evalJSName: return "JS 沙盒运行/校验"
        case webInspectName: return "网页渲染自检"
        default: return rawName
        }
    }

    static func execute(
        name: String,
        argumentsJSON: String,
        conversationId: String?
    ) async -> (output: String, error: String?) {
        let args = parseJSON(argumentsJSON)
        switch name {
        case evalJSName:
            let inlineCode = (args["code"] as? String) ?? ""
            let workspacePath = (args["workspace_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let syntaxOnly = (args["syntax_only"] as? Bool) ?? false

            let sourceCode: String
            let label: String
            if !workspacePath.isEmpty {
                let loaded = await MainActor.run { () -> String? in
                    LocalWorkspaceManager.shared.readRawText(
                        relativePath: workspacePath,
                        conversationId: conversationId
                    )
                }
                guard let fileText = loaded else {
                    let msg = "当前对话工作区中不存在可读文本文件: \(workspacePath)"
                    return ("Error: \(msg)", msg)
                }
                sourceCode = fileText
                label = workspacePath
            } else if !inlineCode.isEmpty {
                sourceCode = inlineCode
                label = "inline"
            } else {
                let msg = "请至少提供 code 或 workspace_path 参数。"
                return ("Error: \(msg)", msg)
            }

            return await RuntimeInspectionService.shared.evaluateJavaScript(
                code: sourceCode,
                sourceLabel: label,
                syntaxOnly: syntaxOnly
            )

        case webInspectName:
            let rawURL = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let workspacePath = (args["workspace_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawWait = intValue(args["wait_ms"]) ?? 300
            let waitMs = max(0, min(3_000, rawWait))
            let includeLinks = (args["include_links"] as? Bool) ?? false

            if !workspacePath.isEmpty {
                return await RuntimeInspectionService.shared.inspectWorkspacePage(
                    relativePath: workspacePath,
                    conversationId: conversationId,
                    waitMs: waitMs,
                    includeLinks: includeLinks
                )
            }
            if !rawURL.isEmpty {
                return await RuntimeInspectionService.shared.inspectRemoteURL(
                    rawURL: rawURL,
                    waitMs: waitMs,
                    includeLinks: includeLinks
                )
            }
            let msg = "请至少提供 workspace_path 或 url 参数。"
            return ("Error: \(msg)", msg)

        default:
            let msg = "未知运行时检查工具: \(name)"
            return ("Error: \(msg)", msg)
        }
    }

    private static func parseJSON(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

final class RuntimeInspectionService {
    static let shared = RuntimeInspectionService()

    private let maxLogEntries = 80
    private let maxOutputChars = 16_000
    private let jsQueue = DispatchQueue(label: "com.wu.openmcp.jsc-sandbox", qos: .userInitiated)

    private init() {}

    func evaluateJavaScript(
        code: String,
        sourceLabel: String,
        syntaxOnly: Bool
    ) async -> (output: String, error: String?) {
        let logCap = maxLogEntries
        let outCap = maxOutputChars

        return await withCheckedContinuation { continuation in
            let stateLock = NSLock()
            var finished = false
            var logs: [String] = []
            var exceptionText: String? = nil

            let finishOnce: ((String, String?)) -> Void = { result in
                stateLock.lock()
                defer { stateLock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }

            // 超时保护：防止死循环卡死协程
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0) {
                finishOnce((
                    "Error: JS 沙盒执行超时（超过 5 秒），请检查是否存在死循环或阻塞逻辑。",
                    "JS 执行超时"
                ))
            }

            jsQueue.async {
                guard let context = JSContext() else {
                    finishOnce(("Error: 无法初始化 JavaScriptCore 运行时。", "JSContext 初始化失败"))
                    return
                }
                context.exceptionHandler = { _, exception in
                    guard let exc = exception else { return }
                    let msg = exc.toString() ?? "Unknown JS Error"
                    let lineNum = exc.objectForKeyedSubscript("line")?.toInt32() ?? 0
                    let colNum = exc.objectForKeyedSubscript("column")?.toInt32() ?? 0
                    stateLock.lock()
                    if lineNum > 0 {
                        exceptionText = "第 \(lineNum) 行第 \(colNum) 列：\(msg)"
                    } else {
                        exceptionText = msg
                    }
                    stateLock.unlock()
                }

                let logBlock: @convention(block) (String, String) -> Void = { level, message in
                    stateLock.lock()
                    defer { stateLock.unlock() }
                    if logs.count < logCap {
                        logs.append("[\(level)] \(String(message.prefix(1_000)))")
                    }
                }
                context.setObject(logBlock, forKeyedSubscript: "__openmcp_log" as NSString)

                let bootstrap = """
                (function() {
                    function fmt(args) {
                        var out = [];
                        for (var i = 0; i < args.length; i++) {
                            var v = args[i];
                            if (v === undefined) { out.push('undefined'); }
                            else if (v === null) { out.push('null'); }
                            else if (typeof v === 'object') {
                                try { out.push(JSON.stringify(v)); } catch (e) { out.push(String(v)); }
                            } else {
                                out.push(String(v));
                            }
                        }
                        return out.join(' ');
                    }
                    globalThis.console = {
                        log: function() { __openmcp_log('log', fmt(arguments)); },
                        info: function() { __openmcp_log('info', fmt(arguments)); },
                        warn: function() { __openmcp_log('warn', fmt(arguments)); },
                        error: function() { __openmcp_log('error', fmt(arguments)); }
                    };
                })();
                """
                context.evaluateScript(bootstrap)

                let evalResult: JSValue?
                if syntaxOnly {
                    guard let jsonData = try? JSONSerialization.data(withJSONObject: [code]),
                          let jsonArrayString = String(data: jsonData, encoding: .utf8) else {
                        finishOnce(("Error: 无法编码待校验代码。", "编码失败"))
                        return
                    }
                    let checkScript = """
                    (function() {
                        var src = \(jsonArrayString)[0];
                        new Function(src);
                        return 'SYNTAX_OK';
                    })();
                    """
                    evalResult = context.evaluateScript(checkScript)
                } else {
                    evalResult = context.evaluateScript(code)
                }

                stateLock.lock()
                let capturedException = exceptionText
                let capturedLogs = logs
                stateLock.unlock()

                if let err = capturedException {
                    var parts: [String] = ["JS 校验/运行出错（来源：\(sourceLabel)）：\(err)"]
                    if !capturedLogs.isEmpty {
                        parts.append("Console 输出：\n" + capturedLogs.joined(separator: "\n"))
                    }
                    finishOnce((String(parts.joined(separator: "\n\n").prefix(outCap)), err))
                    return
                }

                if syntaxOnly {
                    finishOnce(("语法校验通过（来源：\(sourceLabel)，共 \(code.count) 字符，未执行顶层代码）。", nil))
                    return
                }

                var resultSummary = "undefined"
                if let val = evalResult {
                    if val.isUndefined {
                        resultSummary = "undefined"
                    } else if val.isNull {
                        resultSummary = "null"
                    } else if val.isObject || val.isArray {
                        context.setObject(val, forKeyedSubscript: "__openmcp_last_val" as NSString)
                        if let strVal = context.evaluateScript("(function(){ try { return JSON.stringify(__openmcp_last_val, null, 2); } catch(e) { return String(__openmcp_last_val); } })()"),
                           let text = strVal.toString() {
                            resultSummary = text
                        } else {
                            resultSummary = val.toString() ?? "object"
                        }
                    } else {
                        resultSummary = val.toString() ?? ""
                    }
                }

                var sections: [String] = ["JS 沙盒运行成功（来源：\(sourceLabel)）"]
                sections.append("返回值：\n\(String(resultSummary.prefix(8_000)))")
                if !capturedLogs.isEmpty {
                    sections.append("Console 输出（\(capturedLogs.count) 条）：\n" + capturedLogs.joined(separator: "\n"))
                }
                finishOnce((String(sections.joined(separator: "\n\n").prefix(outCap)), nil))
            }
        }
    }

    @MainActor
    func inspectWorkspacePage(
        relativePath: String,
        conversationId: String?,
        waitMs: Int,
        includeLinks: Bool
    ) async -> (output: String, error: String?) {
        guard let normalized = try? LocalWorkspaceManager.shared.normalizeRelativePath(relativePath),
              let fileURL = LocalWorkspaceManager.shared.urlForFile(relativePath: normalized, conversationId: conversationId) else {
            let msg = "当前对话工作区中不存在文件: \(relativePath)"
            return ("Error: \(msg)", msg)
        }
        let readAccessRoot = LocalWorkspaceManager.rootURL(for: conversationId)
        let ext = fileURL.pathExtension.lowercased()
        let inspector = HeadlessWebInspector()
        // 对于不依赖同目录相对资源的单文件 HTML，使用虚拟 https 同源加载，避免 WKWebView file:// 将运行时报错遮蔽为 "Script error."
        if (ext == "html" || ext == "htm"),
           let html = LocalWorkspaceManager.shared.readRawText(relativePath: normalized, conversationId: conversationId),
           !Self.referencesRelativeLocalAsset(in: html) {
            return await inspector.inspect(
                source: .htmlString(html: html, baseURL: URL(string: "https://openmcp.local/"), label: normalized),
                waitMs: waitMs,
                includeLinks: includeLinks,
                maxOutputChars: maxOutputChars
            )
        }
        return await inspector.inspect(
            source: .file(fileURL: fileURL, readAccessURL: readAccessRoot, label: normalized),
            waitMs: waitMs,
            includeLinks: includeLinks,
            maxOutputChars: maxOutputChars
        )
    }

    private static func referencesRelativeLocalAsset(in html: String) -> Bool {
        let pattern = #"(?:src|href)\s*=\s*["'](?!https?:|//|data:|blob:|mailto:|tel:|#|javascript:)[^"']+["']"#
        return html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    @MainActor
    func inspectRemoteURL(
        rawURL: String,
        waitMs: Int,
        includeLinks: Bool
    ) async -> (output: String, error: String?) {
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            let msg = "仅支持 http:// 或 https:// 网页地址: \(rawURL)"
            return ("Error: \(msg)", msg)
        }
        let inspector = HeadlessWebInspector()
        return await inspector.inspect(
            source: .remote(url: url),
            waitMs: waitMs,
            includeLinks: includeLinks,
            maxOutputChars: maxOutputChars
        )
    }
}

@MainActor
private final class HeadlessWebInspector: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    enum Source {
        case file(fileURL: URL, readAccessURL: URL, label: String)
        case htmlString(html: String, baseURL: URL?, label: String)
        case remote(url: URL)
    }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<(output: String, error: String?), Never>?
    private var consoleLogs: [String] = []
    private var pageErrors: [String] = []
    private var didFinishResuming = false
    private var waitMs = 300
    private var includeLinks = false
    private var maxOutputChars = 16_000
    private var sourceLabel = ""
    private var timeoutTask: Task<Void, Never>?

    func inspect(
        source: Source,
        waitMs: Int,
        includeLinks: Bool,
        maxOutputChars: Int
    ) async -> (output: String, error: String?) {
        self.waitMs = waitMs
        self.includeLinks = includeLinks
        self.maxOutputChars = maxOutputChars

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let contentController = WKUserContentController()
        contentController.add(self, name: "openmcpLog")
        let hookScript = WKUserScript(
            source: """
            (function() {
                function send(level, args) {
                    try {
                        var parts = [];
                        for (var i = 0; i < args.length; i++) {
                            var v = args[i];
                            if (v === undefined) parts.push('undefined');
                            else if (v === null) parts.push('null');
                            else if (typeof v === 'object') {
                                try { parts.push(JSON.stringify(v)); } catch (e) { parts.push(String(v)); }
                            } else parts.push(String(v));
                        }
                        window.webkit.messageHandlers.openmcpLog.postMessage({ level: level, message: parts.join(' ') });
                    } catch (e) {}
                }
                ['log', 'info', 'warn', 'error'].forEach(function(fn) {
                    var orig = console[fn];
                    console[fn] = function() {
                        send(fn, arguments);
                        if (orig) try { orig.apply(console, arguments); } catch (e) {}
                    };
                });
                window.addEventListener('error', function(e) {
                    var errObj = e.error;
                    var msg = (errObj && (errObj.name ? errObj.name + ': ' + (errObj.message || '') : errObj.message)) || e.message || 'Script error';
                    var loc = e.lineno ? ' (L' + e.lineno + (e.colno ? ':' + e.colno : '') + ')' : '';
                    send('pageerror', [msg + loc]);
                });
                window.addEventListener('unhandledrejection', function(e) {
                    var reason = e.reason;
                    var msg = reason ? (reason.name ? reason.name + ': ' + (reason.message || '') : (reason.message || String(reason))) : 'Unhandled promise rejection';
                    send('pageerror', [msg]);
                });
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(hookScript)
        config.userContentController = contentController

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        wv.navigationDelegate = self
        self.webView = wv

        return await withCheckedContinuation { continuation in
            self.continuation = continuation

            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard let self = self, !self.didFinishResuming else { return }
                self.finish(output: "Error: 页面加载超时（12 秒）：\(self.sourceLabel)", error: "页面加载超时")
            }

            switch source {
            case .file(let fileURL, let readAccessURL, let label):
                self.sourceLabel = label
                wv.loadFileURL(fileURL, allowingReadAccessTo: readAccessURL)
            case .htmlString(let html, let baseURL, let label):
                self.sourceLabel = label
                wv.loadHTMLString(html, baseURL: baseURL)
            case .remote(let url):
                self.sourceLabel = url.absoluteString
                var req = URLRequest(url: url, timeoutInterval: 10)
                req.setValue("OpenMCP-iOS/1.0", forHTTPHeaderField: "User-Agent")
                wv.load(req)
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "openmcpLog",
              let body = message.body as? [String: Any] else { return }
        let level = (body["level"] as? String) ?? "log"
        let text = String(((body["message"] as? String) ?? "").prefix(800))
        if level == "log" || level == "info" {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "Polyfills scripts started." || trimmed == "Polyfills scripts-post started." {
                return
            }
        }
        if level == "pageerror" || level == "error" {
            if pageErrors.count < 40 {
                pageErrors.append("[\(level)] \(text)")
            }
        } else if consoleLogs.count < 50 {
            consoleLogs.append("[\(level)] \(text)")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !didFinishResuming else { return }
        let delayNs = UInt64(waitMs) * 1_000_000
        Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            self?.extractSnapshot()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(output: "Error: 页面加载失败（\(sourceLabel)）：\(error.localizedDescription)", error: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(output: "Error: 无法访问页面（\(sourceLabel)）：\(error.localizedDescription)", error: error.localizedDescription)
    }

    private func extractSnapshot() {
        guard let wv = webView, !didFinishResuming else { return }
        let wantLinks = includeLinks ? "true" : "false"
        let js = """
        (function() {
            var title = document.title || '';
            var url = location.href || '';
            var text = document.body ? (document.body.innerText || '') : (document.documentElement ? (document.documentElement.textContent || '') : '');
            text = text.replace(/\\n{3,}/g, '\\n\\n').trim();
            var links = [];
            if (\(wantLinks)) {
                var nodes = document.querySelectorAll('a[href]');
                for (var i = 0; i < Math.min(nodes.length, 25); i++) {
                    var label = (nodes[i].innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
                    links.push((label ? label + ': ' : '') + nodes[i].href);
                }
            }
            return JSON.stringify({ title: title, url: url, text: text.slice(0, 12000), textLength: text.length, links: links });
        })();
        """
        wv.evaluateJavaScript(js) { [weak self] value, error in
            guard let self = self, !self.didFinishResuming else { return }
            if let error = error {
                self.finish(output: "Error: 读取页面快照失败：\(error.localizedDescription)", error: error.localizedDescription)
                return
            }
            var parts: [String] = ["页面渲染检查完成（来源：\(self.sourceLabel)）"]
            if let jsonString = value as? String,
               let data = jsonString.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let title = (obj["title"] as? String) ?? ""
                let finalURL = (obj["url"] as? String) ?? ""
                let text = (obj["text"] as? String) ?? ""
                let textLen = (obj["textLength"] as? Int) ?? text.count
                let links = (obj["links"] as? [String]) ?? []

                parts.append("标题：\(title.isEmpty ? "（无标题）" : title)\n地址：\(finalURL)")
                if !self.pageErrors.isEmpty {
                    parts.append("JS 运行时/控制台错误（\(self.pageErrors.count) 条）：\n" + self.pageErrors.joined(separator: "\n"))
                } else {
                    parts.append("JS 错误：无")
                }
                if !self.consoleLogs.isEmpty {
                    parts.append("Console 日志（\(self.consoleLogs.count) 条）：\n" + self.consoleLogs.joined(separator: "\n"))
                }
                if !text.isEmpty {
                    let truncatedHint = textLen > text.count ? "\n…（正文共 \(textLen) 字，已截取前 \(text.count) 字）" : ""
                    parts.append("渲染正文：\n\(text)\(truncatedHint)")
                } else {
                    parts.append("渲染正文：（空）")
                }
                if !links.isEmpty {
                    parts.append("页面链接（前 \(links.count) 条）：\n" + links.joined(separator: "\n"))
                }
            }
            let combined = String(parts.joined(separator: "\n\n").prefix(self.maxOutputChars))
            self.finish(output: combined, error: nil)
        }
    }

    private func finish(output: String, error: String?) {
        guard !didFinishResuming else { return }
        didFinishResuming = true
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "openmcpLog")
        webView = nil
        let cont = continuation
        continuation = nil
        cont?.resume(returning: (output, error))
    }
}
