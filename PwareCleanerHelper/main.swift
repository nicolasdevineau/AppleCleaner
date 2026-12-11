//
//  main.swift
//  PwareCleanerHelper
//
//  Created by Alin Lupascu on 3/14/25.
//

import Foundation
import Security
import ObjectiveC

@objc(HelperToolProtocol)
public protocol HelperToolProtocol {
    /// Returns the effective user name of the helper ("root" when it works). Replaces the old
    /// free-form `runCommand` (bash as root), which has been removed.
    func whoAmI(withReply reply: @escaping (Bool, String) -> Void)
    /// Output of `launchctl list` run as root (system domain services). Read-only.
    func listSystemServices(withReply reply: @escaping (Bool, String) -> Void)
    /// Thins the universal binaries of an app bundle. The bundle is walked through file
    /// descriptors: no symbolic link is followed and files with several hard links are skipped.
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void)
    /// Moves files to or from the user's Trash without a shell. Every move must have its
    /// source or its destination inside a `/Users/<name>/.Trash` folder.
    /// `createDirectory` / `removeEmptyDirectory` must also be inside a Trash folder.
    /// The checks apply to where the items really are (symbolic links resolved by the kernel),
    /// and source and destination must be on the same volume.
    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?, withReply reply: @escaping (Bool, String) -> Void)
    /// Runs /bin/launchctl with a fixed action. `action`: bootout, enable, disable, kickstart,
    /// remove (label based) or load, unload (root-owned plist in [/System]/Library/LaunchDaemons|LaunchAgents).
    /// `domain`: "system", "gui/<uid>" or "user/<uid>".
    func launchctl(action: String, domain: String, label: String, plistPath: String?, withReply reply: @escaping (Bool, String) -> Void)
    /// Creates /usr/local/bin/pwarecleaner -> `target`. `target` must be the executable of an
    /// app bundle signed like the allowed client (same identifier and team).
    func installCLISymlink(target: String, withReply reply: @escaping (Bool, String) -> Void)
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
    
    func listSystemServices(withReply reply: @escaping (Bool, String) -> Void) {
        let result = ToolRunner.run("/bin/launchctl", ["list"])
        reply(result.status == 0, result.output)
    }

    func whoAmI(withReply reply: @escaping (Bool, String) -> Void) {
        guard let pw = getpwuid(geteuid()), let name = String(validatingUTF8: pw.pointee.pw_name) else {
            reply(false, "unknown user")
            return
        }
        reply(true, name)
    }

    // Thin an app bundle with privileges (apps the user cannot write)
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void) {
        let bundleURL = URL(fileURLWithPath: bundlePath)
        let preSize = UInt64(totalSizeOnDisk(for: bundleURL))
        let result = SecureThinner.thinBundle(atPath: bundlePath)
        if let error = result.error {
            reply(false, "Bundle thinning rejected: \(error)", [:])
            return
        }
        let postSize = UInt64(totalSizeOnDisk(for: bundleURL))
        reply(true, "Bundle thinning completed successfully", ["pre": preSize, "post": postSize])
    }

    // MARK: - Typed file moves (no shell)

    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?, withReply reply: @escaping (Bool, String) -> Void) {
        // One request at a time: the journal is read, updated and saved around the moves.
        HelperToolDelegate.moveLock.lock()
        defer { HelperToolDelegate.moveLock.unlock() }

        var journal = TrashJournal.load()
        let result = SecureMover.moveItems(sources: sources, destinations: destinations,
                                           createDirectory: createDirectory, removeEmptyDirectory: removeEmptyDirectory,
                                           rules: .helper, journal: &journal)
        TrashJournal.save(journal)
        reply(result.success, result.message)
    }

    private static let moveLock = NSLock()

    // MARK: - Typed system operations (no shell, fixed executables, validated arguments)

    func launchctl(action: String, domain: String, label: String, plistPath: String?, withReply reply: @escaping (Bool, String) -> Void) {
        guard RootOpsPolicy.isValidIdentifier(label) else { reply(false, "launchctl: invalid label"); return }
        guard RootOpsPolicy.isValidDomain(domain) else { reply(false, "launchctl: invalid domain"); return }
        let target = "\(domain)/\(label)"
        let args: [String]
        switch action {
        case "bootout", "enable", "disable":
            args = [action, target]
        case "kickstart":
            args = ["kickstart", "-k", target]
        case "remove":
            args = ["remove", label]
        case "load", "unload":
            guard let path = plistPath else { reply(false, "launchctl: \(action) needs a plist path"); return }
            if let error = RootOpsPolicy.validateLaunchdPlist(path) { reply(false, "launchctl: \(path): \(error)"); return }
            args = [action, path]
        default:
            reply(false, "launchctl: action not allowed")
            return
        }
        let result = ToolRunner.run("/bin/launchctl", args)
        reply(result.status == 0, result.output)
    }

    func installCLISymlink(target: String, withReply reply: @escaping (Bool, String) -> Void) {
        let linkDir = "/usr/local/bin"
        let linkPath = linkDir + "/pwarecleaner"
        guard let requirement = HelperToolDelegate.clientRequirement else { reply(false, "symlink: no requirement"); return }
        if let error = RootOpsPolicy.validateOwnAppExecutable(target, requirement: requirement) {
            reply(false, "symlink: target rejected: \(error)")
            return
        }
        let fm = FileManager.default
        var st = stat()
        if lstat(linkPath, &st) == 0 { reply(false, "symlink: \(linkPath) already exists"); return }
        do {
            if !fm.fileExists(atPath: linkDir) {
                try fm.createDirectory(atPath: linkDir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0])
            }
            try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: target)
            reply(true, "Success")
        } catch {
            reply(false, "symlink: \(error.localizedDescription)")
        }
    }

    /// Bundle identifier of the only app allowed to talk to this helper.
    private static let allowedClientIdentifier = "com.nicolasdevineau.PwareCleaner"

    /// Code signing requirement for clients: the exact app bundle identifier, signed by
    /// Apple-issued certificate for the same team as this helper. The team ID is read from
    /// the helper's own signature at runtime so it never has to be committed to the repo.
    ///
    /// A helper built for release (no get-task-allow on itself) also refuses clients that
    /// carry get-task-allow, see ClientRequirement. A Debug helper keeps accepting its Debug app.
    static let clientRequirement: String? = {
        guard let signature = ownSignature() else { return nil }
        return ClientRequirement.string(identifier: allowedClientIdentifier, teamID: signature.teamID,
                                        rejectDebuggable: !signature.isDebuggable)
    }()

    /// Team identifier of this helper's own signature, and whether it carries get-task-allow.
    private static func ownSignature() -> (teamID: String, isDebuggable: Bool)? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let isDebuggable = entitlements?["com.apple.security.get-task-allow"] as? Bool ?? false
        return (team, isDebuggable)
    }
}

// Set up and start the XPC listener.
let delegate = HelperToolDelegate()
let listener = NSXPCListener(machServiceName: "com.nicolasdevineau.PwareCleaner.PwareCleanerHelper")
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
