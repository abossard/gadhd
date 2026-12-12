import Foundation

enum AgentToolCatalog {
    static let tools: [AgentToolDefinition] = [
        tool(
            "gadhd_list_items",
            scope: .read,
            description: "Lists matching work items, members, counts, and metadata.",
            properties: [
                "query": schema("string"),
                "state": schema("string", values: AgentItemStateFilter.allCases.map(\.rawValue)),
                "source": schema("string", values: AgentItemSourceFilter.allCases.map(\.rawValue)),
                "tag": schema("string"),
                "folder": schema("string"),
                "limit": .object([
                    "type": .string("integer"),
                    "minimum": .integer(1),
                    "maximum": .integer(100)
                ])
            ]
        ),
        tool(
            "gadhd_get_item",
            scope: .read,
            description: "Gets one item, its members, active time, and recent agent events.",
            properties: ["id": schema("string")],
            required: ["id"]
        ),
        tool(
            "gadhd_read_counts",
            scope: .read,
            description: "Reads all-time counts for one item or for all items.",
            properties: ["id": schema("string")]
        ),
        tool(
            "gadhd_record_work",
            scope: .work,
            description: "Records agent work for one item.",
            properties: metadataProperties.merging([
                "itemId": schema("string"),
                "idempotencyKey": schema("string")
            ]) { _, latest in latest },
            required: ["itemId", "idempotencyKey", "summary"]
        ),
        tool(
            "gadhd_attach_metadata",
            scope: .meta,
            description: "Adds metadata to one item without a work record.",
            properties: metadataProperties.merging([
                "itemId": schema("string"),
                "idempotencyKey": schema("string")
            ]) { _, latest in latest },
            required: ["itemId", "idempotencyKey"]
        ),
        itemWrite(
            "gadhd_act",
            scope: .lifecycle,
            description: "Starts work on one item."
        ),
        itemWrite(
            "gadhd_un_act",
            scope: .lifecycle,
            description: "Stops active work on one item."
        ),
        itemWrite(
            "gadhd_defer",
            scope: .lifecycle,
            description: "Defers one item with the app schedule."
        ),
        itemWrite(
            "gadhd_forget",
            scope: .lifecycle,
            description: "Moves one item to the Forgotten archive."
        ),
        itemWrite(
            "gadhd_unforget",
            scope: .lifecycle,
            description: "Returns one forgotten item to the queue."
        ),
        itemWrite(
            "gadhd_done",
            scope: .lifecycle,
            description: "Marks one item as done."
        ),
        itemWrite(
            "gadhd_reopen",
            scope: .lifecycle,
            description: "Reopens one done item."
        ),
        itemWrite(
            "gadhd_pin",
            scope: .lifecycle,
            description: "Pins one item in Right Now."
        ),
        itemWrite(
            "gadhd_unpin",
            scope: .lifecycle,
            description: "Removes one item from Right Now."
        ),
        tool(
            "gadhd_merge",
            scope: .merge,
            description: "Merges one lower item into one lead item.",
            properties: [
                "itemId": schema("string"),
                "leadId": schema("string"),
                "idempotencyKey": schema("string")
            ],
            required: ["itemId", "leadId", "idempotencyKey"]
        ),
        itemWrite(
            "gadhd_release",
            scope: .merge,
            description: "Releases one item from its lead."
        ),
        itemWrite(
            "gadhd_make_lead",
            scope: .merge,
            description: "Makes one member the lead of its group."
        ),
        keyWrite(
            "gadhd_undo",
            scope: .undo,
            description: "Undoes the last app or agent action."
        ),
        keyWrite(
            "gadhd_redo",
            scope: .undo,
            description: "Redoes the last undone action."
        )
    ]

    static func visibleTools(for grant: AgentGrant) -> [AgentToolDefinition] {
        guard !grant.isRevoked else { return [] }
        return tools.filter { grant.scopes.contains($0.scope) }
    }

    static func tools(for grant: AgentGrant) -> [AgentToolDefinition] {
        visibleTools(for: grant)
    }

    static func decode(
        toolName: String,
        arguments: [String: JSONValue]
    ) throws -> AgentOperation {
        try decode(toolName: toolName, arguments: .object(arguments))
    }

