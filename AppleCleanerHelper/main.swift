//
//  main.swift
//  AppleCleanerHelper
//
//  Created by Alin Lupascu on 3/14/25.
//

import Foundation
import Security
import ObjectiveC

@objc(HelperToolProtocol)
public protocol HelperToolProtocol {
    func runCommand(command: String, withReply reply: @escaping (Bool, String) -> Void)
    func runThinning(atPath: String, withReply reply: @escaping (Bool, String) -> Void)
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void)
    /// Moves files to or from the user's Trash without a shell. Every move must have its
    /// source or its destination inside a `/Users/<name>/.Trash` folder.
    /// `createDirectory` / `removeEmptyDirectory` must also be inside a Trash folder.
    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?, withReply reply: @escaping (Bool, String) -> Void)
}

// XPC Communication setup
class HelperToolDelegate: NSObject, NSXPCListenerDelegate, HelperToolProtocol {
    private var activeConnections = Set<NSXPCConnection>()
    
    override init() {
        super.init()
    }
    

    
    // Accept new XPC connections by setting up the exported interface and object.
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard let requirement = HelperToolDelegate.clientRequirement else {
            print("❌ Rejected connection: could not build client code signing requirement")
            return false
        }
        // Enforced by the system on every message, using the client's audit token
        // (not its PID), so the check cannot be raced by PID reuse.
        newConnection.setCodeSigningRequirement(requirement)
        newConnection.exportedInterface = NSXPCInterface(with: HelperToolProtocol.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [weak self] in
            self?.activeConnections.remove(newConnection)
            if self?.activeConnections.isEmpty == true {
                exit(0) // Exit when no active connections remain
            }
        }
        activeConnections.insert(newConnection)
        newConnection.resume()
        return true
    }
    
    // Execute the shell command and reply with output.
    func runCommand(command: String, withReply reply: @escaping (Bool, String) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            reply(false, "Failed to run command: \(error.localizedDescription)")
            return
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let success = (process.terminationStatus == 0) // Check if process exited successfully
        reply(success, output.isEmpty ? "No output" : output)
    }
    
    // Execute app lipo using privileges for apps owned by root
    func runThinning(atPath: String, withReply reply: @escaping (Bool, String) -> Void) {
        let success = thinBinaryUsingMachO(executablePath: atPath)
        reply(success, success ? "Success" : "Failed")
    }
    
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void) {
        let bundleURL = URL(fileURLWithPath: bundlePath)
        let result = thinAppBundle(at: bundleURL)
        
        let success = result.0
        let message = success ? "Bundle thinning completed successfully" : "Bundle thinning failed"
        let sizes = result.1 ?? [:]
        
        reply(success, message, sizes)
    }

    // MARK: - Typed file moves (no shell)

    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?, withReply reply: @escaping (Bool, String) -> Void) {
        guard sources.count == destinations.count, !sources.isEmpty else {
            reply(false, "moveItems: sources and destinations must be non-empty and the same length")
            return
        }
        let fm = FileManager.default

        // Validate everything before touching the disk.
        if let dir = createDirectory, let error = HelperPathPolicy.validateTrashPath(dir) {
            reply(false, "moveItems: createDirectory rejected: \(error)")
            return
        }
        if let dir = removeEmptyDirectory, let error = HelperPathPolicy.validateTrashPath(dir) {
            reply(false, "moveItems: removeEmptyDirectory rejected: \(error)")
            return
        }
        let journal = TrashJournal.load()
        for (src, dst) in zip(sources, destinations) {
            if let error = HelperPathPolicy.validateMove(source: src, destination: dst) {
                reply(false, "moveItems: rejected \(src) -> \(dst): \(error)")
                return
            }
            // A move out of the Trash is only allowed back to the exact place this helper
            // moved the item from. Otherwise a Trash item could be dropped anywhere as root
            // (e.g. /Library/LaunchDaemons or /etc).
            if HelperPathPolicy.isInsideUserTrash(src) && !HelperPathPolicy.isInsideUserTrash(dst) {
                guard let entry = journal[src], entry.original == dst else {
                    reply(false, "moveItems: rejected \(src) -> \(dst): not where this item was moved from")
                    return
                }
                // The user owns their Trash and could swap the item for another one with the
                // same name: only the very same file (same volume + inode) may go back.
                guard let id = TrashJournal.fileID(src), id == entry.fileID else {
                    reply(false, "moveItems: rejected \(src) -> \(dst): item in the Trash was replaced")
                    return
                }
            }
        }

        var failures: [String] = []
        if let dir = createDirectory {
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                // Give the new folder to the owner of the Trash, so the user can empty it normally.
                var parent = stat()
                if lstat((dir as NSString).deletingLastPathComponent, &parent) == 0 {
                    _ = lchown(dir, parent.st_uid, parent.st_gid)
                }
            } catch {
                reply(false, "moveItems: could not create \(dir): \(error.localizedDescription)")
                return
            }
        }
        var updatedJournal = journal
        for (src, dst) in zip(sources, destinations) {
            do {
                // rename(2) semantics: a symbolic link is moved itself, never followed.
                try fm.moveItem(atPath: src, toPath: dst)
                if HelperPathPolicy.isInsideUserTrash(dst) && !HelperPathPolicy.isInsideUserTrash(src) {
                    if let id = TrashJournal.fileID(dst) {   // remember where it came from
                        updatedJournal[dst] = TrashJournal.Entry(original: src, fileID: id)
                    }
                } else if HelperPathPolicy.isInsideUserTrash(src) {
                    updatedJournal.removeValue(forKey: src)
                }
            } catch {
                failures.append("\(src): \(error.localizedDescription)")
            }
        }
        TrashJournal.save(updatedJournal)
        if let dir = removeEmptyDirectory {
            // rmdir semantics: the folder is only removed if it is empty.
            if rmdir(dir) != 0 && errno != ENOENT {
                failures.append("\(dir): could not remove folder (errno \(errno))")
            }
        }
        reply(failures.isEmpty, failures.isEmpty ? "Success" : failures.joined(separator: "\n"))
    }

    /// Bundle identifier of the only app allowed to talk to this helper.
    private static let allowedClientIdentifier = "com.nicolasdevineau.AppleCleaner"

    /// Code signing requirement for clients: the exact app bundle identifier, signed by
    /// Apple-issued certificate for the same team as this helper. The team ID is read from
    /// the helper's own signature at runtime so it never has to be committed to the repo.
    static let clientRequirement: String? = {
        guard let teamID = ownTeamIdentifier() else { return nil }
        return "identifier \"\(allowedClientIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
    }()

    private static func ownTeamIdentifier() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        return team
    }
}

