//
//  SecureFileOps.swift
//  AppleCleanerHelper
//
//  File operations of the root helper, done through directory descriptors.
//
//  The helper runs as root on paths chosen by its client, in folders the user can write
//  (the Trash, app bundles). A check made on a path string says nothing about where the
//  path leads once a symbolic link stands in it, and the user can swap a folder for a link
//  between a check and the operation. So every operation here:
//    1. opens the folder that holds the item,
//    2. asks the kernel where that open folder really is (F_GETPATH) and applies the policy
//       to that real path, whatever links the given path went through,
//    3. acts relative to the open descriptor (renameat, mkdirat, unlinkat, openat), which
//       keeps designating the same folder whatever happens to the path afterwards.
//
//  No top-level code, so the unit checks can compile this file (see Tests/unit).
//

import Darwin
import Foundation

// MARK: - Open folders and the items in them

/// A folder held open, with the path the kernel reports for it.
final class OpenDirectory {
    let fd: Int32
    /// Real path of the folder: no symbolic link in it, whatever path was asked for.
    let path: String

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    deinit {
        close(fd)
    }

    /// How a folder is opened.
    enum Access {
        /// To reach the items in it by name (rename, create, remove, examine). Its content
        /// cannot be listed, which also asks less of the system's privacy protection of
        /// folders such as the Trash.
        case search
        /// To list its content as well.
        case list
    }

    /// O_SEARCH: (O_EXEC | O_DIRECTORY) in <sys/fcntl.h>, a compound macro Swift does not import.
    private static let searchFlags: Int32 = 0x4000_0000 | O_DIRECTORY

    /// Opens the folder at `path`. Symbolic links on the way are followed, `path` of the
    /// result says where the folder really is. With `refusingLinkAsLastComponent`, a path
    /// whose last component is a symbolic link is not opened at all.
    static func open(_ path: String, access: Access = .search, refusingLinkAsLastComponent: Bool = false) -> OpenDirectory? {
        var flags = (access == .search ? searchFlags : O_RDONLY | O_DIRECTORY) | O_CLOEXEC
        if refusingLinkAsLastComponent { flags |= O_NOFOLLOW }
        return wrap(Darwin.open(path, flags))
    }

    /// Opens a direct subfolder, refusing a symbolic link.
    func openSubdirectory(_ name: String) -> OpenDirectory? {
        guard LocatedItem.isPlainName(name) else { return nil }
        return OpenDirectory.wrap(openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
    }

    private static func wrap(_ fd: Int32) -> OpenDirectory? {
        guard fd >= 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else {
            close(fd)
            return nil
        }
        return OpenDirectory(fd: fd, path: String(cString: buffer))
    }

    /// Volume of the folder.
    var device: dev_t? {
        var info = stat()
        return fstat(fd, &info) == 0 ? info.st_dev : nil
    }

    /// Names in the folder, without "." and "..".
    func entryNames() -> [String]? {
        let copy = dup(fd)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(stream) }
        rewinddir(stream)

        var names: [String] = []
        while let entry = readdir(stream) {
            var rawName = entry.pointee.d_name
            let capacity = MemoryLayout.size(ofValue: rawName)
            let name = withUnsafePointer(to: &rawName) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
            }
            if name != "." && name != ".." {
                names.append(name)
            }
        }
        return names
    }
}

/// An item designated by the open folder that holds it and its name in that folder.
struct LocatedItem {
    let directory: OpenDirectory
    let name: String

    /// Real path of the item (the item itself may be a symbolic link: it is never followed).
    var path: String {
        directory.path == "/" ? "/" + name : directory.path + "/" + name
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    /// Opens the folder that holds `path`. Nil if it cannot be opened or if `path` has no
    /// usable last component. Links in the folder's path are followed: `path` of the result
    /// is where the item really is, and that is what the policy must judge.
    static func locate(_ path: String) -> LocatedItem? {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !parent.isEmpty, isPlainName(name), let directory = OpenDirectory.open(parent) else { return nil }
        return LocatedItem(directory: directory, name: name)
    }

    /// Information on the item itself (a symbolic link is not followed).
    func status() -> stat? {
        var info = stat()
        return fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
    }

    /// Volume + inode of the item, unchanged by a rename on the same volume.
    var fileID: String? {
        status().map { "\($0.st_dev):\($0.st_ino)" }
    }
}

// MARK: - Moves to and from the Trash

/// The policy applied to the real paths of a move request.
struct MoveRules {
    /// Nil if moving `source` to `destination` is acceptable, otherwise the reason it is not.
    var validateMove: (_ source: String, _ destination: String) -> String?
    /// Nil if a folder may be created or removed at this path, otherwise the reason.
    var validateTrashPath: (_ path: String) -> String?
    var isInsideTrash: (_ path: String) -> Bool