    static func decode(
        toolName: String,
        arguments: JSONValue
    ) throws -> AgentOperation {
        guard let tool = tools.first(where: { $0.name == toolName }) else {
            throw AgentOperationError.invalidArgument("Unknown tool '\(toolName)'.")
        }
        guard case .object(let values) = arguments else {
            throw AgentOperationError.invalidArgument("Tool arguments must be an object.")
        }
        if case .object(let schema) = tool.inputSchema,
           case .object(let properties)? = schema["properties"],
           let unexpected = values.keys.first(where: { properties[$0] == nil }) {
            throw AgentOperationError.invalidArgument(
                "Argument '\(unexpected)' is not allowed for \(toolName)."
            )
        }

        switch toolName {
        case "gadhd_list_items":
            let state = try optionalEnum(
                values,
                "state",
                default: .all,
                as: AgentItemStateFilter.self
            )
            let source = try optionalEnum(
                values,
                "source",
                default: .all,
                as: AgentItemSourceFilter.self
            )
            let limit = try optionalInteger(values, "limit", default: 50)
            guard (1...100).contains(limit) else {
                throw AgentOperationError.invalidArgument("The limit must be from 1 to 100.")
            }
            return .listItems(
                query: try optionalString(values, "query"),
                state: state,
                source: source,
                tag: try optionalString(values, "tag"),
                folder: try optionalString(values, "folder"),
                limit: limit
            )
        case "gadhd_get_item":
            return .getItem(id: try requiredString(values, "id"))
        case "gadhd_read_counts":
            return .readCounts(id: try optionalString(values, "id"))
        case "gadhd_record_work":
            return .recordWork(
                itemId: try requiredString(values, "itemId"),
                key: try requiredString(values, "idempotencyKey"),
                bundle: try metadataBundle(values, requiresSummary: true)
            )
        case "gadhd_attach_metadata":
            return .attachMetadata(
                itemId: try requiredString(values, "itemId"),
                key: try requiredString(values, "idempotencyKey"),
                bundle: try metadataBundle(values, requiresSummary: false)
            )
        case "gadhd_act":
            return .act(itemId: try itemID(values), key: try key(values))
        case "gadhd_un_act":
            return .unAct(itemId: try itemID(values), key: try key(values))
        case "gadhd_defer":
            return .defer(itemId: try itemID(values), key: try key(values))
        case "gadhd_forget":
            return .forget(itemId: try itemID(values), key: try key(values))
        case "gadhd_unforget":
            return .unforget(itemId: try itemID(values), key: try key(values))
        case "gadhd_done":
            return .done(itemId: try itemID(values), key: try key(values))
        case "gadhd_reopen":
            return .reopen(itemId: try itemID(values), key: try key(values))
        case "gadhd_pin":
            return .pin(itemId: try itemID(values), key: try key(values))
        case "gadhd_unpin":
            return .unpin(itemId: try itemID(values), key: try key(values))
        case "gadhd_merge":
            return .merge(
                itemId: try itemID(values),
                leadId: try requiredString(values, "leadId"),
                key: try key(values)
            )
        case "gadhd_release":
            return .release(itemId: try itemID(values), key: try key(values))
        case "gadhd_make_lead":
            return .makeLead(itemId: try itemID(values), key: try key(values))
        case "gadhd_undo":
            return .undo(key: try key(values))
        case "gadhd_redo":
            return .redo(key: try key(values))
        default:
            throw AgentOperationError.invalidArgument("Unknown tool '\(toolName)'.")
        }
    }

    private static var metadataProperties: [String: JSONValue] {
        [
            "sessionId": schema("string"),
            "summary": schema("string"),
            "folder": schema("string"),
            "tags": .object([
                "type": .string("array"),
                "items": schema("string")
            ]),
            "tokens": .object([
                "type": .string("object"),
                "additionalProperties": schema("integer")
            ]),
            "fields": .object([
                "type": .string("object"),
                "additionalProperties": schema("string")
            ])
        ]
    }

    private static func itemWrite(
        _ name: String,
        scope: AgentScope,
        description: String
    ) -> AgentToolDefinition {
        tool(
            name,
            scope: scope,
            description: description,
            properties: [
                "itemId": schema("string"),
                "idempotencyKey": schema("string")
            ],
            required: ["itemId", "idempotencyKey"]
        )
    }

    private static func keyWrite(
        _ name: String,
        scope: AgentScope,
        description: String
    ) -> AgentToolDefinition {
        tool(
            name,
            scope: scope,
            description: description,
            properties: ["idempotencyKey": schema("string")],
            required: ["idempotencyKey"]
        )
    }

