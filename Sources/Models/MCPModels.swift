import Foundation

struct MCPHeaderItem: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var key: String
    var value: String
}

struct MCPServer: Identifiable, Codable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var url: String
    var token: String = ""
    var customHeaders: [MCPHeaderItem] = []
    var isEnabled: Bool = true
    var tools: [MCPTool] = []
    var resources: [MCPResource] = []
    var prompts: [MCPPrompt] = []
    var lastChecked: Date?
    var statusMessage: String = ""

    init(
        id: String = UUID().uuidString,
        name: String,
        url: String,
        token: String = "",
        customHeaders: [MCPHeaderItem] = [],
        isEnabled: Bool = true,
        tools: [MCPTool] = [],
        resources: [MCPResource] = [],
        prompts: [MCPPrompt] = [],
        lastChecked: Date? = nil,
        statusMessage: String = ""
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.token = token
        self.customHeaders = customHeaders
        self.isEnabled = isEnabled
        self.tools = tools
        self.resources = resources
        self.prompts = prompts
        self.lastChecked = lastChecked
        self.statusMessage = statusMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.url = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
        self.token = try container.decodeIfPresent(String.self, forKey: .token) ?? ""
        self.customHeaders = try container.decodeIfPresent([MCPHeaderItem].self, forKey: .customHeaders) ?? []
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.tools = try container.decodeIfPresent([MCPTool].self, forKey: .tools) ?? []
        self.resources = try container.decodeIfPresent([MCPResource].self, forKey: .resources) ?? []
        self.prompts = try container.decodeIfPresent([MCPPrompt].self, forKey: .prompts) ?? []
        self.lastChecked = try container.decodeIfPresent(Date.self, forKey: .lastChecked)
        self.statusMessage = try container.decodeIfPresent(String.self, forKey: .statusMessage) ?? ""
    }
}

struct MCPTool: Identifiable, Codable, Equatable, Hashable {
    var id: String { name }
    var name: String
    var rawName: String
    var description: String
    var inputSchemaJSON: String = "{}"
    var isEnabled: Bool = true
}

struct MCPResource: Identifiable, Codable, Equatable, Hashable {
    var id: String { uri }
    var uri: String
    var name: String
    var description: String? = nil
    var mimeType: String? = nil
}

struct MCPPromptArgument: Identifiable, Codable, Equatable, Hashable {
    var id: String { name }
    var name: String
    var description: String? = nil
    var required: Bool = false
}

struct MCPPrompt: Identifiable, Codable, Equatable, Hashable {
    var id: String { name }
    var name: String
    var description: String? = nil
    var arguments: [MCPPromptArgument] = []
}
