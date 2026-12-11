//
//  AskPassCaller.swift
//  AppleCleaner
//
//  Tells who is asking the hidden `ask-password` subcommand for the administrator password.
//

import Darwin
import Foundation

/// The processes above `ask-password`, from its parent up to (but without) launchd.
///
/// sudo starts its askpass program as a direct child, so a legitimate request always has
/// /usr/bin/sudo as parent. What is above sudo tells whether the request comes from an
/// operation of AppleCleaner itself (Homebrew started by the app) or from elsewhere: a
/// scheduled Homebrew update, or any program that pointed SUDO_ASKPASS at this bundle.
struct AskPassCaller {
    static let sudoPath = "/usr/bin/sudo"

    /// Placeholder for a process whose executable path could not be read.
    static let unknownPath = "?"

    /// Executable paths, nearest first: parent, grandparent and so on.
    let ancestors: [String]

    /// True when the direct parent is the system sudo.
    var isSudo: Bool {
        ancestors.first == Self.sudoPath
    }

    /// The programs above sudo, nearest first.
    var requesters: [String] {
        Array(ancestors.dropFirst())
    }

    /// True when sudo was started, directly or not, by the given executable.
    func isStarted(by executablePath: String) -> Bool {
        isSudo && executablePath != Self.unknownPath && requesters.contains(executablePath)
    }

    /// The requesters as shown to the user: program names, nearest first.
    var requesterDescription: String {
        let names = requesters.map { URL(fileURLWithPath: $0).lastPathComponent }
        return names.isEmpty ? Self.unknownPath : names.joined(separator: " ← ")
    }

    /// The chain above the current process.
    static func current(maxDepth: Int = 64) -> AskPassCaller {
        var paths: [String] = []
        var visited = Set<pid_t>()
        var pid = getppid()

        while pid > 1, paths.count < maxDepth, visited.insert(pid).inserted {
            paths.append(executablePath(of: pid) ?? unknownPath)
            guard let parent = parentPID(of: pid) else { break }
            pid = parent
        }
        return AskPassCaller(ancestors: paths)
    }

    /// Path of the executable a process is running, as the kernel reports it.
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Parent of a process, or nil if the process is gone.
    static func parentPID(of pid: pid_t) -> pid_t? {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, u_int(name.count), &info, &length, nil, 0) == 0, length > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
