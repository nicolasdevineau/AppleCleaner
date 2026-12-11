//
//  main.swift
//  AppleCleanerSentinel
//
//  Created by Alin Lupascu on 11/9/23.
//  Modified in the AppleCleaner fork of Pearcleaner (the git history shows the changes).
//


import AppKit

/// The watcher and everything that starts or stops it stay on the main thread.
@MainActor
enum Sentinel {
    static var fileWatcher: FileWatcher?

    static func startFileWatcher() {
        // Already watching: a second watcher would report every app twice.
        guard fileWatcher == nil else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let watcher = FileWatcher(["\(home)/.Trash"])
        watcher.queue = DispatchQueue.global()
        watcher.callback = { event in
            checkApp(file: event.path)
        }
        watcher.start()
        fileWatcher = watcher
    }

    static func stopFileWatcher() {
        fileWatcher?.stop()
        fileWatcher = nil
    }

    static func setupNotificationListener() {
        // Delivered on the main queue, where the watcher lives.
        let notificationCenter = DistributedNotificationCenter.default()
        notificationCenter.addObserver(forName: Notification.Name("AppleCleaner.StartFileWatcher"), object: nil, queue: .main) { _ in
            print("Received start notification")
            MainActor.assumeIsolated { startFileWatcher() }
        }
        notificationCenter.addObserver(forName: Notification.Name("AppleCleaner.StopFileWatcher"), object: nil, queue: .main) { _ in
            print("Received stop notification")
            MainActor.assumeIsolated { stopFileWatcher() }
        }
    }

    static func run() {
        setupNotificationListener()
        startFileWatcher()
        RunLoop.main.run()
    }
}

// The program starts on the main thread.
MainActor.assumeIsolated { Sentinel.run() }


/// Called on the watcher's queue for every change in the Trash.
func checkApp(file: String) {
    let app = URL(fileURLWithPath: file)
    let appExt = app.pathExtension
    if appExt == "app" {
        if let appBundle = Bundle(url: app) {
            if appBundle.bundleIdentifier == "com.nicolasdevineau.AppleCleaner" {
                return
            } else {
                if FileManager.default.isInTrash(app) {
                    if let link = DeepLinkURL.openApp(path: file, host: "openApp") {
                        NSWorkspace.shared.open(link)
                    }
                }
            }
        } else {
            print("Error: Unable to get bundle information for \(file)")
        }
    }
}



// --- Trash Relationship ---
extension FileManager {
    public func isInTrash(_ file: URL) -> Bool {
        var relationship: URLRelationship = .other
        do {
            try getRelationship(&relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: file)
            return relationship == .contains
        } catch {
            return false
        }
    }
}
