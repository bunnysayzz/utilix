import Foundation

// MARK: - BatchStatus
//
// Wording for a long file batch (compress, rename, batch delivery). Audit
// batches 4 and 5 found the same defect in both file surfaces: the primary
// button became a disabled spinner for the length of the run, so a 400-file
// batch offered a control that read as dead, and nothing said how far it had
// got or whether it stopped or finished. The sentences are pure and live here
// rather than in either view, so the two surfaces cannot drift apart and the
// rules are pinned by tests.
//
// Stopping is never a failure: a stop reads as a count plus what is left
// staged, which is exactly where the remaining work stays.

enum BatchStatus {

    /// The verb pair a surface works in. Passed in, never global state, so the
    /// rules stay pure.
    struct Verb {
        let imperative: String
        let pastParticiple: String

        static let compress = Verb(imperative: "Compress", pastParticiple: "compressed")
        static let rename = Verb(imperative: "Rename", pastParticiple: "renamed")
    }

    /// Label for a pane's one primary. While busy it names its own position and
    /// is the control that stops the run; idle it counts what is queued.
    static func primaryTitle(isBusy: Bool, done: Int, total: Int, queued: Int,
                             verb: Verb = .compress) -> String {
        if isBusy {
            guard total > 1 else { return "Stop" }
            return "Stop (\(min(done + 1, total)) of \(total))"
        }
        if queued == 0 { return "Choose Files" }
        return "\(verb.imperative) \(queued) File\(queued == 1 ? "" : "s")"
    }

    /// What a stopped batch says: how far it got, and how much is still staged.
    static func stopNote(done: Int, total: Int, stillStaged: Int,
                         verb: Verb = .compress) -> String {
        let staged = stillStaged == 1 ? "1 file still staged" : "\(stillStaged) files still staged"
        return done == 0
            ? "Stopped before anything was \(verb.pastParticiple). \(staged)."
            : "Stopped after \(done) of \(total). \(staged)."
    }

    /// What a finished batch says, or nil when nothing completed (in which case
    /// every failure already carries its own error line).
    static func doneNote(completed: Int, verb: Verb = .compress) -> String? {
        guard completed > 0 else { return nil }
        let past = verb.pastParticiple.prefix(1).uppercased() + verb.pastParticiple.dropFirst()
        return "\(past) \(completed) file\(completed == 1 ? "" : "s")."
    }

    /// What a batch delivery reports. Cancel is stated, never implied by a bare
    /// zero, and a partial failure keeps both numbers.
    static func deliveryNote(saved: Int, failed: Int, cancelled: Bool) -> String {
        var parts: [String] = []
        if saved > 0 { parts.append("saved \(saved)") }
        if cancelled {
            parts.append(saved == 0 ? "stopped before anything was written" : "stopped early")
        }
        if failed > 0 { parts.append("\(failed) couldn't be written") }
        guard !parts.isEmpty else { return "Nothing to save." }
        var sentence = parts.joined(separator: ", ")
        if let first = sentence.first {
            sentence = first.uppercased() + sentence.dropFirst()
        }
        return sentence + "."
    }
}