    /// The helper's rules: system locations are off limits, and one end of every move is in
    /// a user's Trash.
    static let helper = MoveRules(
        validateMove: HelperPathPolicy.validateMove,
        validateTrashPath: HelperPathPolicy.validateTrashPath,
        isInsideTrash: HelperPathPolicy.isInsideUserTrash
    )
}

enum SecureMover {
    /// Moves each source to its destination. Everything is checked before anything is moved;
    /// a request that is refused moves nothing and its message starts with "moveItems:".
    ///
    /// `journal` records, for each item moved into the Trash, where it came from; an item
    /// leaves the Trash only for that place and only if it is still the same file.
    static func moveItems(sources: [String], destinations: [String],
                          createDirectory: String?, removeEmptyDirectory: String?,
                          rules: MoveRules, journal: inout [String: TrashJournal.Entry]) -> (success: Bool, message: String) {
        guard sources.count == destinations.count, !sources.isEmpty else {
            return (false, "moveItems: sources and destinations must be non-empty and the same length")
        }

        // 1. The paths as given: shape and policy, before the disk is touched.
        for path in sources + destinations + [createDirectory, removeEmptyDirectory].compactMap({ $0 }) {
            guard HelperPathPolicy.isNormalizedAbsolute(path) else {
                return (false, "moveItems: rejected \(path): not a normalized absolute path")
            }
        }
        if let dir = createDirectory, let error = rules.validateTrashPath(dir) {
            return (false, "moveItems: createDirectory rejected: \(error)")
        }
        if let dir = removeEmptyDirectory, let error = rules.validateTrashPath(dir) {
            return (false, "moveItems: removeEmptyDirectory rejected: \(error)")
        }
        for (source, destination) in zip(sources, destinations) {
            if let error = rules.validateMove(source, destination) {
                return (false, "moveItems: rejected \(source) -> \(destination): \(error)")
            }
        }

        // 2. The folder to create, at its real place.
        var createdDirectory: LocatedItem?
        if let dir = createDirectory {
            guard let item = LocatedItem.locate(dir) else {
                return (false, "moveItems: createDirectory rejected: its parent folder cannot be opened")
            }
            if let error = rules.validateTrashPath(item.path) {
                return (false, "moveItems: createDirectory rejected: \(error) (real path \(item.path))")
            }
            if mkdirat(item.directory.fd, item.name, 0o755) == 0 {
                createdDirectory = item
                // Give the new folder to the owner of the Trash, so the user can empty it normally.
                var parent = stat()
                if fstat(item.directory.fd, &parent) == 0 {
                    _ = fchownat(item.directory.fd, item.name, parent.st_uid, parent.st_gid, AT_SYMLINK_NOFOLLOW)
                }
            } else if errno == EEXIST, let existing = item.status(), (existing.st_mode & S_IFMT) == S_IFDIR {
                // Already there, as a real folder: nothing to create.
            } else {
                return (false, "moveItems: could not create \(dir) (errno \(errno))")
            }
        }

        /// Undoes step 2 when the request is refused afterwards (the folder is still empty).
        func refuse(_ message: String) -> (success: Bool, message: String) {
            if let created = createdDirectory {
                _ = unlinkat(created.directory.fd, created.name, AT_REMOVEDIR)
            }
            return (false, message)
        }

        // 3. Every item at its real place: policy, journal, same volume.
        var folderToRemove: LocatedItem?
        if let dir = removeEmptyDirectory {
            guard let item = LocatedItem.locate(dir) else {
                return refuse("moveItems: removeEmptyDirectory rejected: its parent folder cannot be opened")
            }
            if let error = rules.validateTrashPath(item.path) {
                return refuse("moveItems: removeEmptyDirectory rejected: \(error) (real path \(item.path))")
            }
            folderToRemove = item
        }

        var moves: [(source: LocatedItem, destination: LocatedItem)] = []
        for (givenSource, givenDestination) in zip(sources, destinations) {
            let label = "\(givenSource) -> \(givenDestination)"
            guard let source = LocatedItem.locate(givenSource) else {
                return refuse("moveItems: rejected \(label): the folder of the source cannot be opened")
            }
            guard let destination = LocatedItem.locate(givenDestination) else {
                return refuse("moveItems: rejected \(label): the folder of the destination cannot be opened")
            }
            if let error = rules.validateMove(source.path, destination.path) {
                return refuse("moveItems: rejected \(label): \(error) (real paths \(source.path) -> \(destination.path))")
            }
            guard source.status() != nil else {
                return refuse("moveItems: rejected \(label): source does not exist")
            }
            guard let sourceDevice = source.directory.device, sourceDevice == destination.directory.device else {
                return refuse("moveItems: rejected \(label): source and destination are on different volumes")
            }
            // A move out of the Trash is only allowed back to the exact place this helper
            // moved the item from. Otherwise a Trash item could be dropped anywhere as root
            // (e.g. /Library/LaunchDaemons or /etc).
            if rules.isInsideTrash(source.path) && !rules.isInsideTrash(destination.path) {
                guard let entry = journal[source.path], entry.original == destination.path else {
                    return refuse("moveItems: rejected \(label): not where this item was moved from")
                }
                // The user owns their Trash and could swap the item for another one with the
                // same name: only the very same file (same volume + inode) may go back.
                guard let id = source.fileID, id == entry.fileID else {
                    return refuse("moveItems: rejected \(label): item in the Trash was replaced")
                }
            }
            moves.append((source, destination))
        }

        // 4. The moves themselves, relative to the open folders.
        var failures: [String] = []
        for move in moves {
            // rename(2) semantics: a symbolic link is moved itself, never followed, and an
            // existing destination is never replaced.
            if renameWithoutReplacing(move.source, to: move.destination) {
                let intoTrash = rules.isInsideTrash(move.destination.path)
                if intoTrash && !rules.isInsideTrash(move.source.path) {
                    if let id = move.destination.fileID {   // remember where it came from
                        journal[move.destination.path] = TrashJournal.Entry(original: move.source.path, fileID: id)
                    }
                } else if rules.isInsideTrash(move.source.path) {
                    journal.removeValue(forKey: move.source.path)
                }
            } else {
                failures.append("\(move.source.path): \(String(cString: strerror(errno)))")
            }
        }

        if let folder = folderToRemove {
            // rmdir semantics: the folder is only removed if it is empty.
            if unlinkat(folder.directory.fd, folder.name, AT_REMOVEDIR) != 0 && errno != ENOENT {
                failures.append("\(folder.path): could not remove folder (errno \(errno))")
            }
        }
        return (failures.isEmpty, failures.isEmpty ? "Success" : failures.joined(separator: "\n"))
    }
}

extension SecureMover {
    /// Renames within one volume; fails (errno EEXIST) if the destination exists.
    fileprivate static func renameWithoutReplacing(_ source: LocatedItem, to destination: LocatedItem) -> Bool {
        if renameatx_np(source.directory.fd, source.name, destination.directory.fd, destination.name, UInt32(RENAME_EXCL)) == 0 {
            return true
        }
        guard errno == ENOTSUP else { return false }
        // File systems without RENAME_EXCL: check, then rename.
        if destination.status() != nil {
            errno = EEXIST
            return false
        }
        return renameat(source.directory.fd, source.name, destination.directory.fd, destination.name) == 0
    }
}

// MARK: - Thinning an app bundle

enum SecureThinner {
    /// Folders nested deeper than this are not entered.
    static let maxDepth = 64

