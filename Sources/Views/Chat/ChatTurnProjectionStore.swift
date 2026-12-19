import Combine
import Foundation
import SwiftUI

struct AssistantTurnStep: Identifiable, Equatable {
    var id: String
    var content: String
    var reasoningContent: String
    var reasoningDurationSeconds: TimeInterval? = nil
    var toolCalls: [ToolCallItem]

    var trimmedContent: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedReasoning: String {
        reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmptyPlaceholder: Bool {
        trimmedContent.isEmpty && trimmedReasoning.isEmpty && toolCalls.isEmpty
    }
}

struct MessageDisplayTurn: Identifiable, Equatable {
    var id: String
    var role: MessageRole
    var primaryMessageId: String
    var content: String
    var reasoningContent: String
    var attachments: [ChatAttachment]
    var toolCalls: [ToolCallItem]
    var steps: [AssistantTurnStep]
    var taskPlanSteps: [TaskPlanStep] = []
    var createdAt: Date
    var underlyingMessageIds: [String]
    var totalDurationSeconds: TimeInterval? = nil

    var isCompletelyEmptyAssistantTurn: Bool {
        role == .assistant
            && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && toolCalls.isEmpty
            && taskPlanSteps.isEmpty
            && attachments.isEmpty
    }
}

@MainActor
final class ChatTurnProjectionStore: ObservableObject {
    @Published private(set) var turns: [MessageDisplayTurn]
    @Published private(set) var conversationTitle: String
    @Published private(set) var selectedProfileId: String?
    @Published private(set) var selectedModelName: String?
    @Published private(set) var customSystemPrompt: String?
    @Published private(set) var rawMessageCount: Int
    @Published private(set) var compactionCheckpoint: CompactionCheckpoint?
    private(set) var turnsRevision: Int = 0

    private struct QuickStamp: Equatable {
        let messageCount: Int
        let firstMessageId: String?
        let lastMessageId: String?
        let checkpointId: String?
        let checkpointThroughMessageId: String?
        let checkpointCount: Int
        let contentChecksum: UInt64

        init(_ conversation: Conversation) {
            self.messageCount = conversation.messages.count
            self.firstMessageId = conversation.messages.first?.id
            self.lastMessageId = conversation.messages.last?.id
            self.checkpointId = conversation.compactionCheckpoint?.id
            self.checkpointThroughMessageId = conversation.compactionCheckpoint?.compactedThroughMessageId
            self.checkpointCount = conversation.compactionCheckpoint?.compactedMessageCount ?? 0

            var hash: UInt64 = 14695981039346656037
            func mix(_ value: UInt64) {
                hash ^= value
                hash &*= 1099511628211
            }

            for msg in conversation.messages {
                mix(UInt64(bitPattern: Int64(msg.id.hashValue)))
                mix(UInt64(msg.content.utf8.count))
                if let lastByte = msg.content.utf8.last {
                    mix(UInt64(lastByte))
                }
                mix(UInt64(msg.reasoningContent?.utf8.count ?? 0))
                if let rDuration = msg.reasoningDuration {
                    mix(UInt64(max(0, Int(round(rDuration * 10)))))
                } else {
                    mix(UInt64.max - 1)
                }
                mix(UInt64(msg.attachments?.count ?? 0))
                if let duration = msg.generationDuration {
                    mix(UInt64(max(0, Int(round(duration * 10)))))
                } else {
                    mix(UInt64.max)
                }
                if let calls = msg.toolCalls {
                    mix(UInt64(calls.count))
                    for c in calls {
                        mix(c.isExecuting ? 1 : 0)
                        mix(UInt64(c.arguments.utf8.count))
                        mix(UInt64(c.result?.utf8.count ?? 0))
                        mix(c.error != nil ? 2 : 0)
                        if let d = c.durationSeconds {
                            mix(UInt64(max(0, Int(round(d * 10)))))
                        } else {
                            mix(UInt64.max)
                        }
                    }
                }
            }
            self.contentChecksum = hash
        }
    }

    private struct CachedEntry {
        let stamp: QuickStamp
        let turns: [MessageDisplayTurn]
    }

    private static var projectionCache: [String: CachedEntry] = [:]

    private let conversationId: String
    private var lastStamp: QuickStamp?
    private var conversationsCancellable: AnyCancellable?

