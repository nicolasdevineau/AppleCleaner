//
//  HelperToolManager.swift
//  AppleCleaner
//
//  Created by Alin Lupascu on 3/14/25.
//

import ServiceManagement
import AlinFoundation

extension Notification.Name {
    static let helperRequired = Notification.Name("helperRequired")
}

@objc(HelperToolProtocol)
public protocol HelperToolProtocol {
    /// Returns the effective user name of the helper ("root" when it works). Replaces the old
    /// free-form `runCommand` (bash as root), which has been removed.
    func whoAmI(withReply reply: @escaping (Bool, String) -> Void)
    /// Output of `launchctl list` run as root (system domain services). Read-only.
    func listSystemServices(withReply reply: @escaping (Bool, String) -> Void)
    func runThinning(atPath: String, withReply reply: @escaping (Bool, String) -> Void)
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void)
    /// Moves files to or from the user's Trash without a shell. Every move must have its
    /// source or its destination inside a `/Users/<name>/.Trash` folder.
    /// `createDirectory` / `removeEmptyDirectory` must also be inside a Trash folder.
    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?, withReply reply: @escaping (Bool, String) -> Void)
    /// Runs /bin/launchctl with a fixed action. `action`: bootout, enable, disable, kickstart,
    /// remove (label based) or load, unload (root-owned plist in [/System]/Library/LaunchDaemons|LaunchAgents).
    /// `domain`: "system", "gui/<uid>" or "user/<uid>".
    func launchctl(action: String, domain: String, label: String, plistPath: String?, withReply reply: @escaping (Bool, String) -> Void)
    /// Sends a signal with /usr/bin/pkill. `signal`: HUP, INT, QUIT, KILL, TERM, USR1, USR2 or 1-31.
    func signalProcesses(signal: String, pattern: String, matchFullCommandLine: Bool, withReply reply: @escaping (Bool, String) -> Void)
    /// Unloads a kernel extension by bundle identifier.
    func unloadKext(bundleID: String, withReply reply: @escaping (Bool, String) -> Void)
    /// `pkgutil --forget <packageID>`.
    func forgetPackage(packageID: String, withReply reply: @escaping (Bool, String) -> Void)
    /// Creates /usr/local/bin/applecleaner -> `target`. `target` must be the executable of an
    /// app bundle signed like the allowed client (same identifier and team).
    func installCLISymlink(target: String, withReply reply: @escaping (Bool, String) -> Void)
}

enum HelperToolAction {
    case none      // Only check status
    case install   // Install the helper tool
    case uninstall // Uninstall the helper tool
    case reinstall // Uninstall then reinstall (fixes desync)
}

class HelperToolManager: ObservableObject {
    static let shared = HelperToolManager()
    private var helperConnection: NSXPCConnection?
    let helperToolIdentifier = "com.nicolasdevineau.AppleCleaner.AppleCleanerHelper"
    @Published var isHelperToolInstalled: Bool = false
    @Published var message: String = String(localized: "Checking...")
    @Published var isInitialCheckComplete: Bool = false
    var status: String {
        return isHelperToolInstalled ? String(localized:"Enabled") : String(localized:"Disabled")
    }

    var shouldShowHelperBadge: Bool {
        return isInitialCheckComplete && !isHelperToolInstalled
    }

    // Trigger overlay when operation fails due to missing helper
    func triggerHelperRequiredAlert() {
        NotificationCenter.default.post(name: .helperRequired, object: nil)
    }

    init() {
        Task {
            await manageHelperTool()
        }
    }

