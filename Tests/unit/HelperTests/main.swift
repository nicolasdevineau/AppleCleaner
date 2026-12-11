//
//  HelperTests: path policy, descriptor-based moves and bundle thinning of the root helper
//  (AppleCleanerHelper/HelperPolicy.swift and SecureFileOps.swift). Runs without privileges
//  in a scratch folder: a folder of the scratch area plays the part of the user's Trash.
//

import Foundation
import Security

startTests()
let fm = FileManager.default
let scratch = makeScratchFolder("helper")
let trash = scratch + "/trash"
let dataDir = scratch + "/data"
let outside = scratch + "/outside"
for dir in [trash, dataDir, outside] { try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }

func write(_ text: String, to path: String) { try! Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
func exists(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 }

let insideTrash: (String) -> Bool = { $0.hasPrefix(trash + "/") }
let rules = MoveRules(
    validateMove: { source, destination in
        insideTrash(source) || insideTrash(destination) ? nil : "neither source nor destination is inside the Trash"
    },
    validateTrashPath: { insideTrash($0) ? nil : "not inside the Trash" },
    isInsideTrash: insideTrash
)
var journal: [String: TrashJournal.Entry] = [:]

// MARK: Path policy (pure)

check(HelperPathPolicy.basicCheck("/private/var/db/receipts/x.bom") != nil, "policy: /private/var/db is protected")
check(HelperPathPolicy.basicCheck("/Users/someone") != nil, "policy: a home folder is protected")
check(HelperPathPolicy.basicCheck("/Applications/../etc/hosts") != nil, "policy: a path with .. is refused")
check(HelperPathPolicy.basicCheck("relative/path") != nil, "policy: a relative path is refused")
check(HelperPathPolicy.basicCheck("/Applications/Some.app") == nil, "policy: an app in /Applications is acceptable")
check(HelperPathPolicy.isInsideUserTrash("/Users/a/.Trash/x"), "policy: /Users/a/.Trash/x is in a Trash")
check(!HelperPathPolicy.isInsideUserTrash("/Users/a/.Trash"), "policy: the Trash folder itself is not an item of it")
check(!HelperPathPolicy.isInsideUserTrash("/Users/a/.Trashes/x"), "policy: a look-alike folder is not a Trash")
check(HelperPathPolicy.validateAppBundle("/Applications/Some.app") == nil, "policy: an app bundle may be thinned")
check(HelperPathPolicy.validateAppBundle("/Applications/Folder") != nil, "policy: a folder that is not an app may not be thinned")
check(HelperPathPolicy.validateAppBundle("/System/Applications/Chess.app") != nil, "policy: a system app may not be thinned")

// MARK: Real paths

let home = NSHomeDirectory()
check(OpenDirectory.open(home)?.path == home, "real path: the home folder is reported as \(home) (got \(OpenDirectory.open(home)?.path ?? "nil"))")
check(OpenDirectory.open("/Applications", access: .list)?.path == "/Applications", "real path: /Applications is reported as such")
check(OpenDirectory.open("/var")?.path == "/private/var", "real path: /var is reported as /private/var")
check(OpenDirectory.open("/var", refusingLinkAsLastComponent: true) == nil, "real path: a link as last component can be refused")

// MARK: Moves

// 1. A plain move into the Trash, with the folder created for it.
write("a", to: dataDir + "/a.txt")
var result = SecureMover.moveItems(sources: [dataDir + "/a.txt"], destinations: [trash + "/bundle_1/a.txt"],
                                   createDirectory: trash + "/bundle_1", removeEmptyDirectory: nil,
                                   rules: rules, journal: &journal)
check(result.success, "move: a file goes into the Trash (\(result.message))")
check(!exists(dataDir + "/a.txt") && exists(trash + "/bundle_1/a.txt"), "move: the file is in the Trash folder and no longer at its place")
check(journal[trash + "/bundle_1/a.txt"]?.original == dataDir + "/a.txt", "move: the journal remembers where it came from")

// 2. Putting it back anywhere else than its original place is refused.
result = SecureMover.moveItems(sources: [trash + "/bundle_1/a.txt"], destinations: [outside + "/a.txt"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success && exists(trash + "/bundle_1/a.txt") && !exists(outside + "/a.txt"),
      "restore: refused to a place the item did not come from")

// 3. An item swapped in the Trash for another file is not put back.
try! fm.moveItem(atPath: trash + "/bundle_1/a.txt", toPath: trash + "/bundle_1/a-real.txt")
write("impostor", to: trash + "/bundle_1/a.txt")
result = SecureMover.moveItems(sources: [trash + "/bundle_1/a.txt"], destinations: [dataDir + "/a.txt"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success && !exists(dataDir + "/a.txt"), "restore: refused when the item in the Trash was replaced")
try! fm.removeItem(atPath: trash + "/bundle_1/a.txt")
try! fm.moveItem(atPath: trash + "/bundle_1/a-real.txt", toPath: trash + "/bundle_1/a.txt")

// 4. The real item goes back to its place, and the emptied folder is removed.
result = SecureMover.moveItems(sources: [trash + "/bundle_1/a.txt"], destinations: [dataDir + "/a.txt"],
                               createDirectory: nil, removeEmptyDirectory: trash + "/bundle_1",
                               rules: rules, journal: &journal)
check(result.success, "restore: the item goes back where it came from (\(result.message))")
check(exists(dataDir + "/a.txt") && !exists(trash + "/bundle_1"), "restore: file back, emptied Trash folder removed")
check(journal[trash + "/bundle_1/a.txt"] == nil, "restore: the journal entry is gone")

// 5. A symbolic link planted in the Trash must not lead the move outside of it.
try! fm.createSymbolicLink(atPath: trash + "/evil", withDestinationPath: outside)
write("b", to: dataDir + "/b.txt")
result = SecureMover.moveItems(sources: [dataDir + "/b.txt"], destinations: [trash + "/evil/b.txt"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success, "symlink: a move through a link in the Trash is refused")
check(exists(dataDir + "/b.txt") && !exists(outside + "/b.txt"), "symlink: nothing landed outside the Trash")

// 6. Same for the folder to create and the folder to remove.
result = SecureMover.moveItems(sources: [dataDir + "/b.txt"], destinations: [trash + "/evil/new/b.txt"],
                               createDirectory: trash + "/evil/new", removeEmptyDirectory: nil,
                               rules: rules, journal: &journal)
check(!result.success && !exists(outside + "/new"), "symlink: no folder is created outside the Trash")
try! fm.createDirectory(atPath: outside + "/victim", withIntermediateDirectories: true)
result = SecureMover.moveItems(sources: [dataDir + "/b.txt"], destinations: [trash + "/bundle_2/b.txt"],
                               createDirectory: trash + "/bundle_2", removeEmptyDirectory: trash + "/evil/victim",
                               rules: rules, journal: &journal)
check(!result.success && exists(outside + "/victim"), "symlink: no folder is removed outside the Trash")
check(exists(dataDir + "/b.txt") && !exists(trash + "/bundle_2"), "refusal: nothing was moved and the created folder was removed again")

// 7. The whole Trash replaced by a link.
let fakeTrash = scratch + "/trash-link"
try! fm.createSymbolicLink(atPath: fakeTrash, withDestinationPath: outside)
let linkRules = MoveRules(
    validateMove: { s, d in s.hasPrefix(fakeTrash + "/") || d.hasPrefix(fakeTrash + "/") ? nil : "neither in the Trash" },
    validateTrashPath: { $0.hasPrefix(fakeTrash + "/") ? nil : "not inside the Trash" },
    isInsideTrash: { $0.hasPrefix(fakeTrash + "/") }
)
result = SecureMover.moveItems(sources: [dataDir + "/b.txt"], destinations: [fakeTrash + "/b.txt"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: linkRules, journal: &journal)
check(!result.success && exists(dataDir + "/b.txt") && !exists(outside + "/b.txt"),
      "symlink: a Trash folder that is itself a link is refused")

// 8. A source reached through a link is recorded under its real path.
try! fm.createSymbolicLink(atPath: scratch + "/data-link", withDestinationPath: dataDir)
write("c", to: dataDir + "/c.txt")
result = SecureMover.moveItems(sources: [scratch + "/data-link/c.txt"], destinations: [trash + "/bundle_3/c.txt"],
                               createDirectory: trash + "/bundle_3", removeEmptyDirectory: nil,
                               rules: rules, journal: &journal)
check(result.success && journal[trash + "/bundle_3/c.txt"]?.original == dataDir + "/c.txt",
      "real path: the journal holds the real place of the source (\(result.message))")

// 9. An item that is a symbolic link is moved itself, its target stays.
write("target", to: dataDir + "/target.txt")
try! fm.createSymbolicLink(atPath: dataDir + "/shortcut", withDestinationPath: dataDir + "/target.txt")
result = SecureMover.moveItems(sources: [dataDir + "/shortcut"], destinations: [trash + "/bundle_3/shortcut"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(result.success && exists(trash + "/bundle_3/shortcut") && exists(dataDir + "/target.txt") && !exists(dataDir + "/shortcut"),
      "link item: the link is moved, its target is not (\(result.message))")

// 10. An existing destination is never overwritten.
write("new", to: dataDir + "/c.txt")
result = SecureMover.moveItems(sources: [dataDir + "/c.txt"], destinations: [trash + "/bundle_3/c.txt"],
                               createDirectory: nil, removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success && fm.contents(atPath: trash + "/bundle_3/c.txt") == Data("c".utf8) && exists(dataDir + "/c.txt"),
      "overwrite: an existing item in the Trash is kept")

// 11. Malformed requests.
result = SecureMover.moveItems(sources: [dataDir + "/c.txt"], destinations: [], createDirectory: nil,
                               removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success, "request: sources and destinations of different lengths are refused")
result = SecureMover.moveItems(sources: ["data/c.txt"], destinations: [trash + "/x"], createDirectory: nil,
                               removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success, "request: a relative path is refused")
result = SecureMover.moveItems(sources: [dataDir + "/c.txt"], destinations: [outside + "/c.txt"], createDirectory: nil,
                               removeEmptyDirectory: nil, rules: rules, journal: &journal)
check(!result.success && exists(dataDir + "/c.txt"), "request: a move that does not involve the Trash is refused")

// MARK: Bundle thinning

let app = scratch + "/Fake.app"
try! fm.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
try! fm.createDirectory(atPath: app + "/Contents/Frameworks", withIntermediateDirectories: true)
try! fm.createDirectory(atPath: app + "/Contents/Resources", withIntermediateDirectories: true)
let fat = standardFatBinary()
let thin = Data(nativeSliceContent)
try! fat.write(to: URL(fileURLWithPath: app + "/Contents/MacOS/tool"))
try! fat.write(to: URL(fileURLWithPath: app + "/Contents/Frameworks/lib.dylib"))
write("plain text", to: app + "/Contents/Resources/readme.txt")
// Two ways out of the bundle that must not be taken as root:
try! fat.write(to: URL(fileURLWithPath: outside + "/linked-tool"))
try! fm.createSymbolicLink(atPath: app + "/Contents/MacOS/symlinked", withDestinationPath: outside + "/linked-tool")
try! fat.write(to: URL(fileURLWithPath: outside + "/hardlinked-tool"))
try! fm.linkItem(atPath: outside + "/hardlinked-tool", toPath: app + "/Contents/MacOS/hardlinked")
try! fm.createDirectory(atPath: outside + "/dir", withIntermediateDirectories: true)
try! fat.write(to: URL(fileURLWithPath: outside + "/dir/tool"))
try! fm.createSymbolicLink(atPath: app + "/Contents/PlugIns", withDestinationPath: outside + "/dir")

let scratchBundlePolicy: (String) -> String? = { $0.hasSuffix(".app") && $0.hasPrefix(scratch + "/") ? nil : "not an app of the scratch folder" }

var thinning = SecureThinner.thinBundle(atPath: app, validate: scratchBundlePolicy)
check(thinning.error == nil && thinning.thinned == 2, "thinning: the two universal binaries of the bundle are thinned (\(thinning.thinned), \(thinning.error ?? "no error"))")
check(fm.contents(atPath: app + "/Contents/MacOS/tool") == thin && fm.contents(atPath: app + "/Contents/Frameworks/lib.dylib") == thin,
      "thinning: both hold the native slice only")
check(fm.contents(atPath: app + "/Contents/Resources/readme.txt") == Data("plain text".utf8), "thinning: other files are untouched")
check(fm.contents(atPath: outside + "/linked-tool") == fat, "thinning: a file behind a symbolic link is untouched")
check(fm.contents(atPath: outside + "/hardlinked-tool") == fat, "thinning: a file with a second hard link is untouched")
check(fm.contents(atPath: outside + "/dir/tool") == fat, "thinning: a folder behind a symbolic link is not entered")

try! fat.write(to: URL(fileURLWithPath: app + "/Contents/MacOS/tool"))
try! fm.createSymbolicLink(atPath: scratch + "/Link.app", withDestinationPath: app)
thinning = SecureThinner.thinBundle(atPath: scratch + "/Link.app", validate: scratchBundlePolicy)
check(thinning.error != nil && fm.contents(atPath: app + "/Contents/MacOS/tool") == fat, "thinning: a bundle path that is a symbolic link is refused")
thinning = SecureThinner.thinBundle(atPath: scratch + "/data-link", validate: scratchBundlePolicy)
check(thinning.error != nil, "thinning: a path refused by the policy is not opened")
thinning = SecureThinner.thinBundle(atPath: app, validate: { _ in "refused" })
check(thinning.error != nil && fm.contents(atPath: app + "/Contents/MacOS/tool") == fat, "thinning: the policy is applied to the real path")

// MARK: Client requirement

for rejectDebuggable in [false, true] {
    let text = ClientRequirement.string(identifier: "com.example.App", teamID: "ABCDE12345", rejectDebuggable: rejectDebuggable)
    var requirement: SecRequirement?
    let status = SecRequirementCreateWithString(text as CFString, [], &requirement)
    check(status == errSecSuccess && requirement != nil, "requirement: the system accepts the text (rejectDebuggable \(rejectDebuggable)): \(text)")
    check(text.contains("\"com.example.App\"") && text.contains("\"ABCDE12345\""), "requirement: it names the identifier and the team")
    check(text.contains("get-task-allow") == rejectDebuggable, "requirement: debuggable clients are refused only when asked")
}

try? fm.removeItem(atPath: scratch)
// MARK: Journal kept under the former name (AppleCleanerHelper, former name)

do {
    let current = scratch + "/journal-current.plist"
    let former = scratch + "/journal-former.plist"
    let formerRaw = ["/Users/a/.Trash/x": ["original": "/Applications/X.app", "fileID": "1:2"]]
    try! PropertyListSerialization.data(fromPropertyList: formerRaw, format: .binary, options: 0)
        .write(to: URL(fileURLWithPath: former))
    let taken = TrashJournal.load(file: current, formerFile: former)
    check(taken["/Users/a/.Trash/x"] == TrashJournal.Entry(original: "/Applications/X.app", fileID: "1:2"),
          "journal: without its own journal the helper reads the one kept under the former name")
    let currentRaw = ["/Users/a/.Trash/y": ["original": "/Applications/Y.app", "fileID": "3:4"]]
    try! PropertyListSerialization.data(fromPropertyList: currentRaw, format: .binary, options: 0)
        .write(to: URL(fileURLWithPath: current))
    let own = TrashJournal.load(file: current, formerFile: former)
    check(own.count == 1 && own["/Users/a/.Trash/y"] != nil,
          "journal: once it has its own journal the former one is ignored")
    check(TrashJournal.load(file: scratch + "/none1", formerFile: scratch + "/none2").isEmpty,
          "journal: no journal at all gives an empty journal")
}

finishTests()
