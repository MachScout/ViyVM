import MCP

/// Small builders for the JSON schemas of the tools.
enum Schema {
    static func string(_ d: String) -> Value { ["type": "string", "description": .string(d)] }
    static func one(_ values: [String], _ d: String) -> Value { ["type": "string", "enum": .array(values.map(Value.string)), "description": .string(d)] }
    static func number(_ d: String) -> Value { ["type": "number", "description": .string(d)] }
    static func integer(_ d: String) -> Value { ["type": "integer", "description": .string(d)] }
    static func bool(_ d: String) -> Value { ["type": "boolean", "description": .string(d)] }
    static func list(_ of: Value, _ d: String) -> Value { ["type": "array", "items": of, "description": .string(d)] }
    static func object(_ properties: [String: Value], required: [String] = [], _ d: String? = nil) -> Value {
        var o: [String: Value] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { o["required"] = .array(required.map(Value.string)) }
        if let d { o["description"] = .string(d) }
        return .object(o)
    }
    static func rect(_ d: String) -> Value { object(["x": number("Left"), "y": number("Top"), "width": number("Width"), "height": number("Height")], required: ["x", "y", "width", "height"], d) }

    /// Names in the arguments that the schema does not know; a model would not notice that they did nothing.
    static func unknown(_ arguments: [String: Value], in schema: Value) -> [String] {
        guard let known = schema.objectValue?["properties"]?.objectValue else { return [] }
        return arguments.keys.filter { known[$0] == nil }.sorted()
    }
}