    /// Thins every universal binary of the bundle at `path` to the architecture of this Mac.
    /// `validate` is applied to the path as given and to the real path of the open bundle.
    ///
    /// The bundle is walked through descriptors: a symbolic link is neither followed nor
    /// entered, and a file with more than one hard link is skipped (its other name could be
    /// a file outside the bundle). Hidden entries are skipped, as the app does.
    static func thinBundle(atPath path: String,
                           validate: (String) -> String? = HelperPathPolicy.validateAppBundle) -> (thinned: Int, error: String?) {
        guard HelperPathPolicy.isNormalizedAbsolute(path) else { return (0, "not a normalized absolute path") }
        if let error = validate(path) { return (0, error) }
        guard let bundle = OpenDirectory.open(path, access: .list, refusingLinkAsLastComponent: true) else {
            return (0, "cannot be opened as a folder (a symbolic link is not accepted)")
        }
        if let error = validate(bundle.path) { return (0, "\(error) (real path \(bundle.path))") }

        var thinned = 0
        walk(bundle, depth: 0, thinned: &thinned)

        if thinned > 0 {
            // Refresh the bundle's date so Finder shows the new size right away
            _ = futimes(bundle.fd, nil)
        }
        return (thinned, nil)
    }

    private static func walk(_ directory: OpenDirectory, depth: Int, thinned: inout Int) {
        guard depth <= maxDepth, let names = directory.entryNames() else { return }

        for name in names where !name.hasPrefix(".") {
            var info = stat()
            guard fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }

            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                if let subdirectory = directory.openSubdirectory(name) {
                    walk(subdirectory, depth: depth + 1, thinned: &thinned)
                }
            case S_IFREG:
                guard info.st_nlink == 1 else { continue }
                let fd = openat(directory.fd, name, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { continue }
                if thinFatBinary(fileDescriptor: fd) {
                    thinned += 1
                }
                close(fd)
            default:
                continue   // symbolic links and special files are left alone
            }
        }
    }
}
