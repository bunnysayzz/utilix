import Darwin
import Foundation

// MARK: - WebChatFootprint
//
// Audit batch 7: every retained web pane is a live WebKit browser context, and
// the Settings row that lets a user raise the pool had nothing showing what
// that costs. WebKit renders pages in separate WebContent XPC processes that
// this app launches as children, so the app's own footprint would be the wrong
// number to show. This reads the children instead.
//
// The summary string is pure and unit-tested; the kernel read is the thin,
// untestable edge (same split SystemSampler uses for the process list). No
// subprocess, no prompt, and a failed read degrades to the pane count alone
// rather than a misleading "0 B".

enum WebChatFootprint {

    /// What the Settings row says. Nil bytes (read failed, or nothing warm yet)
    /// drops the size instead of claiming zero, and nothing warm says so
    /// instead of reading "0 panes retained". Pure, unit-tested.
    static func paneSummary(paneCount: Int, footprintBytes: Int64?) -> String {
        guard paneCount > 0 else { return "No web pane is warm right now" }
        let panes = paneCount == 1 ? "1 pane" : "\(paneCount) panes"
        guard let footprintBytes, footprintBytes > 0 else {
            return "\(panes) retained in memory"
        }
        return "\(panes) retained, using \(TrashPolicy.formatBytes(footprintBytes))"
    }

    /// Resident bytes of this app's own WebContent children, summed. Nil when
    /// the kernel read fails or none is running.
    static func webContentBytes() -> Int64? {
        let parent = getpid()
        let needed = Int(proc_listallpids(nil, 0))
        guard needed > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: needed + 64)
        let stride = MemoryLayout<pid_t>.stride
        let written = Int(proc_listallpids(&pids, Int32(pids.count * stride)))
        guard written > 0 else { return nil }
        // Depending on the OS version this return is a pid count or a byte
        // count; both readings are handled (same note as SystemSampler).
        let count = written > pids.count ? written / stride : written
        var total: Int64 = 0
        var found = false
        for pid in pids.prefix(count) where pid > parent {
            guard isOurWebContent(pid: pid, parent: parent) else { continue }
            var task = proc_taskinfo()
            let size = MemoryLayout<proc_taskinfo>.stride
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(size)) == Int32(size) else { continue }
            total += Int64(clamping: task.pti_resident_size)
            found = true
        }
        return found ? total : nil
    }

    /// One child process that is a WebKit content process. The parent check is
    /// what keeps another app's WebKit children out of our number.
    private static func isOurWebContent(pid: pid_t, parent: pid_t) -> Bool {
        var bsd = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(size)) == Int32(size) else { return false }
        guard Int32(bsd.pbi_ppid) == parent else { return false }
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer).contains("WebContent")
    }
}