    init(conversationId: String) {
        self.conversationId = conversationId
        let initialConv = DataStorage.shared.conversations.first(where: { $0.id == conversationId })
        self.conversationTitle = initialConv?.title ?? "对话"
        self.selectedProfileId = initialConv?.selectedProfileId
        self.selectedModelName = initialConv?.selectedModelName
        self.customSystemPrompt = initialConv?.customSystemPrompt
        self.rawMessageCount = initialConv?.messages.count ?? 0
        self.compactionCheckpoint = initialConv?.compactionCheckpoint

        if let initialConv {
            let stamp = QuickStamp(initialConv)
            self.lastStamp = stamp
            if let cached = Self.projectionCache[conversationId], cached.stamp == stamp {
                self.turns = cached.turns
            } else {
                let projected = Self.project(initialConv.messages)
                self.turns = projected
                Self.storeCache(conversationId: conversationId, stamp: stamp, turns: projected)
            }
        } else {
            self.turns = []
        }

        conversationsCancellable = DataStorage.shared.$conversations
            .dropFirst()
            .sink { [weak self] conversations in
                let applyUpdate = { [weak self] in
                    guard let self else { return }
                    self.ingest(conversations)
                }
                if Thread.isMainThread {
                    applyUpdate()
                } else {
                    DispatchQueue.main.async(execute: applyUpdate)
                }
            }
    }

    private static func storeCache(conversationId: String, stamp: QuickStamp, turns: [MessageDisplayTurn]) {
        if projectionCache.count > 24 && projectionCache[conversationId] == nil {
            projectionCache.removeAll(keepingCapacity: true)
        }
        projectionCache[conversationId] = CachedEntry(stamp: stamp, turns: turns)
    }

    static func cachedOrProjectedTurns(for conversationId: String) -> [MessageDisplayTurn] {
        guard let conv = DataStorage.shared.conversations.first(where: { $0.id == conversationId }) else {
            return []
        }
        let stamp = QuickStamp(conv)
        if let cached = projectionCache[conversationId], cached.stamp == stamp {
            return cached.turns
        }
        let projected = project(conv.messages)
        storeCache(conversationId: conversationId, stamp: stamp, turns: projected)
        return projected
    }

    private func ingest(_ conversations: [Conversation]) {
        guard let conv = conversations.first(where: { $0.id == conversationId }) else {
            Self.projectionCache.removeValue(forKey: conversationId)
            if !turns.isEmpty || rawMessageCount != 0 || compactionCheckpoint != nil || customSystemPrompt != nil {
                lastStamp = nil
                rawMessageCount = 0
                compactionCheckpoint = nil
                customSystemPrompt = nil
                turns = []
                turnsRevision &+= 1
            }
            return
        }

        let stamp = QuickStamp(conv)
        let messagesChanged = (stamp != lastStamp)
        let metadataChanged = conversationTitle != conv.title
            || selectedProfileId != conv.selectedProfileId
            || selectedModelName != conv.selectedModelName
            || customSystemPrompt != conv.customSystemPrompt
            || rawMessageCount != conv.messages.count
            || compactionCheckpoint != conv.compactionCheckpoint
        guard messagesChanged || metadataChanged else { return }

        let projectedTurns: [MessageDisplayTurn]?
        if messagesChanged {
            lastStamp = stamp
            if let cached = Self.projectionCache[conversationId], cached.stamp == stamp {
                projectedTurns = cached.turns
            } else {
                let computed = Self.project(conv.messages)
                Self.storeCache(conversationId: conversationId, stamp: stamp, turns: computed)
                projectedTurns = computed
            }
        } else {
            projectedTurns = nil
        }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if conversationTitle != conv.title {
                conversationTitle = conv.title
            }
            if selectedProfileId != conv.selectedProfileId {
                selectedProfileId = conv.selectedProfileId
            }
            if selectedModelName != conv.selectedModelName {
                selectedModelName = conv.selectedModelName
            }
            if customSystemPrompt != conv.customSystemPrompt {
                customSystemPrompt = conv.customSystemPrompt
            }
            if rawMessageCount != conv.messages.count {
                rawMessageCount = conv.messages.count
            }
            if compactionCheckpoint != conv.compactionCheckpoint {
                compactionCheckpoint = conv.compactionCheckpoint
            }
            if let projectedTurns, turns != projectedTurns {
                turns = projectedTurns
                turnsRevision &+= 1
            }
        }
    }

