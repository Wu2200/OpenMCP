import Foundation

struct CompactionCheckpoint: Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var compactedThroughMessageId: String
    var compactedMessageCount: Int
    var summaryContent: String
    var createdAt: Date = Date()
}

struct Conversation: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var messages: [ChatMessage]
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var selectedProfileId: String? = nil
    var selectedModelName: String? = nil
    var isWebSearchEnabled: Bool = false
    var isPinned: Bool = false
    var customSystemPrompt: String? = nil
    var compactionCheckpoint: CompactionCheckpoint? = nil

    var effectiveModelMessages: [ChatMessage] {
        ContextPruner.effectiveMessages(from: messages, checkpoint: compactionCheckpoint)
    }

    init(
        id: String = UUID().uuidString,
        title: String,
        messages: [ChatMessage],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        selectedProfileId: String? = nil,
        selectedModelName: String? = nil,
        isWebSearchEnabled: Bool = false,
        isPinned: Bool = false,
        customSystemPrompt: String? = nil,
        compactionCheckpoint: CompactionCheckpoint? = nil
    ) {
        self.id = id
        self.title = title
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.selectedProfileId = selectedProfileId
        self.selectedModelName = selectedModelName
        self.isWebSearchEnabled = isWebSearchEnabled
        self.isPinned = isPinned
        self.customSystemPrompt = customSystemPrompt
        self.compactionCheckpoint = compactionCheckpoint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "新对话"
        self.messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.selectedProfileId = try container.decodeIfPresent(String.self, forKey: .selectedProfileId)
        self.selectedModelName = try container.decodeIfPresent(String.self, forKey: .selectedModelName)
        self.isWebSearchEnabled = try container.decodeIfPresent(Bool.self, forKey: .isWebSearchEnabled) ?? false
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.customSystemPrompt = try container.decodeIfPresent(String.self, forKey: .customSystemPrompt)
        self.compactionCheckpoint = try container.decodeIfPresent(CompactionCheckpoint.self, forKey: .compactionCheckpoint)
    }
}
