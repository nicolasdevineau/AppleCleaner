//
//  UndoManager.swift
//  AppleCleaner
//
//  Created by Alin Lupascu on 2/24/25.
//  Modified in the AppleCleaner fork of Pearcleaner (the git history shows the changes).
//

import Foundation
import SwiftUI
import AlinFoundation

class FileManagerUndo {
    // MARK: - Singleton Instance
    static let shared = FileManagerUndo()

    // Private initializer to enforce singleton pattern
    private init() {}

    // NSUndoManager instance to handle undo/redo actions
    let undoManager = UndoManager()

    // MARK: - Path Validation
    /// Validates that a path is safe to delete (not a critical system path or app folder)
    private func validatePath(_ path: String) -> Bool {
        // Normalize path
        let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path

        // Block empty paths
        guard !normalizedPath.trimmingCharacters(in: .whitespaces).isEmpty else {
            printOS("⚠️ Blocked deletion: Empty path")
            return false
        }

        // Combine critical system paths + user app folder paths into single set
        let criticalSystemPaths = [
            "/",
            "/Applications",
            "/Library",
            "/System",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/var",
            "/private",
            "/opt",
            NSHomeDirectory()
        ]

        let userAppPaths = FolderSettingsManager.shared.folderPaths
        let blockedPaths = Set(criticalSystemPaths + userAppPaths)

        // Block if path exactly matches any blocked path
        if blockedPaths.contains(normalizedPath) {
            printOS("⚠️ Blocked deletion: Protected path '\(normalizedPath)'")
            return false
        }

        return true
    }

    func deleteFiles(at urls: [URL], isCLI: Bool = false, bundleName: String? = nil) -> Bool {
        // Filter out invalid/dangerous paths before deletion
        let validURLs = urls.filter { validatePath($0.path) }

        // If no valid paths remain, return early
        guard !validURLs.isEmpty else {
            printOS("⚠️ All paths were blocked - no files deleted")
            return false
        }

        // Log if any paths were filtered out
        if validURLs.count < urls.count {
            printOS("⚠️ Filtered out \(urls.count - validURLs.count) dangerous path(s)")
        }
        let trashPath = (NSHomeDirectory() as NSString).appendingPathComponent(".Trash")
        let dispatchSemaphore = DispatchSemaphore(value: 0)  // Semaphore to make it synchronous
        var finalStatus = false  // Store the final success/failure status

        var tempFilePairs: [(trashURL: URL, originalURL: URL)] = []
        var seenFileNames: [String: Int] = [:]

        let hasProtectedFiles = validURLs.contains { $0.isProtected }

        // Create bundle folder name with app name and timestamp
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())

        let folderName: String
        if let customBundleName = bundleName {
            folderName = customBundleName
        } else if !AppState.shared.appInfo.appName.isEmpty {
            folderName = AppState.shared.appInfo.appName
        } else {
            // Fallback for plugins: use the first file's name or "Mixed Files"
            if let firstFile = validURLs.first {
                folderName = firstFile.deletingPathExtension().lastPathComponent
            } else {
                folderName = "Mixed Files"
            }
        }

        let bundleFolderName = "\(folderName)_\(timestamp)"
        let bundleFolderPath = (trashPath as NSString).appendingPathComponent(bundleFolderName)
        let bundleFolderURL = URL(fileURLWithPath: bundleFolderPath)

        for file in validURLs {
            let baseName = file.lastPathComponent
            var count = seenFileNames[baseName] ?? 0
            var finalName = baseName

            // Check for duplicate names within the bundle folder
            repeat {
                if count > 0 {
                    finalName = "\(baseName)-\(count)"
                }
                count += 1
            } while FileManager.default.fileExists(atPath: (bundleFolderPath as NSString).appendingPathComponent(finalName))

            seenFileNames[baseName] = count

            let destinationURL = bundleFolderURL.appendingPathComponent(finalName)
            tempFilePairs.append((trashURL: destinationURL, originalURL: file))
        }

        let filePairs = tempFilePairs

        let allMoved = executeFileMoves(
            moves: filePairs.map { (source: $0.originalURL.path, destination: $0.trashURL.path) },
            createDirectory: bundleFolderPath,
            removeEmptyDirectory: nil,
            isCLI: isCLI, hasProtectedFiles: hasProtectedFiles
        )

        // Moves are done one by one, so a failure can be partial. Keep undo/history for every
        // item that did reach the Trash, so nothing is moved without a way back.
        // (attributesOfItem does not follow symbolic links.)
        let movedPairs = allMoved ? filePairs : filePairs.filter {
            (try? FileManager.default.attributesOfItem(atPath: $0.trashURL.path)) != nil
        }

        if !movedPairs.isEmpty {
            undoManager.registerUndo(withTarget: self) { target in
                let result = target.restoreFiles(filePairs: movedPairs)
                if !result {
                    printOS("Trash Error: Could not restore files.")
                }
            }
            undoManager.setActionName("Delete File")

            // Record in persistent history
            Task { @MainActor in
                UndoHistoryManager.shared.addRecord(
                    appName: folderName,
                    bundleFolderPath: bundleFolderPath,
                    filePairs: movedPairs.map { ($0.originalURL.path, $0.trashURL.path) }
                )
            }
        }