    private static func makeDisplayToolCall(_ call: ToolCallItem) -> ToolCallItem {
        let trimmedArgs: String
        if let end = call.arguments.index(call.arguments.startIndex, offsetBy: 1205, limitedBy: call.arguments.endIndex),
           end < call.arguments.endIndex {
            trimmedArgs = String(call.arguments[..<end])
        } else {
            trimmedArgs = call.arguments
        }
        return ToolCallItem(
            id: call.id,
            name: call.name,
            arguments: trimmedArgs,
            result: nil,
            isExecuting: call.isExecuting,
            error: call.error,
            durationSeconds: call.durationSeconds,
            extraContentJSON: nil,
            thoughtSignature: nil
        )
    }

    static func project(_ messages: [ChatMessage]) -> [MessageDisplayTurn] {
        var turns: [MessageDisplayTurn] = []
        turns.reserveCapacity(messages.count)

        for message in messages {
            switch message.role {
            case .user:
                // 若遇到新的用户消息前残留了历史空占位 assistant turn，先清理掉避免空卡片
                if let lastIdx = turns.indices.last, turns[lastIdx].isCompletelyEmptyAssistantTurn {
                    turns.removeLast()
                }
                turns.append(
                    MessageDisplayTurn(
                        id: message.id,
                        role: .user,
                        primaryMessageId: message.id,
                        content: message.content,
                        reasoningContent: "",
                        attachments: message.attachments ?? [],
                        toolCalls: [],
                        steps: [],
                        createdAt: message.createdAt,
                        underlyingMessageIds: [message.id]
                    )
                )

            case .assistant:
                let rawCalls = message.toolCalls ?? []
                let displayToolCalls = rawCalls.map(Self.makeDisplayToolCall)
                var latestPlanSteps: [TaskPlanStep] = []
                for rawCall in rawCalls where TaskPlanTools.isTaskPlanTool(rawCall.name) {
                    if let parsed = TaskPlanTools.parseSteps(from: rawCall.arguments) {
                        latestPlanSteps = parsed
                    }
                }
                let newStep = AssistantTurnStep(
                    id: message.id,
                    content: message.content,
                    reasoningContent: message.reasoningContent ?? "",
                    reasoningDurationSeconds: message.reasoningDuration,
                    toolCalls: displayToolCalls
                )

                if let lastIndex = turns.indices.last, turns[lastIndex].role == .assistant {
                    if !displayToolCalls.isEmpty {
                        turns[lastIndex].toolCalls.append(contentsOf: displayToolCalls)
                    }
                    if !latestPlanSteps.isEmpty {
                        turns[lastIndex].taskPlanSteps = latestPlanSteps
                    }
                    let trimmedReasoning = newStep.trimmedReasoning
                    if !trimmedReasoning.isEmpty {
                        if turns[lastIndex].reasoningContent.isEmpty {
                            turns[lastIndex].reasoningContent = trimmedReasoning
                        } else {
                            turns[lastIndex].reasoningContent += "\n\n" + trimmedReasoning
                        }
                    }
                    let trimmedContent = newStep.trimmedContent
                    if !trimmedContent.isEmpty {
                        if turns[lastIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            turns[lastIndex].content = message.content
                        } else {
                            turns[lastIndex].content += "\n\n" + message.content
                        }
                        turns[lastIndex].primaryMessageId = message.id
                    }
                    turns[lastIndex].steps.append(newStep)
                    turns[lastIndex].underlyingMessageIds.append(message.id)
                    if let duration = message.generationDuration {
                        turns[lastIndex].totalDurationSeconds = duration
                    }
                } else {
                    turns.append(
                        MessageDisplayTurn(
                            id: message.id,
                            role: .assistant,
                            primaryMessageId: message.id,
                            content: message.content,
                            reasoningContent: message.reasoningContent ?? "",
                            attachments: message.attachments ?? [],
                            toolCalls: displayToolCalls,
                            steps: [newStep],
                            taskPlanSteps: latestPlanSteps,
                            createdAt: message.createdAt,
                            underlyingMessageIds: [message.id],
                            totalDurationSeconds: message.generationDuration
                        )
                    )
                }

            case .tool:
                if let lastIndex = turns.indices.last, turns[lastIndex].role == .assistant {
                    turns[lastIndex].underlyingMessageIds.append(message.id)
                }

            case .system:
                break
            }
        }

        return turns
    }
}
