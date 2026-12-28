import Foundation
#if DEBUG
@testable import UtilixCore

func runAgentToolsTests() {

    // MARK: Registry integrity

    T.run("registry has tools") {
        T.expectFalse(ToolRegistry.shared.tools.isEmpty)
    }

    T.run("tool names are unique") {
        let names = ToolRegistry.shared.tools.map(\.name)
        T.expectEqual(names.count, Set(names).count, "duplicate tool names confuse the model")
    }

    T.run("tool lookup by name") {
        T.expect(ToolRegistry.shared.tool(named: "get_system_info") != nil)
        T.expectNil(ToolRegistry.shared.tool(named: "does_not_exist").map(\.name))
    }

    T.run("every tool has a description and category") {
        for tool in ToolRegistry.shared.tools {
            T.expectFalse(tool.description.isEmpty, tool.name)
            T.expectFalse(tool.category.isEmpty, tool.name)
        }
    }

    // MARK: Safety tiers

    T.run("destructive tools are never auto-executed") {
        for name in ["empty_trash", "run_shell_command", "run_applescript"] {
            guard let tool = ToolRegistry.shared.tool(named: name) else {
                T.fail("missing tool \(name)")
                continue
            }
            T.expect(tool.safety != .safe, "\(name) must require consent")
        }
    }

    T.run("clipboard-reading tools ask before sending data to a provider") {
        for name in ["get_clipboard", "get_clipboard_history", "recall"] {
            T.expectEqual(ToolRegistry.shared.tool(named: name)?.safety, .consent,
                          "\(name) must require consent")
        }
    }

    T.run("shell command is marked dangerous") {
        T.expectEqual(ToolRegistry.shared.tool(named: "run_shell_command")?.safety, .dangerous)
    }

    // MARK: Wire format

    T.run("openai tool schema shape") {
        let tool = try T.unwrap(ToolRegistry.shared.tool(named: "generate_qr_code"))
        let dict = tool.toOpenAIDictionary()

        T.expectEqual(dict["type"] as? String, "function")
        let function = try T.unwrap(dict["function"] as? [String: Any])
        T.expectEqual(function["name"] as? String, "generate_qr_code")
        let parameters = try T.unwrap(function["parameters"] as? [String: Any])
        T.expectEqual(parameters["type"] as? String, "object")
        T.expect(parameters["properties"] != nil)
    }

    T.run("anthropic tool schema shape") {
        let tool = try T.unwrap(ToolRegistry.shared.tool(named: "generate_qr_code"))
        let dict = tool.toAnthropicDictionary()

        T.expectEqual(dict["name"] as? String, "generate_qr_code")
        let schema = try T.unwrap(dict["input_schema"] as? [String: Any])
        T.expectEqual(schema["type"] as? String, "object")
        T.expect(schema["properties"] != nil)
    }

    T.run("required parameters are listed for every tool") {
        for tool in ToolRegistry.shared.tools {
            let dict = tool.toOpenAIDictionary()
            let function = try T.unwrap(dict["function"] as? [String: Any])
            let parameters = try T.unwrap(function["parameters"] as? [String: Any])
            let required = try T.unwrap(parameters["required"] as? [String])
            let expected = tool.parameters.filter(\.required).map(\.name)
            T.expectEqual(Set(required), Set(expected), tool.name)
        }
    }

    T.run("tool schemas serialize to valid JSON") {
        for tool in ToolRegistry.shared.tools {
            T.expect(JSONSerialization.isValidJSONObject(tool.toOpenAIDictionary()), "\(tool.name) openai schema")
            T.expect(JSONSerialization.isValidJSONObject(tool.toAnthropicDictionary()), "\(tool.name) anthropic schema")
        }
    }

    // MARK: Pending approval

    T.run("pending approval carries remaining sibling tool calls") {
        guard let tool = ToolRegistry.shared.tool(named: "empty_trash") else {
            return T.fail("missing empty_trash tool")
        }
        let sibling = ToolCallResult(id: "2", name: "get_battery_info", arguments: "{}")
        let approval = PendingToolApproval(
            toolCall: ToolCallResult(id: "1", name: "empty_trash", arguments: "{}"),
            tool: tool,
            arguments: [:],
            remainingToolCalls: [sibling]
        )
        T.expectEqual(approval.remainingToolCalls.map(\.id), ["2"])
    }
}
#endif