        if allMoved {
            // Play trash sound after successful deletion
            if !isCLI {
                playTrashSound()
            }
            finalStatus = true
        } else {
            if movedPairs.isEmpty {
                // Nothing reached the Trash: don't leave an empty "<name>_<date>" folder there.
                // rmdir only removes an empty folder (the folder belongs to the user).
                rmdir(bundleFolderPath)
            }
            updateOnMain {
                AppState.shared.trashError = true
            }
            finalStatus = false
        }

        dispatchSemaphore.signal()

        dispatchSemaphore.wait()
        return finalStatus
    }

    func restoreFiles(filePairs: [(trashURL: URL, originalURL: URL)], isCLI: Bool = false) -> Bool {
        let dispatchSemaphore = DispatchSemaphore(value: 0)
        var finalStatus = true

        let hasProtectedFiles = filePairs.contains {
            $0.originalURL.deletingLastPathComponent().isProtected
        }

        // Determine the bundle folder to clean up after restore
        var bundleFolderToRemove: String? = nil
        if let firstFilePair = filePairs.first {
            let bundleFolder = firstFilePair.trashURL.deletingLastPathComponent()
            // Only remove if it looks like our generated bundle folder (contains underscore for timestamp)
            if bundleFolder.lastPathComponent.contains("_") {
                bundleFolderToRemove = bundleFolder.path
            }
        }

        if executeFileMoves(
            moves: filePairs.map { (source: $0.trashURL.path, destination: $0.originalURL.path) },
            createDirectory: nil,
            removeEmptyDirectory: bundleFolderToRemove,
            isCLI: isCLI, hasProtectedFiles: hasProtectedFiles, isRestore: true
        ) {
            // Remove from persistent history after successful restore
            if let bundleFolder = bundleFolderToRemove {
                Task { @MainActor in
                    UndoHistoryManager.shared.removeRecord(bundleFolderPath: bundleFolder)
                }
            }

            finalStatus = true
        } else {
            //            printOS("Trash Error: \(isCLI ? "Failed to run restore CLI commands" : "Failed to run restore privileged commands")")
            updateOnMain {
                AppState.shared.trashError = true
            }
            finalStatus = false
        }

        dispatchSemaphore.signal()
        dispatchSemaphore.wait()
        return finalStatus
    }

    // Moves files without a shell:
    //  1. through the helper's typed moveItems (root, validated paths) when it is installed;
    //  2. otherwise, or if the helper fails, in-process with FileManager when no protected file is involved;
    //  3. last resort for protected files without the helper, or on another volume than the
    //     Trash: Authorization Services with fully shell-quoted commands (the only remaining
    //     shell path).
    private func executeFileMoves(moves: [(source: String, destination: String)], createDirectory: String?, removeEmptyDirectory: String?, isCLI: Bool, hasProtectedFiles: Bool, isRestore: Bool = false) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var status = false
        let errorPrefix = isRestore ? "Restore Error" : "Trash Error"

        Task {
            defer { semaphore.signal() }

            // The helper only renames within one volume (it works through open folders and
            // never copies as root). It refuses such a request before moving anything.
            var helperRefusedOtherVolume = false

            if HelperToolManager.shared.isHelperToolInstalled {
                let result = await HelperToolManager.shared.moveItems(
                    sources: moves.map(\.source),
                    destinations: moves.map(\.destination),
                    createDirectory: createDirectory,
                    removeEmptyDirectory: removeEmptyDirectory
                )
                if result.0 { status = true; return }
                printOS("\(errorPrefix): \(result.1)")
                helperRefusedOtherVolume = result.1.hasPrefix("moveItems:") && result.1.contains("on different volumes")
            }

            if isCLI || !hasProtectedFiles {
                let result = Self.moveInProcess(moves: moves, createDirectory: createDirectory, removeEmptyDirectory: removeEmptyDirectory)
                status = result.0
                if !status { printOS("\(errorPrefix): \(result.1)") }
            } else if !HelperToolManager.shared.isHelperToolInstalled || helperRefusedOtherVolume {
                var commands: [String] = []
                if let dir = createDirectory { commands.append("/bin/mkdir -p \(shq(dir))") }
                commands += moves.map { "/bin/mv \(shq($0.source)) \(shq($0.destination))" }
                if let dir = removeEmptyDirectory { commands.append("/bin/rmdir \(shq(dir))") }
                let result = (try? await runSUCommand(
                    commands.joined(separator: " ; "),
                    errorContext: isRestore ? "Undo restore operation failed" : "Undo delete operation failed",
                    throwOnFailure: false
                )) ?? (false, "")
                status = result.0
            }

            if !status {
                updateOnMain {
                    AppState.shared.trashError = true
                }
            }
        }
        semaphore.wait()
        return status
    }

    private static func moveInProcess(moves: [(source: String, destination: String)], createDirectory: String?, removeEmptyDirectory: String?) -> (Bool, String) {
        let fm = FileManager.default
        var failures: [String] = []
        if let dir = createDirectory {
            do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            catch { return (false, "could not create \(dir): \(error.localizedDescription)") }
        }
        for move in moves {
            do { try fm.moveItem(atPath: move.source, toPath: move.destination) }
            catch { failures.append("\(move.source): \(error.localizedDescription)") }
        }
        if let dir = removeEmptyDirectory, rmdir(dir) != 0, errno != ENOENT {
            failures.append("\(dir): could not remove folder (errno \(errno))")
        }
        return (failures.isEmpty, failures.joined(separator: "\n"))
    }

}

extension URL {
    var isProtected: Bool {
        !FileManager.default.isWritableFile(atPath: self.path)
    }
}