    private static func tool(
        _ name: String,
        scope: AgentScope,
        description: String,
        properties: [String: JSONValue],
        required: [String] = []
    ) -> AgentToolDefinition {
        let readOnly = scope == .read
        return AgentToolDefinition(
            name: name,
            scope: scope,
            description: description,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)),
                "additionalProperties": .bool(false)
            ]),
            annotations: AgentToolAnnotations(
                readOnlyHint: readOnly,
                destructiveHint: false,
                idempotentHint: !readOnly,
                openWorldHint: false
            )
        )
    }

    private static func schema(
        _ type: String,
        values: [String]? = nil
    ) -> JSONValue {
        var value: [String: JSONValue] = ["type": .string(type)]
        if let values {
            value["enum"] = .array(values.map(JSONValue.string))
        }
        return .object(value)
    }

    private static func metadataBundle(
        _ values: [String: JSONValue],
        requiresSummary: Bool
    ) throws -> ItemMetadataBundle {
        let summary = requiresSummary
            ? try requiredString(values, "summary")
            : try optionalString(values, "summary")
        return ItemMetadataBundle(
            sessionId: try optionalString(values, "sessionId"),
            tags: try optionalStringArray(values, "tags"),
            folder: try optionalString(values, "folder"),
            tokens: try optionalStringIntegerMap(values, "tokens"),
            fields: try optionalStringMap(values, "fields"),
            summary: summary
        )
    }

    private static func itemID(_ values: [String: JSONValue]) throws -> String {
        try requiredString(values, "itemId")
    }

    private static func key(_ values: [String: JSONValue]) throws -> String {
        try requiredString(values, "idempotencyKey")
    }

    private static func requiredString(
        _ values: [String: JSONValue],
        _ name: String
    ) throws -> String {
        guard let value = try optionalString(values, name),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be a non-empty string.")
        }
        return value
    }

    private static func optionalString(
        _ values: [String: JSONValue],
        _ name: String
    ) throws -> String? {
        guard let value = values[name] else { return nil }
        guard case .string(let string) = value else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be a string.")
        }
        return string
    }

    private static func optionalInteger(
        _ values: [String: JSONValue],
        _ name: String,
        default defaultValue: Int
    ) throws -> Int {
        guard let value = values[name] else { return defaultValue }
        guard case .integer(let integer) = value else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be an integer.")
        }
        return integer
    }

    private static func optionalEnum<Value: RawRepresentable>(
        _ values: [String: JSONValue],
        _ name: String,
        default defaultValue: Value,
        as: Value.Type
    ) throws -> Value where Value.RawValue == String {
        guard let raw = try optionalString(values, name) else {
            return defaultValue
        }
        guard let value = Value(rawValue: raw) else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' has an unknown value.")
        }
        return value
    }

    private static func optionalStringArray(
        _ values: [String: JSONValue],
        _ name: String
    ) throws -> [String] {
        guard let value = values[name] else { return [] }
        guard case .array(let items) = value else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be an array.")
        }
        return try items.map { item in
            guard case .string(let string) = item else {
                throw AgentOperationError.invalidArgument("Argument '\(name)' must contain only strings.")
            }
            return string
        }
    }

    private static func optionalStringIntegerMap(
        _ values: [String: JSONValue],
        _ name: String
    ) throws -> [String: Int] {
        guard let value = values[name] else { return [:] }
        guard case .object(let items) = value else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be an object.")
        }
        return try items.reduce(into: [String: Int]()) { result, entry in
            guard case .integer(let integer) = entry.value else {
                throw AgentOperationError.invalidArgument("Argument '\(name)' must contain integers.")
            }
            result[entry.key] = integer
        }
    }

    private static func optionalStringMap(
        _ values: [String: JSONValue],
        _ name: String
    ) throws -> [String: String] {
        guard let value = values[name] else { return [:] }
        guard case .object(let items) = value else {
            throw AgentOperationError.invalidArgument("Argument '\(name)' must be an object.")
        }
        return try items.reduce(into: [String: String]()) { result, entry in
            guard case .string(let string) = entry.value else {
                throw AgentOperationError.invalidArgument("Argument '\(name)' must contain strings.")
            }
            result[entry.key] = string
        }
    }
}
