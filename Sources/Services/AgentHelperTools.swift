import Foundation

struct PendingUserPrompt: Identifiable, Equatable {
    let id: String
    let question: String
    let options: [String]
    let isSecret: Bool
    let allowCustomInput: Bool
    let placeholder: String
    let deadline: Date?

    init(
        id: String,
        question: String,
        options: [String],
        isSecret: Bool,
        allowCustomInput: Bool,
        placeholder: String,
        deadline: Date? = nil
    ) {
        self.id = id
        self.question = question
        self.options = options
        self.isSecret = isSecret
        self.allowCustomInput = allowCustomInput
        self.placeholder = placeholder
        self.deadline = deadline
    }
}

enum UserPromptTools {
    static let askUserName = "openmcp_ask_user"
    static let defaultTimeoutSeconds: TimeInterval = 15

    static let definition: [String: Any] = [
        "type": "function",
        "function": [
            "name": askUserName,
            "description": "仅在任务确实无法继续且没有安全合理默认方案时才调用（例如：不可逆破坏性操作需确认、缺少仅用户知道的 Token/密码/API 密钥、或核心需求存在无法推断的根本歧义）。常规技术选型、实现细节、可逆改动与偏好差异一律自行采取最稳妥方案直接推进，非必要不要咨询或打断用户。调用后若用户 15 秒内未回复会自动超时，届时请由你自行决定策略继续执行。",
            "parameters": [
                "type": "object",
                "properties": [
                    "question": [
                        "type": "string",
                        "description": "向用户提出的具体问题或需要填写的字段说明。"
                    ],
                    "options": [
                        "type": "array",
                        "description": "可选：快捷选项列表（建议 2-5 项），客户端会渲染为可点击按钮。",
                        "items": [
                            "type": "string"
                        ]
                    ],
                    "is_secret": [
                        "type": "boolean",
                        "description": "可选：是否为密码/Token/API 密钥等敏感信息。为 true 时使用密文输入并在历史记录中脱敏。"
                    ],
                    "allow_custom": [
                        "type": "boolean",
                        "description": "可选：提供快捷选项时是否允许用户自定义文字输入（默认 true）。"
                    ],
                    "placeholder": [
                        "type": "string",
                        "description": "可选：输入框占位提示文字。"
                    ]
                ],
                "required": ["question"]
            ]
        ]
    ]

    static func isAskUserTool(_ name: String) -> Bool {
        name == askUserName
    }

    static func readableName(_ rawName: String) -> String {
        rawName == askUserName ? "向用户确认/索取输入" : rawName
    }

