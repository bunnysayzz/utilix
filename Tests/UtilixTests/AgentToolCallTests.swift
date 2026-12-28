import Foundation
#if DEBUG
@testable import UtilixCore

/// Agent tool-call pipeline: proxy-robust SSE parsing + approval routing.
/// All headless (no network, no Utilities()): the pure SSEToolCallParsing
/// helpers plus the wired ChatApprovalPolicy matrix. The live-stream paths
/// in AIService delegate to the same helpers, so these pin their contracts.
func runAgentToolCallTests() {

    // MARK: SSEToolCallParsing.errorMessage

    T.run("proxy error envelope surfaces message") {
        let json: [String: Any] = ["error": ["message": "insufficient credits", "code": 402]]
        T.expectEqual(SSEToolCallParsing.errorMessage(in: json), "insufficient credits")
    }

    T.run("proxy string error surfaces verbatim") {
        T.expectEqual(SSEToolCallParsing.errorMessage(in: ["error": "overloaded"]), "overloaded")
    }

    T.run("normal chunk has no error message") {
        T.expectNil(SSEToolCallParsing.errorMessage(in: ["choices": []]))
        T.expectNil(SSEToolCallParsing.errorMessage(in: ["error": ["code": 1]]))
        T.expectNil(SSEToolCallParsing.errorMessage(in: ["error": ""]))
        T.expectNil(SSEToolCallParsing.errorMessage(in: [:]))
    }

    // MARK: SSEToolCallParsing.normalizeArguments

    T.run("string arguments pass through untouched") {
        T.expectEqual(SSEToolCallParsing.normalizeArguments("{\"limit\":5}"), "{\"limit\":5}")
        T.expectEqual(SSEToolCallParsing.normalizeArguments(""), "")
    }

    T.run("nil and null become empty args, never literal null") {
        T.expectEqual(SSEToolCallParsing.normalizeArguments(nil), "")
        T.expectEqual(SSEToolCallParsing.normalizeArguments(NSNull()), "")
    }

    T.run("object arguments re-encode to JSON") {
        let args = SSEToolCallParsing.normalizeArguments(["limit": 5] as [String: Any])
        guard let data = args.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limit = parsed["limit"] as? Int else {
            T.fail("object args must re-encode to parseable JSON, got \(args)")
            return
        }
        T.expectEqual(limit, 5)
    }

    T.run("scalar arguments survive verbatim") {
        T.expectEqual(SSEToolCallParsing.normalizeArguments(5), "5")
    }

    // MARK: SSEToolCallParsing.ordered / named

    T.run("buffers order by chunk index, not dict order") {
        let buffers: [String: ToolCallBuffer] = [
            "1": ToolCallBuffer(id: "b", name: "second", arguments: "{}"),
            "0": ToolCallBuffer(id: "a", name: "first", arguments: "{}"),
        ]
        T.expectEqual(SSEToolCallParsing.ordered(buffers).map(\.name), ["first", "second"])
    }

    T.run("empty-name phantoms are filtered") {
        let buffers = SSEToolCallParsing.ordered([
            "0": ToolCallBuffer(id: "a", name: "", arguments: "{}"),
            "1": ToolCallBuffer(id: "b", name: "get_battery_info", arguments: "{}"),
        ])
        T.expectEqual(SSEToolCallParsing.named(buffers).map(\.name), ["get_battery_info"])
        T.expect(SSEToolCallParsing.named([]).isEmpty)
    }

    // MARK: ChatApprovalPolicy with the wired global default

    T.run("safe tools follow the global auto-approve switch") {
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe",
                                           override: nil, globalAutoApproveSafe: true) == .auto)
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe",
                                           override: nil, globalAutoApproveSafe: false) == .confirm)
    }

    T.run("per-tool override beats the global switch") {
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe",
                                           override: .always, globalAutoApproveSafe: false) == .auto)
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe",
                                           override: .ask, globalAutoApproveSafe: true) == .confirm)
        let blocked = ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe",
                                                override: .never, globalAutoApproveSafe: true)
        if case .blocked(let reason) = blocked {
            T.expect(reason.contains("get_battery_info"))
        } else {
            T.fail("expected blocked")
        }
    }

    T.run("consent tools confirm unless Always, dangerous always confirms") {
        T.expect(ChatApprovalPolicy.decide(tool: "empty_trash", safety: "consent",
                                           override: nil, globalAutoApproveSafe: true) == .confirm)
        T.expect(ChatApprovalPolicy.decide(tool: "empty_trash", safety: "consent",
                                           override: .always, globalAutoApproveSafe: false) == .auto)
        T.expect(ChatApprovalPolicy.decide(tool: "run_shell_command", safety: "dangerous",
                                           override: .always, globalAutoApproveSafe: true) == .confirm)
    }

    // MARK: ToolAutonomyStore round-trip

    T.run("autonomy overrides persist and clear") {
        ToolAutonomyStore.setOverride(.never, for: "utilix-test-tool")
        T.expectEqual(ToolAutonomyStore.override(for: "utilix-test-tool"), .never)
        ToolAutonomyStore.setOverride(.always, for: "utilix-test-tool")
        T.expectEqual(ToolAutonomyStore.override(for: "utilix-test-tool"), .always)
        ToolAutonomyStore.setOverride(nil, for: "utilix-test-tool")
        T.expectNil(ToolAutonomyStore.override(for: "utilix-test-tool"))
        T.expectNil(ToolAutonomyStore.override(for: "utilix-never-set-tool"))
    }
}
#endif
