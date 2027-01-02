import Foundation
import JavaScriptCore
import UIKit
import WebKit

struct RuntimeInspectionResult {
    let output: String
    let images: [MCPExtractedImage]
    let error: String?

    init(output: String, images: [MCPExtractedImage] = [], error: String? = nil) {
        self.output = output
        self.images = images
        self.error = error
    }
}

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
                "description": "使用 iOS 内置纯内存 WKWebView（不留磁盘缓存/Cookie）渲染本地工作区 HTML/SVG 页面或指定 http(s) 网页，自动捕获 console 日志、JS 报错、页面标题与渲染正文；支持 include_html（超长自动头尾保留防漏底部）/selector 查看真实 DOM 结构、支持 await Promise 的异步 eval_js（单次返回上限 20000 字），以及可选截图回传和 mobile/desktop Safari UA 切换。",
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
                        ],
                        "include_html": [
                            "type": "boolean",
                            "description": "可选：是否返回精简后的页面 HTML 结构（自动剥离 script/style/noscript 并折叠 svg 内部；超过 12000 字时保留头部 6000 字 + 尾部 6000 字，避免漏掉底部分页栏；默认 false）。"
                        ],
                        "selector": [
                            "type": "string",
                            "description": "可选：CSS 选择器，返回匹配元素数量及前 10 个元素的 outerHTML（适合精准审查列表容器、分页按钮等真实 DOM）。"
                        ],
                        "eval_js": [
                            "type": "string",
                            "description": "可选：在页面加载完成后于真实 DOM 上下文中执行的 JS（支持表达式、多语句与 await Promise，返回值上限 20000 字；可用于测选择器、点击弹窗后等待异步加载并返回最新结果；执行后自动等待 250ms 再抓取快照）。"
                        ],
                        "include_screenshot": [
                            "type": "boolean",
                            "description": "可选：是否截取当前渲染视口截图并作为图片附件回传给视觉模型查看（默认 false，仅在排查布局、遮罩弹窗或视觉自检时开启）。"
                        ],
                        "user_agent": [
                            "type": "string",
                            "description": "可选：\"mobile\"（默认，iPhone Safari UA 与 390x844 视口）或 \"desktop\"（macOS Safari UA 与 1280x800 视口）。"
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
    ) async -> RuntimeInspectionResult {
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
                    return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)
                }
                sourceCode = fileText
                label = workspacePath
            } else if !inlineCode.isEmpty {
                sourceCode = inlineCode
                label = "inline"
            } else {
                let msg = "请至少提供 code 或 workspace_path 参数。"
                return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)
            }

            let res = await RuntimeInspectionService.shared.evaluateJavaScript(
                code: sourceCode,
                sourceLabel: label,
                syntaxOnly: syntaxOnly
            )
            return RuntimeInspectionResult(output: res.output, error: res.error)

        case webInspectName:
            let rawURL = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let workspacePath = (args["workspace_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawWait = intValue(args["wait_ms"]) ?? 300
            let waitMs = max(0, min(3_000, rawWait))
            let includeLinks = (args["include_links"] as? Bool) ?? false
            let includeHTML = (args["include_html"] as? Bool) ?? false
            let includeScreenshot = (args["include_screenshot"] as? Bool) ?? false
            let selector = (args["selector"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let evalJS = (args["eval_js"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawUA = (args["user_agent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "mobile"
            let useDesktopUA = (rawUA == "desktop")
            let options = WebInspectOptions(
                waitMs: waitMs,
                includeLinks: includeLinks,
                includeHTML: includeHTML,
                includeScreenshot: includeScreenshot,
                selector: (selector?.isEmpty == false) ? selector : nil,
                evalJS: (evalJS?.isEmpty == false) ? evalJS : nil,
                useDesktopUA: useDesktopUA
            )

            if !workspacePath.isEmpty {
                return await RuntimeInspectionService.shared.inspectWorkspacePage(
                    relativePath: workspacePath,
                    conversationId: conversationId,
                    options: options
                )
            }
            if !rawURL.isEmpty {
                return await RuntimeInspectionService.shared.inspectRemoteURL(
                    rawURL: rawURL,
                    options: options
                )
            }
            let msg = "请至少提供 workspace_path 或 url 参数。"
            return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)

        default:
            let msg = "未知运行时检查工具: \(name)"
            return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)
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

struct WebInspectOptions {
    let waitMs: Int
    let includeLinks: Bool
    let includeHTML: Bool
    let includeScreenshot: Bool
    let selector: String?
    let evalJS: String?
    let useDesktopUA: Bool
}

final class RuntimeInspectionService {
    static let shared = RuntimeInspectionService()

    private let maxLogEntries = 80
    private let maxOutputChars = 36_000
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
        options: WebInspectOptions
    ) async -> RuntimeInspectionResult {
        guard let normalized = try? LocalWorkspaceManager.shared.normalizeRelativePath(relativePath),
              let fileURL = LocalWorkspaceManager.shared.urlForFile(relativePath: normalized, conversationId: conversationId) else {
            let msg = "当前对话工作区中不存在文件: \(relativePath)"
            return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)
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
                options: options,
                maxOutputChars: maxOutputChars
            )
        }
        return await inspector.inspect(
            source: .file(fileURL: fileURL, readAccessURL: readAccessRoot, label: normalized),
            options: options,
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
        options: WebInspectOptions
    ) async -> RuntimeInspectionResult {
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            let msg = "仅支持 http:// 或 https:// 网页地址: \(rawURL)"
            return RuntimeInspectionResult(output: "Error: \(msg)", error: msg)
        }
        let inspector = HeadlessWebInspector()
        return await inspector.inspect(
            source: .remote(url: url),
            options: options,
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

    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<RuntimeInspectionResult, Never>?
    private var consoleLogs: [String] = []
    private var pageErrors: [String] = []
    private var didFinishResuming = false
    private var options = WebInspectOptions(
        waitMs: 300,
        includeLinks: false,
        includeHTML: false,
        includeScreenshot: false,
        selector: nil,
        evalJS: nil,
        useDesktopUA: false
    )
    private var evalResultText: String? = nil
    private var maxOutputChars = 36_000
    private var sourceLabel = ""
    private var timeoutTask: Task<Void, Never>?

    func inspect(
        source: Source,
        options: WebInspectOptions,
        maxOutputChars: Int
    ) async -> RuntimeInspectionResult {
        self.options = options
        self.maxOutputChars = maxOutputChars
        self.evalResultText = nil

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

        let selectedUA = options.useDesktopUA ? Self.desktopUserAgent : Self.mobileUserAgent
        let viewport = options.useDesktopUA
            ? CGRect(x: 0, y: 0, width: 1280, height: 800)
            : CGRect(x: 0, y: 0, width: 390, height: 844)
        let wv = WKWebView(frame: viewport, configuration: config)
        wv.customUserAgent = selectedUA
        wv.navigationDelegate = self
        self.webView = wv

        return await withCheckedContinuation { continuation in
            self.continuation = continuation

            self.timeoutTask = Task { @MainActor [weak self] in
                let timeoutSeconds: UInt64 = options.evalJS != nil ? 20 : 15
                try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                guard let self = self, !self.didFinishResuming else { return }
                self.finish(output: "Error: 页面加载/执行超时（\(timeoutSeconds) 秒）：\(self.sourceLabel)", error: "页面加载超时")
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
                var req = URLRequest(url: url, timeoutInterval: 12)
                req.setValue(selectedUA, forHTTPHeaderField: "User-Agent")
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
        let delayNs = UInt64(options.waitMs) * 1_000_000
        Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard let self = self, !self.didFinishResuming else { return }
            if let evalCode = self.options.evalJS {
                self.runEvalJSThenSnapshot(evalCode)
            } else {
                self.extractSnapshot()
            }
        }
    }

    private func runEvalJSThenSnapshot(_ code: String) {
        guard let wv = webView, !didFinishResuming else { return }
        let asyncBody = """
        try {
            const __AsyncFn = Object.getPrototypeOf(async function(){}).constructor;
            let __res;
            try {
                __res = await (new __AsyncFn('return (' + code + '\\n);'))();
            } catch (__syntaxErr) {
                if (__syntaxErr instanceof SyntaxError) {
                    __res = await (new __AsyncFn(code))();
                } else {
                    throw __syntaxErr;
                }
            }
            if (__res === undefined) return 'undefined';
            if (__res === null) return 'null';
            if (typeof __res === 'object') {
                try { return JSON.stringify(__res, null, 2).slice(0, 20000); } catch (e) { return String(__res).slice(0, 20000); }
            }
            return String(__res).slice(0, 20000);
        } catch (e) {
            return 'ERROR: ' + (e && e.name ? e.name + ': ' + (e.message || '') : String(e));
        }
        """
        wv.callAsyncJavaScript(asyncBody, arguments: ["code": code], in: nil, in: .page) { [weak self] result in
            guard let self = self, !self.didFinishResuming else { return }
            switch result {
            case .success(let value):
                if let str = value as? String {
                    self.evalResultText = str
                } else {
                    self.evalResultText = String(describing: value)
                }
            case .failure(let error):
                self.evalResultText = "ERROR: \(error.localizedDescription)"
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                self?.extractSnapshot()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(output: "Error: 页面加载失败（\(sourceLabel)）：\(error.localizedDescription)", error: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(output: "Error: 无法访问页面（\(sourceLabel)）：\(error.localizedDescription)", error: error.localizedDescription)
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let arr = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return "\(arr)[0]"
    }

    private func extractSnapshot() {
        guard let wv = webView, !didFinishResuming else { return }
        let wantLinks = options.includeLinks ? "true" : "false"
        let wantHTML = options.includeHTML ? "true" : "false"
        let selectorExpr = options.selector.map { Self.jsonStringLiteral($0) } ?? "null"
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
            var htmlOut = '';
            var htmlTotal = 0;
            var htmlTruncatedHeadTail = false;
            if (\(wantHTML)) {
                var root = (document.body || document.documentElement).cloneNode(true);
                root.querySelectorAll('script,style,noscript').forEach(function(n) { n.remove(); });
                root.querySelectorAll('svg').forEach(function(n) { n.innerHTML = ''; });
                var rawHTML = (root.outerHTML || '').replace(/\\n{3,}/g, '\\n\\n').trim();
                htmlTotal = rawHTML.length;
                if (rawHTML.length > 12000) {
                    htmlTruncatedHeadTail = true;
                    htmlOut = rawHTML.slice(0, 6000) + '\\n\\n...（中间省略 ' + (rawHTML.length - 12000) + ' 字，底部结构已保留）...\\n\\n' + rawHTML.slice(-6000);
                } else {
                    htmlOut = rawHTML;
                }
            }
            var sel = \(selectorExpr);
            var selCount = -1;
            var selItems = [];
            var selError = '';
            if (sel) {
                try {
                    var matched = document.querySelectorAll(sel);
                    selCount = matched.length;
                    var budget = 10000;
                    for (var j = 0; j < Math.min(matched.length, 10); j++) {
                        var el = matched[j].cloneNode(true);
                        el.querySelectorAll('script,style,noscript').forEach(function(n) { n.remove(); });
                        el.querySelectorAll('svg').forEach(function(n) { n.innerHTML = ''; });
                        var snippet = (el.outerHTML || '').slice(0, 2500);
                        if (budget - snippet.length < 0 && selItems.length > 0) break;
                        selItems.push('[' + (j + 1) + '] ' + snippet);
                        budget -= snippet.length;
                    }
                } catch (e) {
                    selError = String(e);
                }
            }
            return JSON.stringify({
                title: title,
                url: url,
                text: text.slice(0, \(options.includeHTML || options.selector != nil ? 4000 : 12000)),
                textLength: text.length,
                links: links,
                html: htmlOut,
                htmlLength: htmlTotal,
                htmlHeadTail: htmlTruncatedHeadTail,
                selectorCount: selCount,
                selectorItems: selItems,
                selectorError: selError
            });
        })();
        """
        wv.evaluateJavaScript(js) { [weak self] value, error in
            guard let self = self, !self.didFinishResuming else { return }
            if let error = error {
                self.finish(output: "Error: 读取页面快照失败：\(error.localizedDescription)", error: error.localizedDescription)
                return
            }
            var parts: [String] = ["页面渲染检查完成（来源：\(self.sourceLabel) · UA: \(self.options.useDesktopUA ? "desktop" : "mobile")）"]
            if let jsonString = value as? String,
               let data = jsonString.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let title = (obj["title"] as? String) ?? ""
                let finalURL = (obj["url"] as? String) ?? ""
                let text = (obj["text"] as? String) ?? ""
                let textLen = (obj["textLength"] as? Int) ?? text.count
                let links = (obj["links"] as? [String]) ?? []
                let html = (obj["html"] as? String) ?? ""
                let htmlLen = (obj["htmlLength"] as? Int) ?? html.count
                let htmlHeadTail = (obj["htmlHeadTail"] as? Bool) ?? false
                let selCount = (obj["selectorCount"] as? Int) ?? -1
                let selItems = (obj["selectorItems"] as? [String]) ?? []
                let selError = (obj["selectorError"] as? String) ?? ""

                parts.append("标题：\(title.isEmpty ? "（无标题）" : title)\n地址：\(finalURL)")
                if let evalOut = self.evalResultText {
                    parts.append("eval_js 执行结果：\n\(evalOut)")
                }
                if !self.pageErrors.isEmpty {
                    parts.append("JS 运行时/控制台错误（\(self.pageErrors.count) 条）：\n" + self.pageErrors.joined(separator: "\n"))
                } else {
                    parts.append("JS 错误：无")
                }
                if !self.consoleLogs.isEmpty {
                    parts.append("Console 日志（\(self.consoleLogs.count) 条）：\n" + self.consoleLogs.joined(separator: "\n"))
                }
                if let sel = self.options.selector {
                    if !selError.isEmpty {
                        parts.append("CSS 选择器 `\(sel)` 查询出错：\(selError)")
                    } else if selCount == 0 {
                        parts.append("CSS 选择器 `\(sel)`：匹配 0 个元素")
                    } else {
                        let more = selCount > selItems.count ? "（仅展示前 \(selItems.count) 个）" : ""
                        parts.append("CSS 选择器 `\(sel)` 匹配 \(selCount) 个元素\(more)：\n" + selItems.joined(separator: "\n"))
                    }
                }
                if !html.isEmpty {
                    let truncatedHint = htmlHeadTail ? "\n…（精简 HTML 共 \(htmlLen) 字，已保留头部 6000 字 + 尾部 6000 字）" : ""
                    parts.append("精简 HTML：\n\(html)\(truncatedHint)")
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
            if self.options.includeScreenshot, let snapWebView = self.webView {
                let snapConfig = WKSnapshotConfiguration()
                snapConfig.snapshotWidth = 780
                snapConfig.afterScreenUpdates = true
                snapWebView.takeSnapshot(with: snapConfig) { [weak self] image, snapError in
                    guard let self = self, !self.didFinishResuming else { return }
                    var capturedImages: [MCPExtractedImage] = []
                    if let img = image, let jpeg = img.jpegData(compressionQuality: 0.72) {
                        capturedImages.append(MCPExtractedImage(
                            mimeType: "image/jpeg",
                            base64Data: jpeg.base64EncodedString()
                        ))
                        parts.append("页面截图：已截取视口预览图并附带回传。")
                    } else if let snapError = snapError {
                        parts.append("页面截图失败：\(snapError.localizedDescription)")
                    } else {
                        parts.append("页面截图失败：未生成图像。")
                    }
                    let combined = String(parts.joined(separator: "\n\n").prefix(self.maxOutputChars))
                    self.finish(output: combined, images: capturedImages, error: nil)
                }
                return
            }
            let combined = String(parts.joined(separator: "\n\n").prefix(self.maxOutputChars))
            self.finish(output: combined, error: nil)
        }
    }

    private func finish(output: String, images: [MCPExtractedImage] = [], error: String?) {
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
        cont?.resume(returning: RuntimeInspectionResult(output: output, images: images, error: error))
    }
}
