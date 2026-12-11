//
//  ReversePathsFetch.swift
//  AppleCleaner
//
//  Created by Alin Lupascu on 3/20/24.
//  Modified in the AppleCleaner fork of Pearcleaner (the git history shows the changes).
//

import Foundation
import AppKit
import AlinFoundation

class ReversePathsSearcher {
    private let appState: AppState?
    private let locations: Locations
    private let fsm: FolderSettingsManager
    private let fileManager = FileManager.default
    private var collection: [URL] = []
    private var fileSize: [URL: Int64] = [:]
    private var fileIcon: [URL: NSImage?] = [:]
    private var fileActivity: [URL: ActivityInfo] = [:]
    private let dispatchGroup = DispatchGroup()
    private var sortedApps: [AppInfo]
    private let streamingMode: Bool
    private var shouldStop = false
    /// Number of orphans found by the streaming scan. (The old count compared batch sizes
    /// before/after each location, which went wrong whenever a batch was flushed.)
    private var foundCount = 0

    // Cached formatted data to avoid repeated .matchFormat() calls
    private lazy var formattedExclusionList: [String] = {
        fsm.fileFolderPathsZ.map { $0.matchFormat() }
    }()

    private struct CachedAppIdentifiers {
        let formattedBundleId: String
        let formattedAppName: String
        let formattedEntitlements: [String]
    }

    /// Installed apps as the search sees them: the app list, plus the apps that are only
    /// linked into the app folders. The list leaves symbolic links out, but those apps are
    /// installed and their files are not orphans.
    private lazy var installedApps: [AppInfo] = {
        let listed = Set(sortedApps.map { $0.path.resolvingSymlinksInPath().path })
        let linked = appsInstalledThroughSymlinks(in: fsm.folderPaths).filter { !listed.contains($0.path.path) }
        return sortedApps + linked
    }()

    private lazy var cachedAppIdentifiers: [CachedAppIdentifiers] = {
        installedApps.map { app in
            CachedAppIdentifiers(
                formattedBundleId: app.bundleIdentifier.matchFormat(),
                formattedAppName: app.appName.matchFormat(),
                formattedEntitlements: app.entitlements?.compactMap { entitlement in
                    let formatted = entitlement.matchFormat()
                    return formatted.isEmpty ? nil : formatted
                } ?? []
            )
        }
    }()

    /// Publisher and product names taken from the bundle identifiers of installed apps, and
    /// the names of installed apps too short for the general rule (see OrphanMatching).
    private lazy var installedPublisherKeys: Set<String> = {
        installedApps.reduce(into: Set<String>()) { $0.formUnion(OrphanMatching.publisherKeys(bundleIdentifier: $1.bundleIdentifier)) }
    }()

    private lazy var shortAppNames: [String] = {
        installedApps.map(\.appName).filter { OrphanMatching.shortAppNameLengths.contains(OrphanMatching.normalized($0).count) }
    }()

    /// App groups and team IDs of installed apps, to keep Group Containers that still belong
    /// to one of them (their names are "group.<id>" or "<TEAMID>.<id>", rarely the bundle ID).
    private lazy var installedGroupInfo: (groups: Set<String>, teams: Set<String>) = {
        var groups = Set<String>()
        var teams = Set<String>()
        for app in installedApps {
            let info = appGroupsAndTeam(for: app.path.path)
            groups.formUnion(info.groups.map { $0.lowercased() })
            if let team = info.team ?? app.teamIdentifier, !team.isEmpty { teams.insert(team.uppercased()) }
            if let ents = app.entitlements { groups.formUnion(ents.map { $0.lowercased() }) }
        }
        return (groups, teams)
    }()

    /// Vendor words in skipReverse (microsoft, google…) protect shared vendor folders elsewhere,
    /// but would hide every Group Container of an uninstalled app from those vendors. There, the
    /// installed-team check below already protects apps that are still installed.
    private static let vendorWordsAllowedInGroupContainers: Set<String> = [
        "microsoft", "google", "mozilla", "logi", "jamf", "hexnode", "sentry", "chromium",
        "sparkle", "launchdarkly", "segment", "python"
    ]
    private static let groupContainerSkipList = skipReverse.filter { !vendorWordsAllowedInGroupContainers.contains($0) }

    private func skipList(for url: URL) -> [String] {
        url.deletingLastPathComponent().lastPathComponent == "Group Containers" ? Self.groupContainerSkipList : skipReverse
    }

