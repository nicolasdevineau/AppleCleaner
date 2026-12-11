//
//  FormerNameMigration.swift
//  PwareCleaner
//
//  Before PwareCleaner, the app was called AppleCleaner (former name), a name that Apple's
//  trademark guidelines do not allow. Its settings, its delete history and its command line
//  link are taken over once, at the first launch under the new name.
//

import Foundation

/// What the migration needs from UserDefaults (so that the tests can use settings in memory).
protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func bool(forKey key: String) -> Bool
}

extension UserDefaults: SettingsStore {}

enum FormerNameMigration {
    /// Bundle identifier, Application Support folder and command line link of the app under its
    /// former name.
    static let formerBundleIdentifier = "com.nicolasdevineau.AppleCleaner" // former name
    static let formerSupportFolderName = "AppleCleaner" // former name
    static let formerCLIName = "applecleaner" // former name
    static let doneKey = "migration.formerName.done"

    /// Copies the settings of the former app that are not set here. Runs only once, so that a
    /// setting changed or removed later is never brought back. Keys named after the former app
    /// (window positions of its windows) mean nothing here and are left out. Returns how many
    /// were copied.
    @discardableResult
    static func migrateDefaults(from former: [String: Any]?, to current: SettingsStore) -> Int {
        guard !current.bool(forKey: doneKey) else { return 0 }
        var copied = 0
        for (key, value) in former ?? [:]
        where key != doneKey && !key.contains(formerSupportFolderName) && current.object(forKey: key) == nil {
            current.set(value, forKey: key)
            copied += 1
        }
        current.set(true, forKey: doneKey)
        return copied
    }

    /// Copies `old` to `new` when `new` does not exist yet. The former file is left in place.
    @discardableResult
    static func migrateFile(from old: URL, to new: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return false }
        do {
            try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: old, to: new)
            return true
        } catch {
            return false
        }
    }

    /// Called first at launch, before any setting is read.
    static func run() {
        migrateDefaults(from: UserDefaults.standard.persistentDomain(forName: formerBundleIdentifier), to: UserDefaults.standard)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        migrateFile(from: support.appendingPathComponent(formerSupportFolderName).appendingPathComponent("UndoHistory.json"),
                    to: support.appendingPathComponent("PwareCleaner").appendingPathComponent("UndoHistory.json"))
    }
}
