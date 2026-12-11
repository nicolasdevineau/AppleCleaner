//
//  FormerNameMigrationTests: the settings and the delete history kept under the app's former
//  name are taken over once (PwareCleaner/Logic/FormerNameMigration.swift).
//

import Foundation

startTests()
let fm = FileManager.default
let scratch = makeScratchFolder("migration")

// MARK: Settings

/// Settings kept in memory: the test must not create preference files in ~/Library/Preferences
/// (they would show up as orphaned files).
final class MemorySettings: SettingsStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
}

let current = MemorySettings()
current.set("kept", forKey: "settings.already.set")

let former: [String: Any] = [
    "settings.general.cli": true,
    "settings.already.set": "from the former app",
    "settings.days": 90,
    "NSWindow Frame SwiftUI.WindowGroup<AppleCleaner.MainWindow>-1-AppWindow-1": "0 0 800 600", // former name
]
let copied = FormerNameMigration.migrateDefaults(from: former, to: current)
check(copied == 2, "settings: the 2 settings missing here are copied (got \(copied))")
check(current.bool(forKey: "settings.general.cli"), "settings: a boolean setting is taken over")
check(current.object(forKey: "settings.days") as? Int == 90, "settings: a number setting is taken over")
check(current.object(forKey: "settings.already.set") as? String == "kept", "settings: a setting already made here is not overwritten")
check(!current.values.keys.contains { $0.contains("MainWindow") },
      "settings: a key named after the former app (a window of the former app) is not copied")
check(current.bool(forKey: FormerNameMigration.doneKey), "settings: the migration is recorded as done")

current.set(nil, forKey: "settings.general.cli")
let again = FormerNameMigration.migrateDefaults(from: former, to: current)
check(again == 0 && !current.bool(forKey: "settings.general.cli"),
      "settings: the migration runs only once (a setting removed later stays removed)")
check(FormerNameMigration.migrateDefaults(from: nil, to: MemorySettings()) == 0,
      "settings: no former settings, nothing copied")

// MARK: Files (delete history)

let oldFile = URL(fileURLWithPath: scratch + "/old/UndoHistory.json")
let newFile = URL(fileURLWithPath: scratch + "/new/UndoHistory.json")
try! fm.createDirectory(at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
try! Data("[1]".utf8).write(to: oldFile)
check(FormerNameMigration.migrateFile(from: oldFile, to: newFile), "history: the former history is copied")
check((try? String(contentsOf: newFile, encoding: .utf8)) == "[1]", "history: the copy has the same content")
check(fm.fileExists(atPath: oldFile.path), "history: the former file is left in place")
try! Data("[2]".utf8).write(to: newFile)
check(!FormerNameMigration.migrateFile(from: oldFile, to: newFile), "history: an existing history is not replaced")
check((try? String(contentsOf: newFile, encoding: .utf8)) == "[2]", "history: the existing history keeps its content")
check(!FormerNameMigration.migrateFile(from: URL(fileURLWithPath: scratch + "/missing.json"),
                                       to: URL(fileURLWithPath: scratch + "/other.json")),
      "history: no former history, nothing copied")

try? fm.removeItem(atPath: scratch)
finishTests()
