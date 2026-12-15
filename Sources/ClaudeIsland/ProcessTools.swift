import AppKit
import Darwin
import IslandCore

/// Process lookups via sysctl (no subprocesses, no permissions needed).
enum ProcessTools {
    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private static func kinfo(_ pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    static func parent(of pid: Int32) -> Int32? {
        guard let k = kinfo(pid) else { return nil }
        let pp = k.kp_eproc.e_ppid
        return pp > 0 ? pp : nil
    }

    /// "/dev/ttys003" for a process attached to a terminal, else nil.
    static func tty(of pid: Int32) -> String? {
        guard let k = kinfo(pid) else { return nil }
        let dev = k.kp_eproc.e_tdev
        guard dev != -1, dev != 0, let name = devname(dev, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// Walks up the parent chain to the first GUI app (Terminal, iTerm2, Ghostty, Claude, VS Code…).
    static func owningApp(of pid: Int32) -> NSRunningApplication? {
        var cur: Int32? = pid
        var hops = 0
        while let p = cur, p > 1, hops < 30 {
            if let app = NSRunningApplication(processIdentifier: p), app.bundleIdentifier != nil,
               app.activationPolicy != .prohibited {
                return app
            }
            cur = parent(of: p)
            hops += 1
        }
        return nil
    }

    /// Every process's parent, plus the working folder of each running Claude Code process when
    /// `withCwds` (needed only to place sessions that have no pid). One sysctl for the whole table,
    /// one proc_pidinfo per Claude process; no subprocesses. Call off the main thread.
    static func nestingSnapshot(withCwds: Bool, sessionPids: [Int32] = []) -> Nesting.Snapshot {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return Nesting.Snapshot(parent: [:], claudeCwds: [:]) }
        size += size / 8   // processes may start between the two calls
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return Nesting.Snapshot(parent: [:], claudeCwds: [:]) }
        var parent: [Int32: Int32] = [:]
        var cwds: [Int32: String] = [:]
        var starts: [Int32: Double] = [:]
        for k in procs.prefix(size / stride) {
            let pid = k.kp_proc.p_pid
            guard pid > 0 else { continue }
            parent[pid] = k.kp_eproc.e_ppid
            let st = k.kp_proc.p_un.__p_starttime
            starts[pid] = Double(st.tv_sec) + Double(st.tv_usec) / 1_000_000
            guard withCwds else { continue }
            let name = withUnsafeBytes(of: k.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard Nesting.isClaudeProcess(name: name) else { continue }
            var info = proc_vnodepathinfo()
            let n = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size))
            guard n == Int32(MemoryLayout<proc_vnodepathinfo>.size) else { continue }
            let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if !path.isEmpty { cwds[pid] = path }
        }
        var inherited: [Int32: Nesting.Inherited] = [:]
        for pid in Set(sessionPids) where pid > 1 {
            if let i = procArgs(pid).flatMap(Nesting.inherited(procArgs:)) { inherited[pid] = i }
        }
        return Nesting.Snapshot(parent: parent, claudeCwds: cwds, inherited: inherited, starts: starts)
    }

    /// The process's KERN_PROCARGS2 buffer (exec path, arguments, starting environment). Only handed
    /// to Nesting.inherited, which keeps two Claude Code variables and drops the rest; never stored.
    private static func procArgs(_ pid: Int32) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0, size <= 4 << 20 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return Array(buf.prefix(size))
    }
}
