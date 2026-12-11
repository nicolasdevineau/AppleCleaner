import AlinFoundation
import ArgumentParser
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Main command structure
struct PearCLI: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "applecleaner",
        abstract: "Command-line interface for the AppleCleaner app",
        subcommands: [
//            Run.self,
            List.self,
            ListOrphaned.self,
            Uninstall.self,
            UninstallAll.self,
            RemoveOrphaned.self,
            Helper.self,
            AskPassword.self,
        ]
    )

    // For dependency management
    static var locations: Locations!
    static var fsm: FolderSettingsManager!

    // Set up dependencies before running commands
    static func setupDependencies(
        locations: Locations, fsm: FolderSettingsManager
    ) {
        Self.locations = locations
        Self.fsm = fsm
    }

    /// Installed apps, completely loaded before returning.
    ///
    /// `getSortedApps` waits for its workers, and the workers render the app icons with
    /// `DispatchQueue.main.sync`: called on the main thread it would deadlock. The orphan
    /// commands used to start it in the background without waiting for it, so the search
    /// ran with an empty list and the files of every installed app looked orphaned.
    /// Here the load runs in the background while the main run loop keeps serving the
    /// main queue until the list is there.
    static func loadInstalledApps() -> [AppInfo] {
        final class Loaded { var apps: [AppInfo]? }
        let result = Loaded()
        let folderPaths = PearCLI.fsm.folderPaths

        DispatchQueue.global(qos: .userInitiated).async {
            let apps = getSortedApps(paths: folderPaths, useStreaming: false)
            DispatchQueue.main.async { result.apps = apps }
        }
        while result.apps == nil {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        return result.apps ?? []
    }

    /// Orphaned files, searched against the complete list of installed apps.
    /// Stops the command if that list is empty: every file would be reported as orphaned.
    static func findOrphanedFiles() -> [URL] {
        let installedApps = loadInstalledApps()
        guard !installedApps.isEmpty else {
            printOS("Error: no installed application found in \(PearCLI.fsm.folderPaths.joined(separator: ", ")).")
            printOS("The orphaned files search needs the list of installed apps, nothing was searched.\n")
            Foundation.exit(1)
        }
        return ReversePathsSearcher(
            locations: PearCLI.locations,
            fsm: PearCLI.fsm,
            sortedApps: installedApps
        )
            .reversePathsSearchCLI()
    }

//    struct Run: ParsableCommand {
//        static var configuration = CommandConfiguration(
//            commandName: "run",
//            abstract: "Launch AppleCleaner in Debug mode to see console logs"
//        )
//
//        func run() throws {
//            printOS("AppleCleaner CLI | Launching App For Debugging:\n")
//        }
//    }

    struct List: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List application files available for uninstall at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)\n")
                Foundation.exit(1)
            }

            // Use the AppPathFinder to find paths synchronously
            let appPathFinder = AppPathFinder(appInfo: appInfo, locations: PearCLI.locations)

            // Call findPaths to get the Set of URLs
            let foundPaths = appPathFinder.findPathsCLI()

            // Print each path in the Set to the console
            for path in foundPaths {
                printOS(path.path)
            }

            printOS("\nFound \(foundPaths.count) application files.\n")
            Foundation.exit(0)
        }
    }

    struct ListOrphaned: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "list-orphaned",
            abstract: "List orphaned files available for removal"
        )

        func run() throws {
            // Find orphaned files (the installed apps are loaded first, see findOrphanedFiles)
            let foundPaths = PearCLI.findOrphanedFiles()

            // Print each path in the array to the console
            for path in foundPaths {
                printOS(path.path)
            }
            printOS("\nFound \(foundPaths.count) orphaned files.\n")
            Foundation.exit(0)
        }
    }

    struct Uninstall: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "uninstall",
            abstract: "Uninstall only the application bundle at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() async throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)\n")
                Foundation.exit(1)
            }

            // Kill app before deletion
            await killApp(appId: appInfo.bundleIdentifier)

            let success = moveFilesToTrashCLI(at: [appInfo.path])

            if success {
                printOS("Application deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete application.\n")
                Foundation.exit(1)
            }
        }
    }

    struct UninstallAll: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "uninstall-all",
            abstract: "Uninstall application bundle and ALL related files at the specified path"
        )

        @Argument(help: "Path to the application")
        var path: String

        func run() async throws {
            // Convert the provided string path to a URL
            let url = URL(fileURLWithPath: path)

            // Fetch the app info and safely unwrap
            guard let appInfo = AppInfoFetcher.getAppInfo(atPath: url) else {
                printOS("Error: Invalid path or unable to fetch app info at path: \(path)")
                Foundation.exit(1)
            }

            // Use the AppPathFinder to find paths synchronously
            let appPathFinder = AppPathFinder(appInfo: appInfo, locations: PearCLI.locations)

            // Call findPaths to get the Set of URLs
            let foundPaths = appPathFinder.findPathsCLI()

            // Check if any file is protected (non-writable)
            let protectedFiles = foundPaths.filter {
                !FileManager.default.isWritableFile(atPath: $0.path)
            }

            // If protected files are found, echo message and exit
            if !protectedFiles.isEmpty && !HelperToolManager.shared.isHelperToolInstalled {
                printOS("Protected files detected. Please run this command with sudo:\n")
                printOS("sudo applecleaner uninstall-all \(path)")
                printOS("\nProtected files:\n")
                for file in protectedFiles {
                    printOS(file.path)
                }
                Foundation.exit(1)
            }

            // Kill app before deletion
            await killApp(appId: appInfo.bundleIdentifier)

            let skipped = foundPaths.filter { needsExplicitSelection($0) }
            for file in skipped {
                printOS("Skipped (personal or shared app-group folder, delete manually if needed): \(file.path)")
            }
            let success = moveFilesToTrashCLI(at: Array(excludingUserContent(foundPaths)))

            if success {
                printOS("The application and related files have been deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete some files, they might be protected or in use.\n")
                Foundation.exit(1)
            }
        }
    }

    struct RemoveOrphaned: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "remove-orphaned",
            abstract:
                "Remove ALL orphaned files (To ignore files, add them to the exception list within AppleCleaner settings)"
        )

        @Flag(name: .long, help: "Do not ask for confirmation before moving the files to the Trash")
        var yes: Bool = false

        func run() throws {

            // Find orphaned files (the installed apps are loaded first, see findOrphanedFiles)
            let foundPaths = PearCLI.findOrphanedFiles()

            if foundPaths.isEmpty {
                printOS("No orphaned files found.\n")
                Foundation.exit(0)
            }

            // Check if any file is protected (non-writable)
            let protectedFiles = foundPaths.filter {
                !FileManager.default.isWritableFile(atPath: $0.path)
            }

            // If protected files are found, echo message and exit
            if !protectedFiles.isEmpty && !HelperToolManager.shared.isHelperToolInstalled {
                printOS("Protected files detected. Please run this command with sudo:\n")
                printOS("sudo applecleaner remove-orphaned")
                printOS("\nProtected files:\n")
                for file in protectedFiles {
                    printOS(file.path)
                }
                Foundation.exit(1)
            }

            for file in foundPaths where needsExplicitSelection(file) {
                printOS("Skipped (personal or shared app-group folder, delete manually if needed): \(file.path)")
            }
            let filesToDelete = Array(excludingUserContent(foundPaths)).sorted { $0.path < $1.path }

            if filesToDelete.isEmpty {
                printOS("Nothing to remove.\n")
                Foundation.exit(0)
            }

            // Show what is about to be removed and ask before doing it
            for file in filesToDelete {
                printOS(file.path)
            }
            if !yes {
                guard isatty(STDIN_FILENO) != 0 else {
                    printOS("\nRefusing to remove \(filesToDelete.count) orphaned files without confirmation.")
                    printOS("Check the list above, then run again with --yes.\n")
                    Foundation.exit(1)
                }
                print("\nMove these \(filesToDelete.count) orphaned files to the Trash? [y/N] ", terminator: "")
                fflush(stdout)
                let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard answer == "y" || answer == "yes" else {
                    printOS("Cancelled, nothing was removed.\n")
                    Foundation.exit(1)
                }
            }

            let success = moveFilesToTrashCLI(at: filesToDelete)
            if success {
                printOS("Orphaned files have been deleted successfully.\n")
                Foundation.exit(0)
            } else {
                printOS("Failed to delete some orphaned files.\n")
                Foundation.exit(1)
            }
        }
    }

    struct Helper: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "helper",
            abstract: "Manage privileged helper tool status"
        )

        @Argument(help: "Action: 'enable' or 'disable'. Omit to check status.")
        var action: String?

        func run() throws {
            // If no action provided, return status
            guard let action = action else {
                let semaphore = DispatchSemaphore(value: 0)
                var isEnabled = false

                Task {
                    isEnabled = await isHelperEnabled()
                    semaphore.signal()
                }

                semaphore.wait()

                let status = isEnabled ? "Enabled" : "Disabled"
                printOS(status)
                Foundation.exit(0)
            }

            // Validate action
            guard ["enable", "disable"].contains(action.lowercased()) else {
                printOS("Error: Invalid action. Use 'enable', 'disable', or omit for status.\n")
                Foundation.exit(1)
            }

            // Check current status first
            let semaphore1 = DispatchSemaphore(value: 0)
            var currentlyEnabled = false

            Task {
                currentlyEnabled = await isHelperEnabled()
                semaphore1.signal()
            }

            semaphore1.wait()

            // Pre-check before attempting operation
            if action.lowercased() == "enable" {
                if currentlyEnabled {
                    printOS("Privileged helper is already enabled.\n")
                    Foundation.exit(0)
                }
            } else {
                if !currentlyEnabled {
                    printOS("Privileged helper is already disabled.\n")
                    Foundation.exit(0)
                }
            }

            // Proceed with enable/disable operation
            let semaphore2 = DispatchSemaphore(value: 0)
            var operationSuccess = false
            var errorMessage: String?

            Task {
                if action.lowercased() == "enable" {
                    await HelperToolManager.shared.manageHelperTool(action: .install)
                    operationSuccess = await isHelperEnabled()

                    if !operationSuccess {
                        errorMessage = "Failed to enable privileged helper"
                    }
                } else {
                    await HelperToolManager.shared.manageHelperTool(action: .uninstall)
                    operationSuccess = !(await isHelperEnabled())

                    if !operationSuccess {
                        errorMessage = "Failed to disable privileged helper"
                    }
                }
                semaphore2.signal()
            }

            // Wait for async operation to complete
            semaphore2.wait()

            if operationSuccess {
                if action.lowercased() == "enable" {
                    printOS("Privileged helper enabled successfully.\n")
                } else {
                    printOS("Privileged helper disabled successfully.\n")
                }
                Foundation.exit(0)
            } else {
                printOS("Error: \(errorMessage ?? "Unknown error occurred")\n")
                Foundation.exit(1)
            }
        }

        // Helper function to check if privileged helper is enabled
        private func isHelperEnabled() async -> Bool {
            let result = await HelperToolManager.shared.whoAmI(skipHelperCheck: true)
            return result.0 && result.1.trimmingCharacters(in: .whitespacesAndNewlines) == "root"
        }
    }

    struct AskPassword: ParsableCommand {
        static var configuration = CommandConfiguration(
            commandName: "ask-password",
            abstract: "Display password prompt for sudo operations",
            shouldDisplay: false
        )

        @Option(name: .long, help: .hidden)
        var message: String = "Homebrew is requesting your password to perform a privileged action"

        func run() throws {
            // Check keychain first
            if let cached = KeychainPasswordManager.shared.retrievePassword() {
                print(cached)
                Darwin.exit(0)
            }

            // Not cached, get fresh password
            guard let password = obtainPassword() else {
                Darwin.exit(1)
            }

            // Save to keychain (uses user-configured timeout from settings)
            KeychainPasswordManager.shared.savePassword(password)

            // Print and exit immediately
            print(password)
            Darwin.exit(0)
        }

        // MARK: - Obtain Password
        private func obtainPassword() -> String? {
            // Check if AppleCleaner main app is running
            let runningApps = NSWorkspace.shared.runningApplications
            let applecleanerRunning = runningApps.contains { app in
                app.bundleIdentifier == "com.nicolasdevineau.AppleCleaner" &&
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }

            if applecleanerRunning {
                return requestPasswordFromMainApp()
            } else {
                _ = NSApplication.shared
                return Self.showPasswordDialog(message: message)
            }
        }

        // MARK: - Request Password from Main App
        private func requestPasswordFromMainApp() -> String? {
            let center = DistributedNotificationCenter.default()
            let requestId = UUID().uuidString
            var receivedPassword: String?
            let semaphore = DispatchSemaphore(value: 0)

            let observerQueue = OperationQueue()
            let observer = center.addObserver(
                forName: NSNotification.Name("com.nicolasdevineau.AppleCleaner.passwordResponse"),
                object: nil,
                queue: observerQueue
            ) { notification in
                if let userInfo = notification.userInfo,
                   let responseId = userInfo["requestId"] as? String,
                   responseId == requestId {
                    receivedPassword = userInfo["password"] as? String
                    semaphore.signal()
                }
            }

            center.postNotificationName(
                NSNotification.Name("com.nicolasdevineau.AppleCleaner.passwordRequest"),
                object: nil,
                userInfo: [
                    "requestId": requestId,
                    "message": message
                ],
                deliverImmediately: true
            )

            let timeout = DispatchTime.now() + .seconds(60)
            if semaphore.wait(timeout: timeout) == .success {
                center.removeObserver(observer)
                return receivedPassword?.isEmpty == false ? receivedPassword : nil
            } else {
                center.removeObserver(observer)
                return nil
            }
        }

        // MARK: - Show Password Dialog
        private static func showPasswordDialog(message: String) -> String? {
            let alert = NSAlert()
            alert.messageText = "AppleCleaner"
            alert.informativeText = message
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

            let secureTextField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            secureTextField.placeholderString = "Password"
            alert.accessoryView = secureTextField
            alert.window.initialFirstResponder = secureTextField

            NSApp.activate(ignoringOtherApps: true)

            let response = alert.runModal()

            if response == .alertFirstButtonReturn {
                let password = secureTextField.stringValue
                return password.isEmpty ? nil : password
            }

            return nil
        }
    }
}