// MARK: - Path policy for privileged file operations

enum HelperPathPolicy {
    /// Exact paths that must never be moved, created or removed.
    static let criticalPaths: Set<String> = [
        "/", "/Applications", "/Library", "/System", "/Users", "/Volumes", "/usr", "/bin", "/sbin",
        "/etc", "/var", "/private", "/opt", "/cores", "/dev", "/tmp"
    ]
    /// Trees that must never be touched (SIP protects most of them anyway).
    static let forbiddenPrefixes = ["/System/", "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/lib/", "/usr/libexec/", "/private/var/db/", "/dev/"]

    /// Returns nil if `path` is acceptable, otherwise the reason it is not.
    static func basicCheck(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return "not an absolute path" }
        let standardized = (path as NSString).standardizingPath
        guard standardized == path else { return "path is not normalized" }
        guard !path.split(separator: "/").contains("..") else { return "path contains .." }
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
        var st = stat()
        guard lstat(source, &st) == 0 else { return "source does not exist" }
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

    static let directory = "/Library/Application Support/AppleCleanerHelper"
    static var file: String { directory + "/trash-journal.plist" }
    static let maxEntries = 50_000

    /// Volume + inode of the item itself (a symbolic link is not followed).
    static func fileID(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    static func load() -> [String: Entry] {
        guard let data = FileManager.default.contents(atPath: file),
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

// Set up and start the XPC listener.
let delegate = HelperToolDelegate()
let listener = NSXPCListener(machServiceName: "com.nicolasdevineau.AppleCleaner.AppleCleanerHelper")
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
