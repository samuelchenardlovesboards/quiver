import Foundation
import Darwin

/// A snapshot of one process, read with libproc and sysctl (same user only).
public struct ProcessRecord: Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public var path: String
    public var startTime: Date
    public var residentBytes: UInt64
    public var cwd: String?
    public var arguments: [String]
    public var environment: [String: String]
    public var id: Int32 { pid }
}

public enum ProcessTable {
    public static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        return Array(pids.prefix(Int(n))).filter { $0 > 0 }
    }

    public static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    public static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Arguments and environment from KERN_PROCARGS2. Only works for our own processes.
    public static func argsAndEnv(_ pid: Int32) -> (args: [String], env: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        // Skip the exec path and the NUL padding after it.
        while i < size && buf[i] != 0 { i += 1 }
        while i < size && buf[i] == 0 { i += 1 }
        var strings: [String] = []
        var start = i
        while i < size {
            if buf[i] == 0 {
                if i > start { strings.append(String(decoding: buf[start..<i], as: UTF8.self)) } else if strings.count >= Int(argc) { break }
                start = i + 1
            }
            i += 1
        }
        let args = Array(strings.prefix(Int(argc)))
        var env: [String: String] = [:]
        for s in strings.dropFirst(Int(argc)) {
            guard let eq = s.firstIndex(of: "=") else { continue }
            env[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        return (args, env)
    }

    public static func record(_ pid: Int32, withEnvironment: Bool = true) -> ProcessRecord? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbi_name) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let comm = withUnsafeBytes(of: info.pbi_comm) { raw -> String in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
        var task = proc_taskinfo()
        let tsize = Int32(MemoryLayout<proc_taskinfo>.size)
        let resident: UInt64 = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, tsize) == tsize ? task.pti_resident_size : 0
        var vinfo = proc_vnodepathinfo()
        let vsize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        var cwd: String?
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vinfo, vsize) == vsize {
            cwd = withUnsafeBytes(of: vinfo.pvi_cdir.vip_path) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if cwd?.isEmpty == true { cwd = nil }
        }
        let ae = withEnvironment ? argsAndEnv(pid) : nil
        return ProcessRecord(pid: pid, ppid: Int32(info.pbi_ppid), name: name.isEmpty ? comm : name,
                             path: path(pid) ?? "", startTime: start, residentBytes: resident, cwd: cwd,
                             arguments: ae?.args ?? [], environment: ae?.env ?? [:])
    }

    /// Our own user's processes.
    public static func snapshot(withEnvironment: Bool = true) -> [ProcessRecord] {
        let uid = getuid()
        return allPIDs().compactMap { pid -> ProcessRecord? in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == uid else { return nil }
            return record(pid, withEnvironment: withEnvironment)
        }
    }
}

/// Runs a command and returns its output. Used for git, lsof, du and open.
public enum Shell {
    @discardableResult
    public static func run(_ launchPath: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 30) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let deadline = DispatchTime.now() + timeout
        let group = DispatchGroup()
        nonisolated(unsafe) var data = Data()
        group.enter()
        DispatchQueue.global().async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if group.wait(timeout: deadline) == .timedOut {
            p.terminate()
            return (-2, "")
        }
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    public static func git(_ args: [String], in dir: URL) -> (status: Int32, out: String) {
        run("/usr/bin/git", ["-C", dir.path] + args)
    }

    /// Size on disk in bytes, using du (fast for big folders).
    public static func diskSize(_ url: URL) -> Int64 {
        let r = run("/usr/bin/du", ["-sk", url.path], timeout: 120)
        guard r.status == 0, let kb = Int64(r.out.split(separator: "\t").first.map(String.init) ?? "") else { return 0 }
        return kb * 1024
    }
}