    static func parsePrompt(from argumentsJSON: String) -> PendingUserPrompt? {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let question = ((obj["question"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return nil }
        let options = ((obj["options"] as? [String]) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let isSecret = (obj["is_secret"] as? Bool) ?? false
        let allowCustom = (obj["allow_custom"] as? Bool) ?? true
        let placeholder = ((obj["placeholder"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return PendingUserPrompt(
            id: UUID().uuidString,
            question: question,
            options: Array(options.prefix(8)),
            isSecret: isSecret,
            allowCustomInput: isSecret ? true : allowCustom,
            placeholder: placeholder.isEmpty ? (isSecret ? "输入敏感凭证..." : "输入你的答复...") : placeholder
        )
    }
}

enum SubtaskDelegationTools {
    static let delegateName = "openmcp_delegate_subtasks"
    static let maxSubtasks = 3
    static let maxAttachedCharsPerTask = 40_000

    struct SubtaskRequest {
        let title: String
        let prompt: String
        let workspacePaths: [String]
        let modelOverride: String?
    }

    static let definition: [String: Any] = [
        "type": "function",
        "function": [
            "name": delegateName,
            "description": "并发委派 1～3 个独立的只读子任务在全新干净上下文中并行执行（不污染主对话上下文与前缀缓存，适合同时分析多个大文件、对比多份文档或快速总结）。子任务只能读取指定的本地工作区文件并输出精简结论，不能修改文件或调用其他工具。",
            "parameters": [
                "type": "object",
                "properties": [
                    "tasks": [
                        "type": "array",
                        "description": "要并行执行的子任务列表（1～3 个）。",
                        "items": [
                            "type": "object",
                            "properties": [
                                "title": [
                                    "type": "string",
                                    "description": "简短子任务标题（用于标记返回结果）。"
                                ],
                                "prompt": [
                                    "type": "string",
                                    "description": "清晰独立的子任务指令（子任务看不到主对话历史，请写全背景与输出要求）。"
                                ],
                                "workspace_paths": [
                                    "type": "array",
                                    "description": "可选：附带给该子任务读取的本地工作区文件相对路径列表。",
                                    "items": [
                                        "type": "string"
                                    ]
                                ],
                                "model": [
                                    "type": "string",
                                    "description": "可选：指定已启用的更快模型名称（如 flash/mini）；不填或未启用时沿用当前模型。"
                                ]
                            ],
                            "required": ["title", "prompt"]
                        ]
                    ]
                ],
                "required": ["tasks"]
            ]
        ]
    ]

    static func isDelegateTool(_ name: String) -> Bool {
        name == delegateName
    }

    static func readableName(_ rawName: String) -> String {
        rawName == delegateName ? "并行子任务分析" : rawName
    }

    static func parseRequests(from argumentsJSON: String) -> [SubtaskRequest] {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTasks = obj["tasks"] as? [[String: Any]] else {
            return []
        }
        return rawTasks.prefix(maxSubtasks).compactMap { item in
            let title = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = ((item["prompt"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !prompt.isEmpty else { return nil }
            let paths = ((item["workspace_paths"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let model = ((item["model"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return SubtaskRequest(
                title: title,
                prompt: prompt,
                workspacePaths: Array(paths.prefix(6)),
                modelOverride: model.isEmpty ? nil : model
            )
        }
    }

    static func execute(
        argumentsJSON: String,
        settings: OpenAISettings,
        conversationId: String?
    ) async -> (output: String, error: String?) {
        let requests = parseRequests(from: argumentsJSON)
        guard !requests.isEmpty else {
            let msg = "tasks 参数为空或格式无效，请提供 1～3 个包含 title 和 prompt 的子任务。"
            return ("Error: \(msg)", msg)
        }

        // 先在 MainActor 上读取每个子任务需要的本地文件内容快照
        var preparedBodies: [(SubtaskRequest, String, [String])] = []
        for req in requests {
            var remainingBudget = maxAttachedCharsPerTask
            var sections: [String] = []
            var missingPaths: [String] = []
            for path in req.workspacePaths {
                let text = await MainActor.run {
                    LocalWorkspaceManager.shared.readRawText(relativePath: path, conversationId: conversationId)
                }
                guard let fileText = text else {
                    missingPaths.append(path)
                    continue
                }
                let sliced = fileText.count > remainingBudget
                    ? String(fileText.prefix(max(0, remainingBudget))) + "\n…（已按子任务预算截断）"
                    : fileText
                remainingBudget = max(0, remainingBudget - sliced.count)
                sections.append("--- 文件: \(path) ---\n\(sliced)")
                if remainingBudget == 0 {
                    break
                }
            }
            var userPrompt = req.prompt
            if !sections.isEmpty {
                userPrompt += "\n\n以下为附加的本地工作区文件内容：\n\n" + sections.joined(separator: "\n\n")
            }
            if !missingPaths.isEmpty {
                userPrompt += "\n\n（注意：以下文件未在当前工作区找到：\(missingPaths.joined(separator: ", "))）"
            }
            preparedBodies.append((req, userPrompt, missingPaths))
        }

        let results: [(Int, String, Bool)] = await withTaskGroup(of: (Int, String, Bool).self) { group in
            for (idx, entry) in preparedBodies.enumerated() {
                let (req, userPrompt, _) = entry
                group.addTask {
                    var subSettings = settings
                    if let override = req.modelOverride,
                       settings.enabledModels.contains(override) {
                        subSettings.modelName = override
                    }
                    let modelLabel = subSettings.modelName
                    let messages = [ChatMessage(role: .user, content: userPrompt)]
                    let systemNotice = "你是主助手委派的独立只读子任务助手。请直接基于给定内容给出准确、精简、结构化的中文结论，不要寒暄，不要臆测未提供的内容。"
                    do {
                        let (content, _, _) = try await OpenAIService.shared.streamChatCompletion(
                            settings: subSettings,
                            messages: messages,
                            tools: nil,
                            extraSystemNotice: systemNotice,
                            conversationId: conversationId,
                            turnPrompt: "子任务: \(String(req.title.prefix(32)))"
                        )
                        let text = (content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let body = text.isEmpty ? "（子任务未返回文本）" : text
                        return (idx, "### [子任务 \(idx + 1)] \(req.title)（模型：\(modelLabel)）\n\(body)", false)
                    } catch {
                        return (idx, "### [子任务 \(idx + 1)] \(req.title)（失败）\nError: \(error.localizedDescription)", true)
                    }
                }
            }

            var collected: [(Int, String, Bool)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }
        }

        let failedCount = results.filter(\.2).count
        let output = results.map(\.1).joined(separator: "\n\n---\n\n")
        if failedCount == results.count {
            return (output, "全部并行子任务执行失败")
        }
        return (output, nil)
    }
}