    /// True if a folder in ~/Library/Group Containers still belongs to an installed app:
    /// its exact name is one of their app groups, or its "<TEAMID>." prefix is one of their teams.
    private func isGroupContainerOfInstalledApp(_ url: URL) -> Bool {
        guard url.deletingLastPathComponent().lastPathComponent == "Group Containers" else { return false }
        let name = url.lastPathComponent
        if installedGroupInfo.groups.contains(name.lowercased()) { return true }
        // "<TEAMID>.<id>" or "group.<TEAMID>.<id>"
        let parts = name.split(separator: ".")
        for candidate in parts.prefix(2) where candidate.count == 10 {
            if installedGroupInfo.teams.contains(candidate.uppercased()) { return true }
        }
        return false
    }

    init(appState: AppState? = nil, locations: Locations, fsm: FolderSettingsManager, sortedApps: [AppInfo], streamingMode: Bool = true) {
        self.appState = appState
        self.locations = locations
        self.fsm = fsm
        self.sortedApps = sortedApps
        self.streamingMode = streamingMode
    }

    func stop() {
        shouldStop = true
    }

    func reversePathsSearch(completion: @escaping () -> Void = {}) {
        Task(priority: .high) {
            // The list handed over by the window is empty while the app list reloads and
            // partial while it streams in: with such a list, the files of installed apps would
            // be shown as orphans. The search loads its own complete list, and does not run
            // without one.
            let appFolders = fsm.folderPaths
            let apps = await Task.detached(priority: .userInitiated) {
                getSortedApps(paths: appFolders, useStreaming: false)
            }.value
            guard !apps.isEmpty else {
                logOS("Error: orphaned files search not run, the list of installed apps could not be loaded.")
                await MainActor.run {
                    self.appState?.showProgress = false
                    GlobalConsoleManager.shared.appendOutput("✗ Orphan search not run: the list of installed apps could not be loaded\n", source: CurrentPage.orphans.title)
                }
                completion()
                return
            }
            self.sortedApps = apps

            await GlobalConsoleManager.shared.appendOutput("Scanning \(locations.reverse.paths.count) system locations for orphaned files...\n", source: CurrentPage.orphans.title)

            if streamingMode {
                await self.processLocationsStreaming()
            } else {
                self.processLocations()
                self.calculateFileDetails()
                self.updateAppState()
            }
            completion()
        }
    }

    private func processLocationsStreaming() async {
        var batch: [(url: URL, size: Int64, icon: NSImage?, activity: ActivityInfo)] = []
        let batchSize = 10

        for location in locations.reverse.paths where fileManager.fileExists(atPath: location) {
            if shouldStop {
                break
            }
            await processLocationStreaming(location, batch: &batch, batchSize: batchSize)
        }

        // Flush any remaining items
        if !batch.isEmpty {
            await flushBatch(&batch)
        }

        // Capture the count before MainActor.run to avoid concurrency issues
        let finalCount = foundCount

        // Mark scanning as complete
        await MainActor.run {
            self.appState?.showProgress = false
            if !shouldStop {
                GlobalConsoleManager.shared.appendOutput("✓ Orphan scan complete, found \(finalCount) orphaned files\n", source: CurrentPage.orphans.title)
            }
        }
    }

    private func processLocationStreaming(_ location: String, batch: inout [(url: URL, size: Int64, icon: NSImage?, activity: ActivityInfo)], batchSize: Int) async {
        do {
            let contents = try fileManager.contentsOfDirectory(atPath: location)
            for scannedItemName in contents {
                if shouldStop {
                    return
                }
                let scannedItemURL = URL(fileURLWithPath: location).appendingPathComponent(scannedItemName)
                await processItemStreaming(scannedItemName, scannedItemURL: scannedItemURL, batch: &batch, batchSize: batchSize)
            }
        } catch {
            logOS("Error processing location: \(location), error: \(error)")
        }
    }

