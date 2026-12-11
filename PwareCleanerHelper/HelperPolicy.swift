//
//  HelperPolicy.swift
//  PwareCleanerHelper
//
//  What the root helper accepts: paths, launchd arguments, clients. No top-level code, so the
//  unit checks can compile this file (see Tests/unit).
//

import Foundation
import Security

// MARK: - Path policy for privileged file operations

enum HelperPathPolicy {
    /// Exact paths that must never be moved, created or removed.
    static let criticalPaths: Set<String> = [
        "/", "/Applications", "/Library", "/System", "/Users", "/Volumes", "/usr", "/bin", "/sbin",
        "/etc", "/var", "/private", "/opt", "/cores", "/dev", "/tmp",
        "/private/etc", "/private/var", "/private/tmp"
    ]
    /// Trees that must never be touched (SIP protects most of them anyway).
    static let forbiddenPrefixes = ["/System/", "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/lib/", "/usr/libexec/", "/private/var/db/", "/dev/"]

    /// True for an absolute path written without "//", "/./", "/../" or a trailing slash.
    /// Decided on the text alone: the disk is not consulted (NSString.standardizingPath is,
    /// and rewrites real paths such as /private/var/... into their /var/... alias).
    static func isNormalizedAbsolute(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        if path == "/" { return true }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Returns nil if `path` is acceptable, otherwise the reason it is not.
    static func basicCheck(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return "not an absolute path" }
        guard !path.split(separator: "/").contains("..") else { return "path contains .." }
        guard isNormalizedAbsolute(path) else { return "path is not normalized" }
        if criticalPaths.contains(path) { return "critical system path" }
        if forbiddenPrefixes.contains(where: { path.hasPrefix($0) }) { return "inside a protected system folder" }
        // A user's home folder itself
        let comps = path.split(separator: "/")
        if comps.count == 2, comps[0] == "Users" { return "a home folder" }
        return nil
    }

    /// True if `path` is `/Users/<name>/.Trash/<something>`.
    static func isInsideUserTrash(_ path: String) -> Bool {
        let comps = path.split(separator: "/").map(String.init)
        return comps.count >= 4 && comps[0] == "Users" && comps[2] == ".Trash"
    }

    /// An app bundle the helper may thin: an acceptable path whose name ends in ".app".
    static func validateAppBundle(_ path: String) -> String? {
        if let error = basicCheck(path) { return error }
        return path.hasSuffix(".app") ? nil : "not an app bundle"
    }

    static func validateTrashPath(_ path: String) -> String? {
        if let error = basicCheck(path) { return error }
        return isInsideUserTrash(path) ? nil : "not inside a user Trash folder"
    }

    static func validateMove(source: String, destination: String) -> String? {
        if let error = basicCheck(source) { return "source: \(error)" }
        if let error = basicCheck(destination) { return "destination: \(error)" }
        guard isInsideUserTrash(source) || isInsideUserTrash(destination) else {
            return "neither source nor destination is inside a user Trash folder"
        }
        return nil
    }
}

// MARK: - Journal of items this helper moved into a Trash

/// Root-only record of `trash path -> original path` for every item the helper moved into a
/// user's Trash, so that a later restore can only put an item back where it came from.
enum TrashJournal {
    struct Entry: Equatable {
        let original: String
        let fileID: String      // "<st_dev>:<st_ino>", unchanged by rename(2)
    }

    static let directory = "/Library/Application Support/PwareCleanerHelper"
    static var file: String { directory + "/trash-journal.plist" }
    /// Journal of the helper under the app's former name: read until this helper saves its own,
    /// so that items deleted before the renaming can still be restored.
    static let formerFile = "/Library/Application Support/AppleCleanerHelper/trash-journal.plist" // former name
    static let maxEntries = 50_000

