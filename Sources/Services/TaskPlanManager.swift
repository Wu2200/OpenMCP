import Foundation

enum TaskPlanStepStatus: String, Codable, Equatable, Hashable {
    case pending
    case inProgress = "in_progress"
    case completed
    case failed
    case skipped

    init(rawStatus: String) {
        switch rawStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "in_progress", "inprogress", "running", "active":
            self = .inProgress
        case "completed", "done", "finished", "success":
            self = .completed
        case "failed", "error":
            self = .failed
        case "skipped", "skip":
            self = .skipped
        default:
            self = .pending
        }
    }

    var isFinished: Bool {
        self == .completed || self == .skipped
    }
}

struct TaskPlanStep: Identifiable, Equatable, Hashable {
    let id: Int
    let title: String
    let status: TaskPlanStepStatus
}

enum TaskPlanTools {
    static let updateStepsName = "task_update_steps"

    static let definition: [String: Any] = [
        "type": "function",
        "function": [
            "name": updateStepsName,
            "description": "向用户展示或更新当前任务的结构化步骤清单与执行进度。遇到需要 3 步及以上的复杂请求（如多文件修改、调研+实现+验证、多工具协同）时，在开始前先调用一次列出完整有序步骤（第 1 步设为 in_progress）；每完成一步后调用更新进度（前一步 completed，下一步 in_progress）；全部完成后把所有步骤更新为 completed。简单 1-2 步问答不要调用。",
            "parameters": [
                "type": "object",
                "properties": [
                    "steps": [
                        "type": "array",
                        "description": "完整的有序任务步骤清单（每次传入全量列表，通常 3-10 项）",
                        "items": [
                            "type": "object",
                            "properties": [
                                "title": [
                                    "type": "string",
                                    "description": "简短动词开头的步骤标题（不超过 20 字）"
                                ],
                                "status": [
                                    "type": "string",
                                    "enum": ["pending", "in_progress", "completed", "failed", "skipped"],
                                    "description": "步骤当前状态"
                                ]
                            ],
                            "required": ["title", "status"]
                        ]
                    ]
                ],
                "required": ["steps"]
            ]
        ]
    ]

    static let systemNotice: String = """
    [任务进度清单规范]
    处理包含 3 个及以上步骤的复杂任务时，请先调用 task_update_steps 明确列出完整有序步骤清单（首步设为 in_progress），每推进到下一步及时更新状态，所有工作完成后将步骤全部更新为 completed，让用户清楚知道当前进度与预计何时结束；普通闲聊或 1-2 步简单问答无需调用。
    """

    static func isTaskPlanTool(_ name: String) -> Bool {
        name == updateStepsName
    }

    static func readableName(_ rawName: String) -> String {
        switch rawName {
        case updateStepsName: return "任务进度清单"
        default: return rawName
        }
    }

    static func parseSteps(from argumentsJSON: String) -> [TaskPlanStep]? {
        guard let data = argumentsJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawSteps = dict["steps"] as? [[String: Any]] else {
            return nil
        }

        var parsed: [TaskPlanStep] = []
        parsed.reserveCapacity(rawSteps.count)
        for (idx, item) in rawSteps.enumerated() {
            let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let rawStatus = (item["status"] as? String) ?? "pending"
            parsed.append(
                TaskPlanStep(
                    id: idx,
                    title: title,
                    status: TaskPlanStepStatus(rawStatus: rawStatus)
                )
            )
        }
        return parsed.isEmpty ? nil : parsed
    }

    static func summaryText(for steps: [TaskPlanStep]) -> String {
        guard !steps.isEmpty else { return "暂无任务" }
        let completedCount = steps.filter { $0.status.isFinished }.count
        if let activeIdx = steps.firstIndex(where: { $0.status == .inProgress }) {
            return "任务 \(activeIdx + 1)/\(steps.count) · \(steps[activeIdx].title)"
        }
        if completedCount == steps.count {
            return "任务 \(steps.count)/\(steps.count) · 全部已完成"
        }
        if let failedIdx = steps.firstIndex(where: { $0.status == .failed }) {
            return "任务 \(completedCount)/\(steps.count) · \(failedIdx + 1) 失败"
        }
        if let nextIdx = steps.firstIndex(where: { $0.status == .pending }) {
            return "任务 \(completedCount)/\(steps.count) · \(steps[nextIdx].title)"
        }
        return "任务 \(completedCount)/\(steps.count)"
    }

    static func execute(argumentsJSON: String) -> (output: String, error: String?) {
        guard let steps = parseSteps(from: argumentsJSON) else {
            let msg = "steps 参数无效或为空，请传入非空的 {title, status} 步骤数组。"
            return ("Error: \(msg)", msg)
        }
        let completedCount = steps.filter { $0.status.isFinished }.count
        if let active = steps.first(where: { $0.status == .inProgress }) {
            return ("已更新任务清单（\(completedCount)/\(steps.count) 已完成，当前进行中：\(active.title)）。", nil)
        }
        return ("已更新任务清单（\(completedCount)/\(steps.count) 已完成）。", nil)
    }
}