    private func processItemStreaming(_ scannedItemName: String, scannedItemURL: URL, batch: inout [(url: URL, size: Int64, icon: NSImage?, activity: ActivityInfo)], batchSize: Int) async {
        let normalizedItemPath = scannedItemURL.standardizedFileURL.path.matchFormat()

        if formattedExclusionList.contains(normalizedItemPath) || normalizedItemPath.contains("dsstore") || normalizedItemPath.contains("daemonnameoridentifierhere") || formattedExclusionList.first(where: { normalizedItemPath.contains($0) }) != nil {
            return
        }

        let normalizedItemName = scannedItemName.matchFormat()
        guard !isUUIDFormatted(normalizedItemName),
              !skipList(for: scannedItemURL).contains(where: { normalizedItemName.contains($0) }),
              isSupportedFileType(at: scannedItemURL.path),
              !isRelatedToInstalledApp(scannedItemURL: scannedItemURL),
              !isGroupContainerOfInstalledApp(scannedItemURL),
        !isExcludedByConditions(normalizedItemPath: normalizedItemPath) else {
            return
        }

        // Calculate file details immediately (size and last activity in one pass)
        let (size, activity) = sizeAndActivity(for: scannedItemURL)
        let icon = getIconForFileOrFolderNS(atPath: scannedItemURL)

        // Add to batch
        batch.append((url: scannedItemURL, size: size, icon: icon, activity: activity))
        foundCount += 1

        // Flush batch when it reaches the batch size
        if batch.count >= batchSize {
            await flushBatch(&batch)
        }
    }

    private func flushBatch(_ batch: inout [(url: URL, size: Int64, icon: NSImage?, activity: ActivityInfo)]) async {
        let batchCopy = batch
        batch.removeAll()

        await MainActor.run {
            var updatedZombieFile = self.appState?.zombieFile ?? ZombieFile.empty
            for item in batchCopy {
                updatedZombieFile.fileSize[item.url] = item.size
                updatedZombieFile.fileIcon[item.url] = item.icon
                updatedZombieFile.activity[item.url] = item.activity
            }

            // Log progress periodically (every 50 files)
            let currentCount = updatedZombieFile.fileSize.count
            if currentCount % 50 == 0 && currentCount > 0 {
                GlobalConsoleManager.shared.appendOutput("Scanned \(currentCount) orphaned files so far...\n", source: CurrentPage.orphans.title)
            }

            self.appState?.zombieFile = updatedZombieFile
        }
    }

    func reversePathsSearchCLI() -> [URL] {
        // Without the installed apps nothing can be told apart: every file would be an orphan.
        guard !sortedApps.isEmpty else {
            printOS("Error: orphaned files search started without the list of installed apps, nothing was searched.")
            return []
        }
        self.processLocationsCLI()
        return collection
    }

    private func processLocations() {
        for location in locations.reverse.paths where fileManager.fileExists(atPath: location) {
            dispatchGroup.enter()
            processLocation(location)
            dispatchGroup.leave()
        }
    }

    private func processLocationsCLI() {
        for location in locations.reverse.paths where fileManager.fileExists(atPath: location) {
            processLocation(location)
        }
    }

    private func processLocation(_ location: String) {

        do {
            let contents = try fileManager.contentsOfDirectory(atPath: location)
            contents.forEach { scannedItemName in
                let scannedItemURL = URL(fileURLWithPath: location).appendingPathComponent(scannedItemName)
                processItem(scannedItemName, scannedItemURL: scannedItemURL)
            }
        } catch {
            logOS("Error processing location: \(location), error: \(error)")
        }
    }

    private func processItem(_ scannedItemName: String, scannedItemURL: URL) {
        let normalizedItemPath = scannedItemURL.standardizedFileURL.path.matchFormat()

        if formattedExclusionList.contains(normalizedItemPath) || normalizedItemPath.contains("dsstore") || normalizedItemPath.contains("daemonnameoridentifierhere") || formattedExclusionList.first(where: { normalizedItemPath.contains($0) }) != nil {
            return
        }

        let normalizedItemName = scannedItemName.matchFormat()
        guard !isUUIDFormatted(normalizedItemName),
              !skipList(for: scannedItemURL).contains(where: { normalizedItemName.contains($0) }),
              isSupportedFileType(at: scannedItemURL.path),
              !isRelatedToInstalledApp(scannedItemURL: scannedItemURL),
              !isGroupContainerOfInstalledApp(scannedItemURL),
        !isExcludedByConditions(normalizedItemPath: normalizedItemPath) else {

            return
        }

        collection.append(scannedItemURL)
    }

