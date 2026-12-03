import Darwin
import Foundation
import IOKit

/// Spec 037 FR-003: GPU time per process, from the accelerator's user clients in the I/O Registry
/// (`AGXDeviceUserClient`: `IOUserClientCreator` "pid N, name", `AppUsage` [{`accumulatedGPUTime` in nanoseconds}]).
/// Readable without root or a permission. Nothing about the workload itself is read.
enum GPUUsageReader {
    /// Cumulative GPU seconds by process ID; nil when the registry cannot be read (unknown, never idle).
    static func secondsByProcess() -> [Int32: Double]? {
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(accelerators) }
        var totals: [Int32: Double] = [:]
        var found = false
        var accelerator = IOIteratorNext(accelerators)
        while accelerator != 0 {
            found = true
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                var visited = 0
                while child != 0, visited < 1024 {
                    visited += 1
                    if IOObjectConformsTo(child, "IOUserClient") != 0,
                       let creator = property(child, "IOUserClientCreator") as? String, let pid = creatorPID(creator) {
                        totals[pid, default: 0] += seconds(appUsage: property(child, "AppUsage") as? [[String: Any]] ?? [])
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                if child != 0 { IOObjectRelease(child) }
                IOObjectRelease(children)
            }
            IOObjectRelease(accelerator)
            accelerator = IOIteratorNext(accelerators)
        }
        return found ? totals : nil
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// "pid 412, WindowServer" → 412.
    static func creatorPID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid "), let comma = creator.firstIndex(of: ",") else { return nil }
        return Int32(creator[creator.index(creator.startIndex, offsetBy: 4)..<comma]).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The sum of `accumulatedGPUTime` (nanoseconds) over the entries, in seconds.
    static func seconds(appUsage: [[String: Any]]) -> Double {
        appUsage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.doubleValue }.filter { $0 >= 0 }.reduce(0, +) / 1e9
    }
}

/// Spec 037 D1–D2: the newest write to an agent's own session files, as outside evidence of work. Only paths and
/// modification times are read, never contents (ADR 0002). Measured 2026-12-03 (specs/037-agent-signal-accuracy/
/// calibration.md): these agents write their session file at each step of a turn (message, tool call, tool result), not
/// while a single answer streams, and each process's file can be told apart from other sessions' files.
enum SessionFileActivity {
    /// OpenCode keeps one database for every session, so a write cannot be tied to one process; Gemini CLI and Copilot
    /// CLI were not measured.
    static let providers: Set<String> = ["claude", "codex", "pi"]
    /// A write this recent counts; the sampler runs every 5 s, so each write is seen at least once.
    static let windowSeconds = 10.0
    static let maximumEntries = 512

    /// Seconds since the newest write to this process's session files; nil when there is none or it cannot be read.
    static func secondsSinceWrite(provider: String, pid: Int32, now: Double = Date().timeIntervalSince1970,
                                  home: String = NSHomeDirectory()) -> Double? {
        let newest: Double?
        switch provider {
        case "claude":
            // Claude Code keeps one folder per working directory and does not hold its transcript open.
            // shortcut: two sessions in one working directory share the folder, so either one's writes count for both;
            // match the transcript by session ID if that shows up as a held sleep.
            newest = workingDirectory(pid).flatMap { newestModification(in: home + "/.claude/projects/" + claudeFolder($0)) }
        case "pi":
            newest = workingDirectory(pid).flatMap { newestModification(in: home + "/.pi/agent/sessions/" + piFolder($0)) }
        case "codex":
            // Codex keeps its rollout file open for the whole session; its date folders are shared by every session.
            newest = openFiles(pid, under: home + "/.codex/sessions/").compactMap(modification).max()
        default:
            newest = nil
        }
        return newest.map { max(0, now - $0) }
    }

    /// `~/.claude/projects/<folder>`: every character other than an ASCII letter or digit becomes "-".
    static func claudeFolder(_ cwd: String) -> String {
        String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// `~/.pi/agent/sessions/--<folder>--`: the leading "/" dropped, then "/", "\" and ":" become "-".
    static func piFolder(_ cwd: String) -> String {
        "--" + String(cwd.drop { $0 == "/" }.map { "/\\:".contains($0) ? "-" : $0 }) + "--"
    }

    static func newestModification(in folder: String) -> Double? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        return names.lazy.filter { $0.hasSuffix(".jsonl") }.prefix(maximumEntries)
            .compactMap { modification(folder + "/" + $0) }.max()
    }

    private static func modification(_ path: String) -> Double? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// Paths of the regular files `pid` has open under `prefix` (bounded).
    static func openFiles(_ pid: Int32, under prefix: String) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let capacity = min(Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 16, 4096)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let filled = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        var paths: [String] = []
        for fd in fds.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var vnode = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, size) == size else { continue }
            let path = withUnsafeBytes(of: vnode.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.hasPrefix(prefix) { paths.append(path) }
        }
        return paths
    }
}
