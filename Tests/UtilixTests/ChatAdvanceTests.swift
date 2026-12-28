import Foundation
#if DEBUG
@testable import UtilixCore

func runMentionParserTests() {
    T.run("plain text has no mentions or command") {
        let r = ChatMentionParser.parse("hello there")
        T.expectEqual(r.cleanText, "hello there")
        T.expect(r.mentions.isEmpty)
        T.expect(r.command == nil)
    }

    T.run("mentions extracted, text cleaned") {
        let r = ChatMentionParser.parse("summarize @clipboard please")
        T.expect(r.mentions.contains { $0.kind == .clipboard })
        T.expectEqual(r.cleanText, "summarize please")
    }

    T.run("history count + snippet + vision + file") {
        let r = ChatMentionParser.parse("@history:3 @snippet:standup @vision @file:~/notes.md go")
        T.expect(r.mentions.contains { $0.kind == .history(3) })
        T.expect(r.mentions.contains { $0.kind == .snippet("standup") })
        T.expect(r.mentions.contains { $0.kind == .vision })
        T.expect(r.mentions.contains { $0.kind == .file("~/notes.md") })
        T.expectEqual(r.cleanText, "go")
    }

    T.run("unknown @words and emails stay literal") {
        let r = ChatMentionParser.parse("mail user@example.com about @frobnicate")
        T.expect(r.mentions.isEmpty)
        T.expect(r.cleanText.contains("user@example.com"))
    }

    T.run("bad history counts stay literal") {
        let r = ChatMentionParser.parse("check @history:99 now")
        T.expect(r.mentions.isEmpty)
    }

    T.run("slash commands detected on first line") {
        T.expect(ChatMentionParser.parse("/new").command == .new)
        T.expect(ChatMentionParser.parse("/export-md\nsome text").command == .exportMD)
        T.expect(ChatMentionParser.parse("not /new here").command == nil)
        T.expect(ChatMentionParser.parse("/bogus").command == nil)
    }
}

func runApprovalPolicyTests() {
    T.run("safe tools follow the global switch (off = confirm)") {
        // Wired default: the Settings "Auto-approve safe tools" toggle
        // (default off) decides; a nil override no longer auto-runs alone.
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe", override: nil,
                                           globalAutoApproveSafe: true) == .auto)
        T.expect(ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe", override: nil,
                                           globalAutoApproveSafe: false) == .confirm)
    }

    T.run("consent tools confirm by default, auto on Always") {
        T.expect(ChatApprovalPolicy.decide(tool: "copy_to_clipboard", safety: "consent", override: nil) == .confirm)
        T.expect(ChatApprovalPolicy.decide(tool: "copy_to_clipboard", safety: "consent", override: .always) == .auto)
    }

    T.run("dangerous always confirms, Never blocks") {
        T.expect(ChatApprovalPolicy.decide(tool: "run_shell_command", safety: "dangerous", override: .always) == .confirm)
        let d = ChatApprovalPolicy.decide(tool: "run_shell_command", safety: "dangerous", override: .never)
        if case .blocked(let reason) = d {
            T.expect(reason.contains("run_shell_command"))
        } else {
            T.expect(false, "expected blocked")
        }
    }

    T.run("Never blocks safe tools with reason") {
        let d = ChatApprovalPolicy.decide(tool: "get_battery_info", safety: "safe", override: .never)
        if case .blocked = d { T.expect(true) } else { T.expect(false, "expected blocked") }
    }

    T.run("unknown safety fails closed") {
        T.expect(ChatApprovalPolicy.decide(tool: "x", safety: "weird", override: .always) == .confirm)
    }
}

func runChatExporterTests() {
    T.run("roles render as headers in order") {
        let md = ChatExporter.markdown(title: "T", date: Date(timeIntervalSince1970: 0), turns: [
            ExportableTurn(role: .user, text: "hi"),
            ExportableTurn(role: .assistant, text: "hello"),
            ExportableTurn(role: .tool, text: "copy ok"),
        ])
        T.expect(md.contains("# T"))
        T.expect(md.contains("## User") && md.contains("## Assistant") && md.contains("## Tool"))
        let iu = md.range(of: "## User")!.lowerBound
        let ia = md.range(of: "## Assistant")!.lowerBound
        T.expect(iu < ia)
    }

    T.run("nested fences escaped") {
        let md = ChatExporter.markdown(title: "T", date: Date(), turns: [
            ExportableTurn(role: .assistant, text: "code:\n```swift\nlet x = 1\n```"),
        ])
        T.expect(md.contains("````"))
    }
}
#endif
