//
//  HomebrewUninstaller.swift
//  AppleCleaner
//
//  Created by AppleCleaner on 2025-10-03.
//

import Foundation
import AlinFoundation

/// Uninstalls Homebrew packages with Homebrew's own `brew uninstall`.
///
/// Upstream also had a "manual" uninstaller that replayed cask uninstall directives itself
/// (launchctl, pkill, kextunload, pkgutil, scripts) through the root helper. It was disabled
/// by a hard-coded flag and never ran, so it has been removed: Homebrew's maintained
/// implementation does this work, and asks for the password itself when a cask needs root.
class HomebrewUninstaller {
    static let shared = HomebrewUninstaller()

    private init() {}

    // MARK: - Main Entry Point

    func uninstallPackage(name: String, cask: Bool, zap: Bool = true) async throws {
        UpdaterDebugLogger.shared.log(.homebrew, "🗑️ Starting uninstall for \(name) (type: \(cask ? "cask" : "formula"), zap: \(zap))")

        do {
            try await uninstallViaBrewCommand(name: name, cask: cask, zap: zap)

            UpdaterDebugLogger.shared.log(.homebrew, "✓ Uninstalled \(name) successfully")

            // Run brew cleanup synchronously (FilesView manages the progress indicator)
            UpdaterDebugLogger.shared.log(.homebrew, "  Running cleanup...")
            _ = try? await HomebrewController.shared.runCleanup()
        } catch {
            UpdaterDebugLogger.shared.log(.homebrew, "❌ Uninstall failed for \(name): \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: - Brew Command Method

    /// Uninstalls a package using native brew uninstall command
    private func uninstallViaBrewCommand(name: String, cask: Bool, zap: Bool) async throws {
        var arguments = ["uninstall"]

        // Add package type flag
        if cask {
            arguments.append("--cask")
            if zap { arguments.append("--zap") }
        } else {
            arguments.append("--formula")
        }

        // Force uninstall
        arguments.append("--force")

        // Add package name
        arguments.append(name)

        UpdaterDebugLogger.shared.log(.homebrew, "  Running: brew \(arguments.joined(separator: " "))")

        // Run command
        let result = try await HomebrewController.shared.runBrewCommand(arguments)

        // Print full stdout and stderr
//        if !result.output.isEmpty {
//            printOS("📤 STDOUT:\n\(result.output)")
//        }
        if !result.error.isEmpty {
            printOS("📤 Homebrew Uninstall Error:\n\(result.error)")
        }

        // brew reports partial failures (an app that did not quit, files it could not trash)
        // as "Warning:" lines on stderr with a success exit. Show them instead of hiding them.
        // A warning can span several lines (e.g. the list of files brew could not trash):
        // keep each "Warning:" line and the lines after it, up to a blank or "==>" line.
        var warnings: [String] = []
        var inWarning = false
        for line in result.error.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.contains("Warning:") {
                inWarning = true
                warnings.append(line)
            } else if inWarning && !trimmed.isEmpty && !trimmed.hasPrefix("==>") {
                warnings.append(line)
            } else {
                inWarning = false
            }
        }
        // Files brew could not trash (typically app data folders protected by macOS): AppleCleaner
        // moves them to the Trash itself, through its normal (undoable) deletion path.
        var remainingWarnings = warnings
        let leftovers = Self.pathsBrewCouldNotTrash(in: warnings)
        if !leftovers.isEmpty {
            let urls = leftovers.map { URL(fileURLWithPath: $0) }
            if FileManagerUndo.shared.deleteFiles(at: urls, bundleName: "Homebrew-\(name)-leftovers") {
                printOS("Moved to Trash what Homebrew could not: \(leftovers.joined(separator: ", "))")
                remainingWarnings = Self.removingCouldNotTrashBlock(from: warnings)
            } else {
                let stillThere = leftovers.filter { (try? FileManager.default.attributesOfItem(atPath: $0)) != nil }
                remainingWarnings = Self.removingCouldNotTrashBlock(from: warnings)
                if !stillThere.isEmpty {
                    remainingWarnings += ["Neither Homebrew nor AppleCleaner could move these to the Trash:"] + stillThere
                }
                if PermissionManager.shared.results?.fullDiskAccess == false {
                    remainingWarnings.append("macOS protects these folders: grant AppleCleaner Full Disk Access (System Settings > Privacy & Security), relaunch it, then remove them from Orphaned Files.")
                }
            }
        }

        if !remainingWarnings.isEmpty && !result.error.contains("Error") {
            let text = remainingWarnings.joined(separator: "\n")
            await MainActor.run {
                GlobalConsoleManager.shared.appendOutput(text + "\n", source: CurrentPage.homebrew.title)
            }
            showCustomAlert(
                title: "Homebrew Warnings",
                message: "\(name) was uninstalled, but Homebrew reported:\n\n\(text)",
                style: .warning
            )
        }

        // Check for errors
        if !result.error.isEmpty && result.error.contains("Error") {
            // Parse specific errors
            if let depError = parseDependencyConflict(from: result.error, package: name) {
                throw depError
            }

            // Fallback to generic error
            throw HomebrewError.commandFailed(result.error)
        }
    }

    // MARK: - brew "could not be trashed" warning

    private static let couldNotTrashMarker = "could not be trashed"

    /// Absolute paths listed after brew's "The following files could not be trashed" warning
    /// that still exist. Only paths inside the user's home folder are taken (brew trashes
    /// user files; anything else is left to brew).
    static func pathsBrewCouldNotTrash(in warningLines: [String]) -> [String] {
        var paths: [String] = []
        var inBlock = false
        let home = NSHomeDirectory() + "/"
        for line in warningLines {
            if line.contains("Warning:") {
                inBlock = line.contains(couldNotTrashMarker)
                continue
            }
            guard inBlock else { continue }
            let path = (line.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            guard path.hasPrefix(home), !path.contains("/../"),
                  (try? FileManager.default.attributesOfItem(atPath: path)) != nil else { continue }
            paths.append(path)
        }
        return paths
    }

    static func removingCouldNotTrashBlock(from warningLines: [String]) -> [String] {
        var result: [String] = []
        var inBlock = false
        for line in warningLines {
            if line.contains("Warning:") { inBlock = line.contains(couldNotTrashMarker) }
            if !inBlock { result.append(line) }
        }
        return result
    }
}
