import Foundation
#if DEBUG
@testable import UtilixCore

// Audit 09 follow-up P1: the reviewable action log behind Settings → AI.

func runAgentAuditLogTests() {

    T.run("the argument summary flattens, shortens and caps") {
        let summary = AgentAuditRecord.summarize([
            "path": "/Users/example/Secret Folder/notes.txt",
            "max_lines": 50,
            "nested": ["a": 1],
        ])
        T.expect(summary.contains("max_lines: 50"))
        T.expect(summary.contains("path: /Users/example/Secret Folder/notes.txt"))
        T.expect(summary.contains("nested: {\"a\":1}"), "compound values become compact JSON")

        let long = AgentAuditRecord.summarize(["a": String(repeating: "x", count: 500)])
        T.expect(long.count <= 204, "the summary line is capped")
        T.expect(long.hasSuffix("..."))
    }

    T.run("multi-line values collapse to a single line") {
        let summary = AgentAuditRecord.summarize(["command": "echo hi\nrm -rf /tmp\\nmore"])
        T.expectFalse(summary.contains("\n"), "one log row stays one row")
    }

    T.run("terminal outcomes map and results are never persisted") {
        let completed = ToolExecutionEntry(
            toolName: "read_file",
            arguments: ["path": "~/notes.txt"],
            safety: .consent,
            status: .completed(result: "secret file contents")
        )
        guard let record = AgentAuditRecord(entry: completed) else {
            T.fail("a completed entry must map to a record")
            return
        }
        T.expectEqual(record.outcome, .completed)
        T.expectEqual(record.displayName, "Read File")
        T.expectNil(record.detail, "tool results stay out of the log")

        T.expectNil(AgentAuditRecord(entry: ToolExecutionEntry(
            toolName: "x", arguments: [:], safety: .safe, status: .pending)))
        T.expectNil(AgentAuditRecord(entry: ToolExecutionEntry(
            toolName: "x", arguments: [:], safety: .safe, status: .executing)))

        let blocked = ToolExecutionEntry(
            toolName: "run_shell_command",
            arguments: ["command": "rm -rf x"],
            safety: .dangerous,
            status: .blocked(reason: "Deletion is blocked.")
        )
        guard let blockedRecord = AgentAuditRecord(entry: blocked) else {
            T.fail("a blocked entry must map to a record")
            return
        }
        T.expectEqual(blockedRecord.outcome, .blocked)
        T.expectEqual(blockedRecord.detail, "Deletion is blocked.")

        let denied = ToolExecutionEntry(
            toolName: "empty_trash", arguments: [:], safety: .dangerous, status: .denied)
        T.expectEqual(AgentAuditRecord(entry: denied)?.outcome, .denied)
    }

    T.run("the log keeps newest first, caps at maxRecords and clears") {
        MainActor.assumeIsolated {
            let log = AgentAuditLog(fileURL: nil)
            for index in 0..<(AgentAuditLog.maxRecords + 5) {
                log.record(ToolExecutionEntry(
                    toolName: "test_tool_\(index)", arguments: [:],
                    safety: .safe, status: .completed(result: "ok")))
            }
            T.expectEqual(log.records.count, AgentAuditLog.maxRecords)
            T.expectEqual(log.records.first?.toolName, "test_tool_\(AgentAuditLog.maxRecords + 4)")
            T.expectEqual(log.records.last?.toolName, "test_tool_5")
            log.clear()
            T.expectEqual(log.records.count, 0)
        }
    }

    T.run("the log survives a reload from disk") {
        MainActor.assumeIsolated {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("utilix-audit-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = dir.appendingPathComponent("agent_audit.json")

            let log = AgentAuditLog(fileURL: file)
            log.record(ToolExecutionEntry(
                toolName: "get_clipboard", arguments: [:],
                safety: .safe, status: .completed(result: "x")))
            log.record(ToolExecutionEntry(
                toolName: "run_shell_command", arguments: ["command": "pwd"],
                safety: .dangerous, status: .blocked(reason: "matched rm")))

            // Writes are off-main (a failed write must not stall the agent),
            // so poll briefly for the file instead of assuming it landed.
            var decoded: [AgentAuditRecord] = []
            for _ in 0..<150 {
                if let data = try? Data(contentsOf: file),
                   let loaded = try? JSONDecoder().decode([AgentAuditRecord].self, from: data),
                   loaded.count == 2 {
                    decoded = loaded
                    break
                }
                usleep(20_000)
            }
            guard decoded.count == 2 else {
                T.fail("the log did not reach disk in time")
                return
            }
            T.expectEqual(decoded[0].toolName, "run_shell_command", "newest first on disk too")
            T.expectEqual(decoded[0].outcome, .blocked)
            T.expectEqual(decoded[1].outcome, .completed)

            let reloaded = AgentAuditLog(fileURL: file)
            T.expectEqual(reloaded.records.count, 2)
            T.expectEqual(reloaded.records.first?.toolName, "run_shell_command")
        }
    }
}
#endif