    /// Volume + inode of the item itself (a symbolic link is not followed).
    static func fileID(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    static func load() -> [String: Entry] {
        load(file: file, formerFile: formerFile)
    }

    static func load(file: String, formerFile: String) -> [String: Entry] {
        let source = FileManager.default.fileExists(atPath: file) ? file : formerFile
        guard let data = FileManager.default.contents(atPath: source),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: String]]
        else { return [:] }
        var result: [String: Entry] = [:]
        for (key, value) in raw {
            if let original = value["original"], let id = value["fileID"] {
                result[key] = Entry(original: original, fileID: id)
            }
        }
        return result
    }

    static func save(_ journal: [String: Entry]) {
        // Forget items that are no longer in the Trash (emptied or removed by the user).
        var pruned = journal.filter { fileID($0.key) != nil }
        if pruned.count > maxEntries { pruned = [:] }
        let raw = pruned.mapValues { ["original": $0.original, "fileID": $0.fileID] }
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700, .ownerAccountID: 0])
            let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
            try data.write(to: URL(fileURLWithPath: file), options: .atomic)
            chmod(file, 0o600)
        } catch {
            print("TrashJournal: could not save: \(error)")
        }
    }
}

// MARK: - Running fixed tools without a shell

enum ToolRunner {
    /// Runs an absolute executable with an argument array (no shell, no PATH lookup).
    static func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, "Failed to run \(executable): \(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, text.isEmpty ? "No output" : text)
    }
}

// MARK: - Argument policy for typed system operations

enum RootOpsPolicy {
    /// launchd labels, bundle identifiers and package identifiers: letters, digits, . _ -
    static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 255, let first = value.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first) else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isValidDomain(_ domain: String) -> Bool {
        if domain == "system" { return true }
        for prefix in ["gui/", "user/"] where domain.hasPrefix(prefix) {
            let uid = domain.dropFirst(prefix.count)
            return !uid.isEmpty && uid.count <= 10 && uid.allSatisfy(\.isASCII) && uid.allSatisfy(\.isNumber)
        }
        return false
    }

    /// A plist directly inside /Library or /System/Library LaunchDaemons/LaunchAgents, a regular file
    /// (not a symbolic link), owned by root and not writable by group or others.
    static func validateLaunchdPlist(_ path: String) -> String? {
        let allowedDirs = ["/Library/LaunchDaemons", "/Library/LaunchAgents",
                           "/System/Library/LaunchDaemons", "/System/Library/LaunchAgents"]
        let dir = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard allowedDirs.contains(dir) else { return "not in a system LaunchDaemons/LaunchAgents folder" }
        guard name.hasSuffix(".plist"), !name.hasPrefix("."), (path as NSString).standardizingPath == path else { return "invalid plist name" }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "does not exist" }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return "not a regular file" }
        guard st.st_uid == 0 else { return "not owned by root" }
        guard (st.st_mode & 0o022) == 0 else { return "writable by group or others" }
        return nil
    }

    /// `path` must be `<Something>.app/Contents/MacOS/<exe>`, and that bundle must satisfy the
    /// same code signing requirement as the helper's allowed client.
    static func validateOwnAppExecutable(_ path: String, requirement: String) -> String? {
        guard path.hasPrefix("/"), (path as NSString).standardizingPath == path else { return "not a normalized absolute path" }
        let comps = (path as NSString).pathComponents
        guard comps.count >= 4, comps[comps.count - 2] == "MacOS", comps[comps.count - 3] == "Contents",
              comps[comps.count - 4].hasSuffix(".app") else { return "not an app executable" }
        let bundlePath = NSString.path(withComponents: Array(comps.dropLast(3)))
        guard FileManager.default.isExecutableFile(atPath: path) else { return "not executable" }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: bundlePath) as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return "cannot read code signature" }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let r = req else {
            return "invalid requirement"
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), r)
        guard status == errSecSuccess else { return "signature check failed (\(status))" }
        return nil
    }
}

// MARK: - Who may talk to the helper

enum ClientRequirement {
    /// Code signing requirement for clients: the exact bundle identifier, signed with an
    /// Apple-issued certificate of the given team.
    ///
    /// With `rejectDebuggable`, a client that carries the get-task-allow entitlement is
    /// refused as well: any process of the same user can take control of such a program (a
    /// Debug build, or a build made before the entitlement was removed from Release), and
    /// through it would reach the helper.
    static func string(identifier: String, teamID: String, rejectDebuggable: Bool) -> String {
        var text = "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
        if rejectDebuggable {
            text += " and !(entitlement[\"com.apple.security.get-task-allow\"] exists)"
        }
        return text
    }
}