    // Function to manage the helper tool installation/uninstallation
    func manageHelperTool(action: HelperToolAction = .none) async {
        let plistName = "\(helperToolIdentifier).plist"
        let service = SMAppService.daemon(plistName: plistName)
        var occurredError: NSError?

        // Perform install/uninstall actions if specified
        switch action {
        case .install:
            // Pre-check before registering
            switch service.status {
            case .requiresApproval:
                updateOnMain {
                    self.message = String(localized: "Registered but requires enabling in System Settings > Login Items.")
                }
                SMAppService.openSystemSettingsLoginItems()
            case .enabled:
                // Verify the helper actually works (same desync check as .none action)
                let whoamiResult = await whoAmI(skipHelperCheck: true)
                let isRoot = whoamiResult.0 && whoamiResult.1.trimmingCharacters(in: .whitespacesAndNewlines) == "root"

                if !isRoot {
                    // Desync detected - helper claims enabled but doesn't work
                    printOS("Helper desync detected during install attempt, attempting auto-recovery...")
                    updateOnMain {
                        self.message = String(localized: "Service desynced, attempting recovery...")
                    }

                    // Recursively call with reinstall action
                    await manageHelperTool(action: .reinstall)
                    return // Exit early, reinstall will handle status updates
                }

                // Helper verified working
                updateOnMain {
                    self.message = String(localized: "Service is already enabled.")
                }
            default:
                do {
                    try service.register()
                    if service.status == .requiresApproval {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                } catch let nsError as NSError {
                    occurredError = nsError
                    if nsError.code == 1 { // Operation not permitted
                        updateOnMain {
                            self.message = String(localized: "Permission required. Enable in System Settings > Login Items.")
                        }
                        SMAppService.openSystemSettingsLoginItems()
                    } else {
                        updateOnMain {
                            self.message = String(localized: "Installation failed: \(nsError.localizedDescription)")
                        }
                        printOS("Failed to register helper: \(nsError.localizedDescription)")
                    }

                }
            }

        case .uninstall:
            do {
                try await service.unregister()
                // Close any existing connection
                helperConnection?.invalidate()
                helperConnection = nil
            } catch let nsError as NSError {
                occurredError = nsError
                printOS("Failed to unregister helper: \(nsError.localizedDescription)")
            }

        case .reinstall:
            // Uninstall first
            do {
                try await service.unregister()
                helperConnection?.invalidate()
                helperConnection = nil
            } catch let nsError as NSError {
                printOS("Reinstall: Failed to unregister: \(nsError.localizedDescription)")
            }

            // Small delay to ensure launchd processes the unregister
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds

            // Then install
            do {
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } catch let nsError as NSError {
                occurredError = nsError
                printOS("Reinstall: Failed to register: \(nsError.localizedDescription)")
            }

        case .none:
            break
        }

        await updateStatusMessages(with: service, occurredError: occurredError)
        let isEnabled = (service.status == .enabled)
        //        let whoamiResult = await whoAmI(skipHelperCheck: true)
        //        let isRoot = whoamiResult.0 && whoamiResult.1.trimmingCharacters(in: .whitespacesAndNewlines) == "root"
        updateOnMain {
            self.isHelperToolInstalled = isEnabled// && isRoot
            self.isInitialCheckComplete = true
        }
    }

    // Function to open Settings > Login Items
    func openSMSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Asks the helper who it runs as ("root" when it works). Used for the desync check.
    func whoAmI(skipHelperCheck: Bool = false) async -> (Bool, String) {
        if !skipHelperCheck && !isHelperToolInstalled {
            return (false, "XPC: Helper tool is not installed")
        }
        guard let connection = getConnection() else {
            return (false, "XPC: Connection not available")
        }
        return await withCheckedContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                continuation.resume(returning: (false, "XPC: Connection error: \(error.localizedDescription)"))
            }) as? HelperToolProtocol else {
                continuation.resume(returning: (false, "XPC: Failed to get remote object"))
                return
            }
            proxy.whoAmI { success, output in continuation.resume(returning: (success, output)) }
        }
    }

    // Function to run privileged thinning on apps owned by root
    func runThinning(atPath path: String) async -> (Bool, String) {
        guard let connection = getConnection() else {
            return (false, "XPC: No helper connection")
        }

        return await withCheckedContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                continuation.resume(returning: (false, "XPC: Error: \(error.localizedDescription)"))
            }) as? HelperToolProtocol else {
                continuation.resume(returning: (false, "XPC: Proxy failure"))
                return
            }

            proxy.runThinning(atPath: path) { success, output in
                continuation.resume(returning: (success, output))
            }
        }
    }
    
    // Function to run privileged bundle thinning on entire app bundles
    func runBundleThinning(bundlePath path: String) async -> (Bool, String, [String: UInt64]) {
        guard let connection = getConnection() else {
            return (false, "XPC: No helper connection", [:])
        }

        return await withCheckedContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                continuation.resume(returning: (false, "XPC: Error: \(error.localizedDescription)", [:]))
            }) as? HelperToolProtocol else {
                continuation.resume(returning: (false, "XPC: Proxy failure", [:]))
                return
            }

            proxy.runBundleThinning(bundlePath: path) { success, output, sizes in
                continuation.resume(returning: (success, output, sizes))
            }
        }
    }


    // Typed, shell-free file moves to/from the Trash (see HelperToolProtocol.moveItems)
    func moveItems(sources: [String], destinations: [String], createDirectory: String?, removeEmptyDirectory: String?) async -> (Bool, String) {
        guard isHelperToolInstalled else {
            return (false, "XPC: Helper tool is not installed")
        }
        guard let connection = getConnection() else {
            return (false, "XPC: Connection not available")
        }

        return await withCheckedContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                continuation.resume(returning: (false, "XPC: Connection error: \(error.localizedDescription)"))
            }) as? HelperToolProtocol else {
                continuation.resume(returning: (false, "XPC: Failed to get remote object"))
                return
            }

            proxy.moveItems(sources: sources, destinations: destinations, createDirectory: createDirectory, removeEmptyDirectory: removeEmptyDirectory) { success, output in
                continuation.resume(returning: (success, output))
            }
        }
    }

    // MARK: - Typed system operations (see HelperToolProtocol)

    /// Calls the helper with a reply of (Bool, String). Fails if the helper is not installed.
    private func callHelper(_ body: @escaping (HelperToolProtocol, @escaping (Bool, String) -> Void) -> Void) async -> (Bool, String) {
        guard isHelperToolInstalled else { return (false, "XPC: Helper tool is not installed") }
        guard let connection = getConnection() else { return (false, "XPC: Connection not available") }
        return await withCheckedContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                continuation.resume(returning: (false, "XPC: Connection error: \(error.localizedDescription)"))
            }) as? HelperToolProtocol else {
                continuation.resume(returning: (false, "XPC: Failed to get remote object"))
                return
            }
            body(proxy) { success, output in continuation.resume(returning: (success, output)) }
        }
    }

    func listSystemServices() async -> (Bool, String) {
        await callHelper { $0.listSystemServices(withReply: $1) }
    }

    func launchctl(action: String, domain: String, label: String, plistPath: String? = nil) async -> (Bool, String) {
        await callHelper { $0.launchctl(action: action, domain: domain, label: label, plistPath: plistPath, withReply: $1) }
    }

    func signalProcesses(signal: String, pattern: String, matchFullCommandLine: Bool) async -> (Bool, String) {
        await callHelper { $0.signalProcesses(signal: signal, pattern: pattern, matchFullCommandLine: matchFullCommandLine, withReply: $1) }
    }

    func unloadKext(bundleID: String) async -> (Bool, String) {
        await callHelper { $0.unloadKext(bundleID: bundleID, withReply: $1) }
    }

    func forgetPackage(packageID: String) async -> (Bool, String) {
        await callHelper { $0.forgetPackage(packageID: packageID, withReply: $1) }
    }

    func installCLISymlink(target: String) async -> (Bool, String) {
        await callHelper { $0.installCLISymlink(target: target, withReply: $1) }
    }

    // Create/reuse XPC connection
    private func getConnection() -> NSXPCConnection? {
        if let connection = helperConnection {
            return connection
        }
        let connection = NSXPCConnection(machServiceName: helperToolIdentifier, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperToolProtocol.self)
        connection.invalidationHandler = { [weak self] in
            self?.helperConnection = nil
        }
        connection.resume()
        helperConnection = connection
        return connection
    }



    // Helper to update helper status messages
    func updateStatusMessages(with service: SMAppService, occurredError: NSError?) async {
        if let nsError = occurredError {
            switch nsError.code {
            case kSMErrorAlreadyRegistered:
                updateOnMain {
                    self.message = String(localized: "Service is already registered and enabled.")
                }
            case kSMErrorLaunchDeniedByUser:
                updateOnMain {
                    self.message = String(localized: "User denied permission. Enable in System Settings > Login Items.")
                }
            case kSMErrorInvalidSignature:
                updateOnMain {
                    self.message = String(localized: "Invalid signature, ensure proper signing on the application and helper tool.")
                }
            case 1:
                updateOnMain {
                    self.message = String(localized: "Authorization required in Settings > Login Items > \(Bundle.main.name).app.")
                }
            default:
                updateOnMain {
                    self.message = String(localized: "Operation failed: \(nsError.localizedDescription)")
                }
            }
        } else {
            switch service.status {
            case .notRegistered:
                updateOnMain {
                    self.message = String(localized: "Service hasn't been registered. You may register it now.")
                }
            case .enabled:
                let whoamiResult = await whoAmI(skipHelperCheck: true)
                let isRoot = whoamiResult.0 && whoamiResult.1.trimmingCharacters(in: .whitespacesAndNewlines) == "root"

                if !isRoot {
                    // Desync detected - try reinstall first, then nuclear reset
                    updateOnMain {
                        self.message = String(localized: "Service desynced, attempting recovery...")
                    }

                    // Try standard reinstall first
                    await manageHelperTool(action: .reinstall)

                    return // Exit early, operations will handle status updates
                }

                updateOnMain {
                    self.message = String(localized: "Service successfully registered and eligible to run.")
                }
            case .requiresApproval:
                updateOnMain {
                    self.message = String(localized: "Service registered but requires user approval in Settings > Login Items > \(Bundle.main.name).app.")
                }
            case .notFound:
                updateOnMain {
                    self.message = String(localized: "Service is not installed.")
                }
            @unknown default:
                updateOnMain {
                    self.message = String(localized: "Unknown service status (\(service.status.rawValue)).")
                }
            }
        }
    }

    // MARK: - Nuclear Reset

    /// Nuclear reset: Reset BTM (Background Task Management) database to clear desynced helper registrations
    /// This is a last-resort fix for when SMAppService becomes desynced during development
    /// PREREQUISITE: User must manually disable helper in System Settings > Login Items first in certain cases
    /// Uses AlinFoundation's performPrivilegedCommands() which prompts for password
    func nuclearResetHelper() async -> Bool {
        printOS("Starting nuclear reset of helper tool...")

        updateOnMain {
            self.message = String(localized: "Resetting BTM database...")
        }

        // Execute sfltool resetbtm to clear Background Task Management database
        // NOTE: This only works if user has disabled the service in System Settings first
        let (success, output) = performPrivilegedCommands(commands: "sfltool resetbtm")

        if success {
            printOS("BTM reset succeeded")

            // Invalidate XPC connection
            helperConnection?.invalidate()
            helperConnection = nil

            updateOnMain {
                self.message = String(localized: "BTM reset complete. Please reinstall helper.")
                self.isHelperToolInstalled = false
            }

            return true
        } else {
            printOS("BTM reset failed: \(output)")
            updateOnMain {
                self.message = String(localized: "BTM reset failed: \(output)")
            }
            return false
        }
    }
}
