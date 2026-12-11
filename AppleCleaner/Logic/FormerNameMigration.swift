import Foundation

enum FormerNameMigration {
    static let doneKey = "migration.formerName.done"
    static func migrateDefaults(from former: [String: Any]?, to current: UserDefaults) -> Int { 0 }
    static func migrateFile(from old: URL, to new: URL) -> Bool { false }
}
