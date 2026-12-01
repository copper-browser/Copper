import Darwin
import Foundation

// What this process holds open, counted with the trail's pulse once a minute.
//
// December 2026: a Copper that agents drove all day ended up holding ~4,800
// pipes (ExtensionNative.swift, native-close). At the limit — 4,864 here —
// nothing new opens: the agent port resets every connection, `copper` said
// "isn't running" of a Copper that was, and files stopped being written
// (canvases, the session). The pulse now says `fds=… limit=… pipes=…`, so a
// leak shows in the trail hours before it bites; at three quarters of the
// limit the trail gets an `fd-pressure` line and what can be closed is
// closed; and when the last pulse is at the limit the CLI says "out of file
// handles" instead of "isn't running" (MCP/CLI.swift `down`).

enum Descriptors {
    /// Everything `pid` has open, and how many of them are pipes; nil when
    /// the kernel won't say.
    static func count(of pid: pid_t = getpid()) -> (open: Int, pipes: Int)? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return nil }
        // Room for a few opened between the two calls.
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 32)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * stride))
        guard got > 0 else { return nil }
        let open = list.prefix(Int(got) / stride)
        return (open.count, open.filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }.count)
    }

    /// How many this process may have open at once.
    static var limit: Int { Int(getdtablesize()) }

    /// Three quarters of the limit: enough left to still answer and write.
    static func pressed(_ open: Int, of limit: Int) -> Bool { limit > 0 && open * 4 >= limit * 3 }

    /// At the limit, give or take what opens and closes in passing: nothing
    /// new can be opened, so no connection is accepted and no file written.
    static func spent(_ open: Int, of limit: Int) -> Bool { limit > 0 && open + 16 >= limit }

    /// The pulse's fields, on the main thread (Breadcrumbs.startPulse). Under
    /// pressure it also closes what it can — native hosts that ended a pulse
    /// ago and were never finished — and says so in the trail.
    static func pulse() -> [(String, String)] {
        guard let held = count() else { return [] }
        let limit = limit
        if pressed(held.open, of: limit) {
            var swept = 0
            if #available(macOS 15.4, *) { swept = ExtensionNative.sweep() }
            Breadcrumbs.note("fd-pressure", [("fds", String(held.open)), ("limit", String(limit)), ("pipes", String(held.pipes)), ("swept", String(swept))])
        }
        return [("fds", String(held.open)), ("limit", String(limit)), ("pipes", String(held.pipes))]
    }
}
