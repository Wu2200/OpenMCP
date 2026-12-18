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
            "description": "当任务需要 3 个及以上步骤（例如多工具项目/仓库分析、多轮检索、多步骤修改与验证）时，在开始执行（可与首个工具调用并行）时调用此工具列出 3～6 个清晰步骤，并随进度持续更新（每次传入全量有序列表：当前步骤设为 in_progress，已完成设为 completed，全部完成后全部设为 completed）。纯问答或 1～2 步简单操作无需调用。",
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
    面对需要 3 步及以上的任务（如分析项目/仓库、多工具联动调研、分阶段排查或修改）时，请在开始执行时（与首批工具调用同步）主动调用 task_update_steps 列出 3～6 步简洁有序清单，将当前步骤设为 in_progress，每推进完一步及时更新状态，并在最终回复前将全部步骤标记为 completed；纯问答或 1～2 步简单操作无需调用。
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
