//
//  FormerNameMigrationTests: the settings and the delete history kept under the app's former
//  name are taken over once (PwareCleaner/Logic/FormerNameMigration.swift).
//

import Foundation

startTests()
let fm = FileManager.default
let scratch = makeScratchFolder("migration")

// MARK: Settings

let suite = "migration-tests-\(UUID().uuidString)"
let current = UserDefaults(suiteName: suite)!
current.set("kept", forKey: "settings.already.set")

let former: [String: Any] = [
    "settings.general.cli": true,
    "settings.already.set": "from the former app",
    "settings.days": 90,
]
let copied = FormerNameMigration.migrateDefaults(from: former, to: current)
check(copied == 2, "settings: the 2 settings missing here are copied (got \(copied))")
check(current.bool(forKey: "settings.general.cli"), "settings: a boolean setting is taken over")
check(current.integer(forKey: "settings.days") == 90, "settings: a number setting is taken over")
check(current.string(forKey: "settings.already.set") == "kept", "settings: a setting already made here is not overwritten")
check(current.bool(forKey: FormerNameMigration.doneKey), "settings: the migration is recorded as done")

current.removeObject(forKey: "settings.general.cli")
let again = FormerNameMigration.migrateDefaults(from: former, to: current)
check(again == 0 && !current.bool(forKey: "settings.general.cli"),
      "settings: the migration runs only once (a setting removed later stays removed)")
check(FormerNameMigration.migrateDefaults(from: nil, to: UserDefaults(suiteName: suite + "-empty")!) == 0,
      "settings: no former settings, nothing copied")
UserDefaults().removePersistentDomain(forName: suite)
UserDefaults().removePersistentDomain(forName: suite + "-empty")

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