    private func isRelatedToInstalledApp(scannedItemURL: URL) -> Bool {
        let normalizedItemPath = scannedItemURL.path.matchFormat()

        let itemName = scannedItemURL.lastPathComponent
        if OrphanMatching.isNamedAfterPublisher(itemName: itemName, publisherKeys: installedPublisherKeys) {
            return true
        }
        if shortAppNames.contains(where: { OrphanMatching.startsWithShortAppName(itemName: itemName, appName: $0) }) {
            return true
        }

        for (_, cached) in cachedAppIdentifiers.enumerated() {
            // Only match if bundle ID or app name is at least 5 characters (avoids false positives from short words like "test", "alin", etc.)
            if !cached.formattedBundleId.isEmpty && cached.formattedBundleId.count >= 5 && normalizedItemPath.contains(cached.formattedBundleId) {
                return true
            }
            if !cached.formattedAppName.isEmpty && cached.formattedAppName.count >= 5 && normalizedItemPath.contains(cached.formattedAppName) {
                return true
            }

            // Check entitlements-based matching (using pre-formatted entitlements)
            for entitlementFormatted in cached.formattedEntitlements {
                if !entitlementFormatted.isEmpty && entitlementFormatted.count >= 5 && normalizedItemPath.contains(entitlementFormatted) {
                    return true
                }
            }

            // Check if the path contains /Containers or /Group Containers
            if scannedItemURL.path.contains("/Containers/") {
                let containerName = scannedItemURL.containerNameByUUID().matchFormat()
                if !cached.formattedBundleId.isEmpty && cached.formattedBundleId.count >= 5 && containerName.contains(cached.formattedBundleId) {
                    return true
                }
            }
        }
        return false
    }

    private func isExcludedByConditions(normalizedItemPath: String) -> Bool {

        for condition in conditions {
            // Ensure the condition's bundle_id matches an installed app (condition.bundle_id is already formatted in Conditions.swift)
            guard cachedAppIdentifiers.contains(where: { $0.formattedBundleId == condition.bundle_id || $0.formattedBundleId.contains(condition.bundle_id) }) else {
                continue
            }

            // Include keywords (condition.include is already formatted in Conditions.swift)
            if condition.include.contains(where: { normalizedItemPath.contains($0) }) {
                return true
            }

            // Include force
            if let includeForce = condition.includeForce,
               includeForce.contains(where: { normalizedItemPath.contains($0.path.matchFormat()) }) {
                return true
            }
        }

        return false
    }

    private func isUUIDFormatted(_ fileName: String) -> Bool {
        let uuidRegex = "^[0-9a-fA-F]{32}$" // UUID without dashes
        let regex = try? NSRegularExpression(pattern: uuidRegex)
        let range = NSRange(location: 0, length: fileName.utf16.count)
        return regex?.firstMatch(in: fileName, options: [], range: range) != nil
    }

    private func calculateFileDetails() {
        collection.forEach { path in
            let (size, activity) = sizeAndActivity(for: path)
            fileSize[path] = size
            fileActivity[path] = activity
            fileIcon[path] = getIconForFileOrFolderNS(atPath: path)
        }
    }

    private func updateAppState() {
        dispatchGroup.notify(queue: .main) {
            var updatedZombieFile = ZombieFile.empty
            updatedZombieFile.fileSize = self.fileSize
            updatedZombieFile.fileIcon = self.fileIcon
            updatedZombieFile.activity = self.fileActivity

            let totalSize = self.fileSize.values.reduce(0, +)
            let sizeString = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)

            Task { @MainActor in
                GlobalConsoleManager.shared.appendOutput("✓ Found \(self.collection.count) orphaned files (\(sizeString))\n", source: CurrentPage.orphans.title)
            }

            self.appState?.zombieFile = updatedZombieFile
            self.appState?.showProgress = false
        }
    }

}

/// Apps that are only present in the app folders as symbolic links, for example
/// "/Applications/Client Riot.app" -> "/Users/Shared/Riot Games/Riot Client.app".
/// Returns the info of the apps the links point to.
func appsInstalledThroughSymlinks(in folderPaths: [String]) -> [AppInfo] {
    let fileManager = FileManager.default
    var found: [AppInfo] = []
    var seenTargets = Set<String>()

    func scan(_ directory: URL) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []) else { return }

        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                guard entry.pathExtension == "app" else { continue }
                let target = entry.resolvingSymlinksInPath()
                guard target.pathExtension == "app",
                      seenTargets.insert(target.path).inserted,
                      let appInfo = AppInfoFetcher.getAppInfo(atPath: target) else { continue }
                found.append(appInfo)
            } else if values?.isDirectory == true, entry.pathExtension != "app" {
                // Same folders as the app list: subfolders are searched, bundles are not opened
                scan(entry)
            }
        }
    }

    for path in folderPaths where fileManager.fileExists(atPath: path) {
        scan(URL(fileURLWithPath: path))
    }
    return found
}
