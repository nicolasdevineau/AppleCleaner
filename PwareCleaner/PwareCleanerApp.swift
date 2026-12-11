//
//  PwareCleanerApp.swift
//  PwareCleaner
//
//  Created by Alin Lupascu on 10/31/23.
//  Modified in the PwareCleaner fork of Pearcleaner (the git history shows the changes).
//

import SwiftUI
import AppKit
import AlinFoundation

@main
struct PwareCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    //MARK: ObservedObjects
    @ObservedObject var appState = AppState.shared
    @ObservedObject private var permissionManager = PermissionManagerLocal.shared
    @ObservedObject private var helperToolManager = HelperToolManager.shared
    //MARK: StateObjects
    @StateObject var locations = Locations()
    @StateObject var fsm = FolderSettingsManager.shared
    @StateObject private var updater = Updater(owner: "nicolasdevineau", repo: "PwareCleaner")

    init() {
        //MARK: Settings and history of the app under its former name, taken over once.
        FormerNameMigration.run()

        //MARK: GUI or CLI launch mode.
        handleLaunchMode()

        //MARK: Pre-load apps data during app initialization (use streaming for fast initial load)
        let folderPaths = FolderSettingsManager.shared.folderPaths
        loadApps(folderPaths: folderPaths, useStreaming: true)

        //MARK: Pre-load volume information
        AppState.shared.loadVolumeInfo()

    }

    var body: some Scene {

        WindowGroup {
            MainWindow()
                .environmentObject(appState)
                .environmentObject(locations)
                .environmentObject(fsm)
                .environmentObject(updater)
                .environmentObject(permissionManager)

        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(appState: appState, locations: locations, fsm: fsm, updater: updater)
        }
    }
}



// MARK: - App Delegate
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false

        // Register as services provider (required for NSServices to work)
        NSApp.servicesProvider = self

        // Check permissions once at launch
        PermissionManagerLocal.shared.checkPermissions(types: [.fullDiskAccess]) { results in
            PermissionManagerLocal.shared.results = results
        }

        // Load and cleanup undo history
        Task { @MainActor in
            UndoHistoryManager.shared.cleanupStaleEntries()
        }

        ensureApplicationSupportFolderExists()

        cleanupPwareCleanerTempDirs()

        // After an update or a move, restart Sentinel from this copy of the app
        Task {
            await refreshSentinelIfStale()
        }

    }

    func applicationWillTerminate(_ notification: Notification) {}

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool {
        return false
    }

    // MARK: - Service Handler
    @objc func handleServiceRequest(_ pasteboard: NSPasteboard, userData: NSString, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        // Get file URLs from pasteboard
        guard let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !fileURLs.isEmpty else {
            printOS("Service: No valid file URLs found in pasteboard")
            return
        }

        // Process all selected .app files
        let appURLs = fileURLs.filter { $0.pathExtension == "app" }

        guard !appURLs.isEmpty else {
            printOS("Service: No .app bundles found in selection")
            return
        }

        // Open deep link for each app - DeeplinkManager will queue and process them sequentially
        for appURL in appURLs {
            if let deepLinkURL = DeepLinkURL.openApp(path: appURL.path, host: "com.nicolasdevineau.PwareCleaner") {
                NSWorkspace.shared.open(deepLinkURL)
            }
        }
    }

}
