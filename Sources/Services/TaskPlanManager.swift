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
            "description": "仅在调研或分析清楚、已经明确需要 3 个及以上清晰步骤的复杂任务计划后，才调用此工具向用户展示并持续更新进度（每次传入全量有序步骤列表，当前正在执行的一步设为 in_progress；推进时将完成项设为 completed、下一项设为 in_progress；全部完成后全部设为 completed）。1～2 步简单操作、纯问答，以及尚在摸索了解情况、还无法准确列出具体步骤的探索阶段不要调用，也不要为凑数而提前编造步骤。",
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
    仅当任务需要 3 步及以上、且你已经明确后续具体执行步骤时，才调用 task_update_steps 列出有序清单并随进度更新（进行中设为 in_progress，已完成设为 completed）；尚在了解上下文的探索阶段、纯问答或 1～2 步简单请求无需调用，也不要提前硬编空泛步骤。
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
