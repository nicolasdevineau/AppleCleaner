//
//  Utilities.swift
//  PwareCleaner
//
//  Created by Alin Lupascu on 11/3/23.
//  Modified in the PwareCleaner fork of Pearcleaner (the git history shows the changes).
//

import Foundation
import SwiftUI
import AlinFoundation
import AppKit
import AudioToolbox
import OpenDirectory

func ifOSBelow(macOS major: Int, _ minor: Int = 0, _ patch: Int = 0) -> Bool {
    if !ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
    ) {
        return true
    } else {
        return false
    }
}

func playTrashSound(undo: Bool = false) {
    let soundName = undo ? "poof item off dock.aif" : "drag to trash.aif"
    let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/\(soundName)"
    let url = URL(fileURLWithPath: path)

    var soundID: SystemSoundID = 0
    AudioServicesCreateSystemSoundID(url as CFURL, &soundID)
    AudioServicesPlaySystemSound(soundID)
}


// Check if pwarecleaner symlink exists
func checkCLISymlink() -> Bool {
    let filePath = "/usr/local/bin/pwarecleaner"
    let fileManager = FileManager.default

    guard fileManager.fileExists(atPath: filePath) else { return false }

    do {
        let destination = try fileManager.destinationOfSymbolicLink(atPath: filePath)
        return destination == Bundle.main.executablePath
    } catch {
        return false
    }
}

// The command line link of the app's former name points to the former app: replace it by
// the link of the current name.
func fixLegacySymlink() {
    let formerName = FormerNameMigration.formerCLIName
    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: "/usr/local/bin/\(formerName)")) != nil else { return }
    manageSymlink(install: false, symlinkName: formerName)
    manageSymlink(install: true)
}

// Install/uninstall symlink for CLI
func manageSymlink(install: Bool, symlinkName: String = "pwarecleaner") {
    @AppStorage("settings.general.cli") var isCLISymlinked = false

    guard let appPath = Bundle.main.executablePath else {
        printOS("Error: Unable to get the executable path.")
        return
    }

    let symlinkPath = "/usr/local/bin/\(symlinkName)"
    // Not fileExists(atPath:): it follows the link, and a link to an app that was moved away
    // would look absent and could never be removed.
    let symlinkExists = (try? FileManager.default.attributesOfItem(atPath: symlinkPath)) != nil
    let binPathExists = directoryExists(at: "/usr/local/bin")

    if install && symlinkExists {
        printOS("Symlink already exists at \(symlinkPath). No action needed.")
        return
    }

    if !install && !symlinkExists {
        printOS("Symlink does not exist at \(symlinkPath). No action needed.")
        return
    }

    guard install else {
        // Remove the symlink using FileManagerUndo for safe trash deletion
        let _ = FileManagerUndo.shared.deleteFiles(at: [URL(fileURLWithPath: symlinkPath)], bundleName: "CLI-Symlink")
        return
    }

    Task {
        var result: (Bool, String) = (false, "")
        if symlinkName == "pwarecleaner" && HelperToolManager.shared.isHelperToolInstalled {
            // Typed helper operation: fixed link path, target checked against our own signature.
            result = await HelperToolManager.shared.installCLISymlink(target: appPath)
            if !result.0 { printOS("Symlink creation via helper failed: \(result.1)") }
        }
        if !result.0 {
            // No helper: ask for the administrator password (explicit consent each time).
            var command = binPathExists ? "" : "/bin/mkdir -p /usr/local/bin && "
            command += "/bin/ln -s \(shq(appPath)) \(shq(symlinkPath))"
            result = runWithAdminPrompt(command)
        }

        if !result.0 {
            printOS("Symlink creation failed: \(result.1)")
        }

        updateOnMain {
            isCLISymlinked = checkCLISymlink()
        }
    }
}

func directoryExists(at path: String) -> Bool {
    let fileManager = FileManager.default
    return fileManager.fileExists(atPath: path, isDirectory: nil)
}

/// Clean up all stale /tmp/pwarecleaner* directories
/// Used before creating new temp directories to avoid conflicts from previous failed operations
func cleanupPwareCleanerTempDirs() {
    let tmpDir = URL(fileURLWithPath: "/tmp")

    guard let contents = try? FileManager.default.contentsOfDirectory(
        at: tmpDir,
        includingPropertiesForKeys: nil
    ) else {
        return
    }

    for item in contents where item.lastPathComponent.hasPrefix("pwarecleaner") {
        try? FileManager.default.removeItem(at: item)
    }
}



// Open trash folder
func openTrash() {
    if let trashURL = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
        NSWorkspace.shared.open(trashURL)
    }
}

// Check if restricted app
func isRestricted(atPath path: URL) -> Bool {
    if path.path.contains("/Applications/Safari") || path.path.contains(Bundle.main.name) || path.path.contains("/Applications/Utilities") {
        return true
    } else {
        return false
    }
}


// Check app bundle architecture
func checkAppBundleArchitecture(at appBundlePath: String) -> Arch {
    return autoreleasepool {
        let bundleURL = URL(fileURLWithPath: appBundlePath)
        let infoPlistURL = bundleURL.appendingPathComponent("Contents/Info.plist")

        // Read Info.plist in autoreleasepool to release immediately
        let executableName: String? = autoreleasepool {
            guard let infoDict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
                return nil
            }
            return infoDict["CFBundleExecutable"] as? String
        }

        guard let execName = executableName else {
            return .empty
        }

        let executableURL = bundleURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(execName)

        // Use FileHandle to read only the header bytes needed for architecture detection
        guard let fileHandle = try? FileHandle(forReadingFrom: executableURL) else {
            return .empty
        }
        defer {
            try? fileHandle.close()
        }

        // Read first 8 bytes for magic and initial header
        guard let headerData = try? fileHandle.read(upToCount: 8), headerData.count >= 4 else {
            return .empty
        }

        // Check for fat (universal) binary
        let magic = headerData.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        let FAT_MAGIC: UInt32 = 0xcafebabe

        if magic == FAT_MAGIC {
            // Fat binary - read architecture count
            guard headerData.count >= 8 else { return .empty }
            let numArchs = headerData.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

            // Read all architecture headers at once (20 bytes each)
            let archHeadersSize = Int(numArchs) * 20
            guard let archHeadersData = try? fileHandle.read(upToCount: archHeadersSize),
                  archHeadersData.count == archHeadersSize else {
                return .empty
            }

            var archs: [Arch] = []
            var offset = 0
            for _ in 0..<numArchs {
                let archData = archHeadersData[offset..<(offset + 20)].withUnsafeBytes { ptr in
                    FatArch(
                        cpuType: ptr.load(fromByteOffset: 0, as: UInt32.self).bigEndian,
                        cpuSubtype: ptr.load(fromByteOffset: 4, as: UInt32.self).bigEndian,
                        offset: ptr.load(fromByteOffset: 8, as: UInt32.self).bigEndian,
                        size: ptr.load(fromByteOffset: 12, as: UInt32.self).bigEndian,
                        align: ptr.load(fromByteOffset: 16, as: UInt32.self).bigEndian
                    )
                }
                if archData.cpuType == 0x0100000c { archs.append(.arm) }
                else if archData.cpuType == 0x01000007 { archs.append(.intel) }
                offset += 20
            }
            return archs.count == 1 ? archs.first! : .universal
        } else {
            // Single architecture Mach-O binary: read cpu type from header
            guard headerData.count >= 8 else { return .empty }

            // Check magic number for 64-bit Mach-O
            let magic = headerData.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self) }

            if magic == 0xfeedfacf || magic == 0xcffaedfe {
                // 64-bit Mach-O - read CPU type
                let cputypeLittle = headerData.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self) }
                let cputypeBig = headerData.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

                // ARM64 detection
                if cputypeLittle == 0x0100000c || cputypeBig == 0x0c000001 {
                    return .arm
                }
                // x86_64 detection
                else if cputypeLittle == 0x01000007 || cputypeBig == 0x07000001 {
                    return .intel
                }
            } else if magic == 0xfeedface || magic == 0xcefaedfe {
                // 32-bit Mach-O (less common)
                let cputypeLittle = headerData.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self) }
                let cputypeBig = headerData.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

                // ARM64 and x86_64 with 32-bit magic (edge case)
                if cputypeLittle == 0x0100000c || cputypeBig == 0x0c000001 {
                    return .arm
                }
                else if cputypeLittle == 0x01000007 || cputypeBig == 0x07000001 {
                    return .intel
                }
            }

            return .empty
        }
    }
}


// Main function that now directly uses the Mach-O helper
func thinAppBundleArchitecture(at appBundlePath: URL, of arch: Arch, multi: Bool = false, dryRun: Bool = false, showAlert: Bool = true) -> (Bool, [String: UInt64]?) {
    // Reset bundle size to 0 before starting (only for real thinning)
    if !dryRun {
        updateOnMain {
            if let index = AppState.shared.sortedApps.firstIndex(where: { $0.path == appBundlePath }) {
                var updatedAppInfo = AppState.shared.sortedApps[index]
                updatedAppInfo.bundleSize = 0
                AppState.shared.sortedApps[index] = updatedAppInfo
            }
        }
    }
    
    // Use privileged helper if installed and needed, otherwise fallback to bundle thinning
    var success: Bool
    var sizes: [String: UInt64]?
    
    if dryRun {
        // For dry run, always use direct calculation without helper tools
        let result = thinAppBundle(at: appBundlePath, dryRun: true)
        success = result.0
        sizes = result.1
    } else if HelperToolManager.shared.isHelperToolInstalled {
        // Use privileged bundle thinning - helper handles the entire bundle with elevated privileges
        let semaphore = DispatchSemaphore(value: 0)
        success = false
        sizes = nil
        
        Task {
            let result = await HelperToolManager.shared.runBundleThinning(bundlePath: appBundlePath.path)
            success = result.0
            if result.0, !result.2.isEmpty {
                sizes = result.2
            }
            semaphore.signal()
        }
        semaphore.wait()
        
        if !success {
            // Helper tool failed, fallback to bundle thinning
            let result = thinAppBundle(at: appBundlePath)
            success = result.0
            sizes = result.1
        }
    } else {
        // No helper tool installed, use comprehensive bundle thinning
        let result = thinAppBundle(at: appBundlePath)
        success = result.0
        sizes = result.1
    }

    // Update the app bundle timestamp to refresh Finder (only for real thinning)
    if success && !dryRun {
        if !multi {
            // Update app sizes after lipo in sortedApps array and the AppInfo active object
            AppState.shared.getBundleSize(for: AppState.shared.appInfo) { newSize in
                let newFileSize = totalSizeOnDisk(for: AppState.shared.appInfo.path)
                updateOnMain {
                    // Create a new appInfo instance with updated size values
                    var updatedAppInfo = AppState.shared.appInfo
                    updatedAppInfo.bundleSize = newSize
                    updatedAppInfo.fileSize[AppState.shared.appInfo.path] = newFileSize
                    updatedAppInfo.arch = isOSArm() ? .arm : .intel
                    // Replace the whole appInfo object
                    AppState.shared.appInfo = updatedAppInfo

                    // Show savings information if we have size data
                    if showAlert {
                        if let bundleSizes = sizes,
                           let preSize = bundleSizes["pre"],
                           let postSize = bundleSizes["post"] {
                            let savingsPercentage = Int((Double(preSize - postSize) / Double(preSize)) * 100)
                            let title = String(format: NSLocalizedString("Space Savings: %d%%", comment: "Lipo result title"), savingsPercentage)
                            let message = String(format: NSLocalizedString("Bundle thinning complete.\nTotal space saved from all binaries in bundle.", comment: "Lipo result message"))
                            showCustomAlert(title: title, message: message, style: .informational)
                        }
                    }
                }
            }
        } else { // Update the appInfo in sortedApps array
            let calculatedSize = totalSizeOnDisk(for: appBundlePath)
            DispatchQueue.main.async {
                // Update the array
                if let index = AppState.shared.sortedApps.firstIndex(where: { $0.path == appBundlePath }) {
                    var updatedAppInfo = AppState.shared.sortedApps[index]
                    updatedAppInfo.bundleSize = calculatedSize
                    updatedAppInfo.arch = isOSArm() ? .arm : .intel
                    AppState.shared.sortedApps[index] = updatedAppInfo
                }
            }
        }
    }

    return (success, sizes)
}



// Check if app is running before deleting app files
func killApp(appId: String) async {
    terminateRunningApps(bundleIdentifier: appId)
}

/// Asks every running instance of an app to quit. Synchronous, for the command line.
func terminateRunningApps(bundleIdentifier: String) {
    let runningApps = NSWorkspace.shared.runningApplications
    for app in runningApps {
        if app.bundleIdentifier == bundleIdentifier {
            app.terminate()
        }
    }
}


//MARK: Broken on 13.0
// Open app settings
//func openAppSettings() {
//    if #available(macOS 14.0, *) {
//        @Environment(\.openSettings) var openSettings
//        openSettings()
//    } else {
//        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
//    }
//}


func openAppSettingsWindow(tab: CurrentTabView? = nil, updater: Updater) {
    // Determine which tab to open:
    // 1. If caller explicitly passes a tab (not nil), use it and save as new preference
    // 2. Otherwise, check for saved tab preference
    // 3. If no saved preference, default to .general

    if let requestedTab = tab {
        // Explicit tab request - use it and save as new preference
        UserDefaults.standard.set(requestedTab.rawValue, forKey: "settings.general.selectedTab")
    } else if UserDefaults.standard.object(forKey: "settings.general.selectedTab") == nil {
        // No saved preference - default to general and save it
        UserDefaults.standard.set(CurrentTabView.general.rawValue, forKey: "settings.general.selectedTab")
    }
    // Otherwise, use the existing saved preference (no need to set it again)

    // Note: Tab changes during use are handled by @AppStorage in SettingsView

    // Create SettingsView with environment objects
    let settingsView = SettingsView()
        .environmentObject(AppState.shared)
        .environmentObject(Locations())
        .environmentObject(FolderSettingsManager.shared)
        .environmentObject(updater)
        .environmentObject(PermissionManager.shared)
        .frame(width: 800, height: 710)
        .navigationTitle("")

    // Open using WindowManager
    WindowManager.shared.open(
        id: "settings",
        with: settingsView,
        width: 800,
        height: 710,
        resizable: false,
        toolbarStyle: .unified
    )
}

// Get user profile picture
struct UserProfile {
    let firstName: String?
    let image: NSImage?
}

func getUserProfile() async -> UserProfile {
    // Use Task.detached to completely break QoS inheritance and escalation
    // This prevents the system from escalating to match the caller's QoS
    await Task.detached(priority: .medium) {
        do {
            let session = ODSession.default()
            let node = try ODNode(session: session, type: UInt32(kODNodeTypeLocalNodes))
            let record = try node.record(
                withRecordType: kODRecordTypeUsers,
                name: NSUserName(),
                attributes: ["dsAttrTypeStandard:RealName",
                             kODAttributeTypeJPEGPhoto]
            )

            // First name
            var firstName: String? = nil
            if let realName = (try? record.values(forAttribute: "dsAttrTypeStandard:RealName") as? [String])?.first {
                firstName = realName.components(separatedBy: " ").first
            }

            // JPEG photo
            var resizedImage: NSImage? = nil
            if let dataList = try? record.values(forAttribute: kODAttributeTypeJPEGPhoto) as? [Data],
               let data = dataList.first,
               let img = NSImage(data: data) {
                let targetSize = NSSize(width: 50, height: 50)

                // Pre-render resized image (must run on main thread)
                // Note: NSImage Sendable conformance requires macOS 14+, but we ensure thread safety via DispatchQueue.main
                resizedImage = await withCheckedContinuation { continuation in
                    DispatchQueue.main.async {
                        let resized = NSImage(size: targetSize, flipped: false) { rect in
                            img.draw(in: rect,
                                    from: NSRect(origin: .zero, size: img.size),
                                    operation: .copy,
                                    fraction: 1.0)
                            return true
                        }
                        continuation.resume(returning: resized)
                    }
                }
            }

            return UserProfile(firstName: firstName, image: resizedImage)
        } catch {
            printOS("Failed fetching user profile: \(error)")
            return UserProfile(firstName: nil, image: nil)
        }
    }.value
}

// Check if file/folder name has localized variant
func showLocalized(url: URL) -> String {
    guard FileManager.default.fileExists(atPath: url.path) else {
        return url.lastPathComponent
    }
    do {
        // Retrieve the localized name
        let resourceValues = try url.resourceValues(forKeys: [.localizedNameKey])
        if let localizedName = resourceValues.localizedName {
            return localizedName
        }
    } catch {
        logOS("Error retrieving localized name: \(error)")
    }
    // Return the last path component as a fallback
    return url.lastPathComponent
}

extension URL {
    func localizedName() -> String {
        do {
            let resourceValues = try self.resourceValues(forKeys: [.localizedNameKey])
            return resourceValues.localizedName?.replacingOccurrences(of: ".app", with: "") ?? self.lastPathComponent.replacingOccurrences(of: ".app", with: "")
        } catch {
            logOS("Error getting localized name: \(error)")
            return self.lastPathComponent.replacingOccurrences(of: ".app", with: "")
        }
    }
}

extension String {
    func localizedName() -> String {
        let url = URL(fileURLWithPath: self)
        do {
            let resourceValues = try url.resourceValues(forKeys: [.localizedNameKey])
            return resourceValues.localizedName?.replacingOccurrences(of: ".app", with: "") ?? self
        } catch {
            logOS("Error getting localized name: \(error)")
            return self
        }
    }
}

extension String {
    func pathWithArrows(separatorColor: Color = .secondary, separatorFont: Font = .caption) -> some View {
        let components = self.dropFirst().components(separatedBy: "/").filter { !$0.isEmpty }

        return HStack(spacing: 4) {
            ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                Group {
                    Text(component)

                    if index < components.count - 1 {
                        Image(systemName: "chevron.right")
                            .font(separatorFont)
                            .foregroundStyle(separatorColor)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
        }
    }
}

extension URL {
    /// Returns the bundle name of the container by its UUID if found.
    func containerNameByUUID() -> String {
        // Extract the last path component, which should be the UUID
        let uuid = self.lastPathComponent

        // Ensure the UUID matches the expected pattern.
        let uuidRegex = try! NSRegularExpression(
            pattern: "^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$",
            options: .caseInsensitive
        )
        let range = NSRange(location: 0, length: uuid.utf16.count)
        guard uuidRegex.firstMatch(in: uuid, options: [], range: range) != nil else {
            //            printOS("The URL does not point to a valid UUID container.")
            return ""
        }

        // Path to the Containers directory.
        let containersPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers")

        do {
            // List all directories in the Containers folder.
            let containerDirectories = try FileManager.default.contentsOfDirectory(
                at: containersPath,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )

            // Iterate over each directory to find a match with the UUID.
            for directory in containerDirectories {
                let directoryName = directory.lastPathComponent

                if directoryName == uuid {
                    // Attempt to read the metadata plist file.
                    let metadataPlistURL = directory.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")

                    if let metadataDict = NSDictionary(contentsOf: metadataPlistURL),
                       let applicationBundleID = metadataDict["MCMMetadataIdentifier"] as? String {
                        return applicationBundleID
                    }
                }
            }
        } catch {
            logOS("Error accessing the Containers directory: \(error)")
        }

        // Return nil if no matching UUID is found.
        return ""
    }
}

// Removes the sidebar toggle button from the toolbar.
extension View {
    func removeSidebarToggle() -> some View {
        self.toolbar(removing: .sidebarToggle)
    }
}

// Drag window by background
extension View {
    // Helper function to apply the movable background window
    func movableByWindowBackground() -> some View {
        self.background(MovableWindowAccessor())
    }
}

// Custom NSWindow accessor to modify window properties
struct MovableWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let nsView = NSView()

        DispatchQueue.main.async {
            if let window = nsView.window {
                // Enable dragging by the window's background
                window.isMovableByWindowBackground = true
            }
        }

        return nsView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}


// Return image for different folders
func folderImages(for path: String) -> AnyView? {
    @Environment(\.colorScheme) var colorScheme

    if path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/") {
        return AnyView(
            Image(systemName: "shippingbox.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 13)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                .help("Container")
        )
    } else if path.contains("/Library/Application Scripts/") {
        return AnyView(
            Image(systemName: "applescript.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 13)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                .help("Application Script")
        )
    } else if path.contains(".plist") {
        return AnyView(
            Image(systemName: "doc.badge.gearshape.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 13)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                .help("Plist File")
        )
    }

    // Return nil if no conditions are met
    return nil
}


// Check if app bundle is nested
func isNested(path: URL) -> Bool {
    let applicationsPath = "/Applications"
    let homeApplicationsPath = "\(home)/Applications"

    guard path.path.contains("Applications") else {
        return false
    }

    // Get the parent directory of the app
    let parentDirectory = path.deletingLastPathComponent().path

    // Check if the parent directory is not directly /Applications or ~/Applications
    return parentDirectory != applicationsPath && parentDirectory != homeApplicationsPath
}


// Date formatter for metadata
func formattedMDDate(from date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .long
    formatter.timeZone = .current // Use the current timezone
    return formatter.string(from: date)
}



// --- Extend String to remove periods, spaces and lowercase the string
extension String {
    func matchFormat() -> String {
        // Optimized version: directly build result string without intermediate array
        var result = ""
        result.reserveCapacity(self.count) // Pre-allocate to avoid reallocation

        // Iterate unicode scalars and append alphanumerics directly
        for scalar in self.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
            }
        }

        // Lowercase the result
        result = result.lowercased()

        // If the result is empty after processing, return the original string
        // to avoid false matches with empty string comparisons
        return result.isEmpty ? self : result
    }
}


// --- Returns comma separated string as array of strings
extension String {
    func toConditionFormat() -> [String] {
        if self.isEmpty {
            return []
        }
        return self.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

func sendStartNotificationFW() {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("PwareCleaner.StartFileWatcher"), object: nil, userInfo: nil, deliverImmediately: true)
}

func sendStopNotificationFW() {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("PwareCleaner.StopFileWatcher"), object: nil, userInfo: nil, deliverImmediately: true)
}

func formatRelativeTime(_ date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    // .full: in French the abbreviated style printed "Mis à jour -27 s" instead of
    // "il y a 27 secondes" (seen on macOS 27.3).
    formatter.unitsStyle = .full
    return formatter.localizedString(for: date, relativeTo: Date())
}

/// Generate system and PwareCleaner environment information string for debugging
func getSystemDebugString() -> String {
    let processInfo = ProcessInfo.processInfo
    let osVersion = processInfo.operatingSystemVersionString
    let osVersionParts = processInfo.operatingSystemVersion
    let pcVersion = Bundle.main.version
    let pcBuild = Bundle.main.buildVersion
    let pcBundleID = Bundle.main.bundleIdentifier ?? "unknown"

    // Architecture info
    #if arch(arm64)
    let archRunning = "arm64 (Apple Silicon)"
    #elseif arch(x86_64)
    let archRunning = "x86_64 (Intel)"
    #else
    let archRunning = "unknown"
    #endif

    // Memory info
    let physicalMemory = processInfo.physicalMemory
    let memoryFormatted = formatBytes(Int64(physicalMemory))

    // Processor info
    let processorCount = processInfo.processorCount
    let activeProcessorCount = processInfo.activeProcessorCount

    // System uptime
    let uptime = processInfo.systemUptime
    let uptimeFormatted = formatTimeInterval(uptime)

    // PwareCleaner memory usage
    var taskInfo = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size)/4
    let result = withUnsafeMutablePointer(to: &taskInfo) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    let memoryUsage = result == KERN_SUCCESS ? formatBytes(Int64(taskInfo.resident_size)) : "unknown"

    // Full Disk Access status
    let hasFullDiskAccess = FileManager.default.isReadableFile(atPath: "/Library/Application Support/com.apple.TCC/TCC.db")

    return """

    ====================================
    System & PwareCleaner Debug Info
    ====================================
    PwareCleaner Version: \(pcVersion) (Build \(pcBuild))
    Bundle ID: \(pcBundleID)
    Running Architecture: \(archRunning)
    Memory Usage: \(memoryUsage)
    ====================================
    macOS Version: \(osVersion)
    macOS Build: \(osVersionParts.majorVersion).\(osVersionParts.minorVersion).\(osVersionParts.patchVersion)
    ====================================
    System Memory: \(memoryFormatted)
    Processor Cores: \(processorCount) total, \(activeProcessorCount) active
    System Uptime: \(uptimeFormatted)
    ====================================
    Full Disk Access: \(hasFullDiskAccess ? "✓ Granted" : "✗ Not Granted")
    ====================================
    Timestamp: \(Date().description)
    ====================================
    """
}

/// Format time interval into human-readable string
private func formatTimeInterval(_ interval: TimeInterval) -> String {
    let days = Int(interval) / 86400
    let hours = (Int(interval) % 86400) / 3600
    let minutes = (Int(interval) % 3600) / 60

    if days > 0 {
        return "\(days)d \(hours)h \(minutes)m"
    } else if hours > 0 {
        return "\(hours)h \(minutes)m"
    } else {
        return "\(minutes)m"
    }
}

/// Format bytes into human-readable string
func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useAll]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

// MARK: - Shell quoting for privileged commands
/// Quotes a value as a single POSIX shell word: wraps it in single quotes and escapes any
/// embedded single quote. Every path, name or label interpolated into a command that may run
/// as root MUST go through this, otherwise a file name such as `$(…)` or `"; …` is executed.
func shq(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// MARK: - Private system frameworks
/// PackageKit, CommerceKit and StoreFoundation are private frameworks of macOS. They are
/// weak-linked so that the app still starts on a system that no longer ships one of them.
/// Calling into a framework that is absent crashes, so the code that needs one asks here first.
enum PrivateFrameworks {
    /// Package receipts and their lists of files (PackageKit).
    static let hasPackageKit: Bool = hasClasses(["PKReceipt", "PKBOM"])

    /// The folder where the App Store keeps its downloads (CommerceKit).
    static let hasDownloadDirectory: Bool = hasFunction("CKDownloadDirectory")

    /// App Store downloads (CommerceKit and StoreFoundation).
    static let hasAppStoreDownloads: Bool = hasDownloadDirectory
        && hasClasses(["CKPurchaseController", "CKDownloadQueue", "SSPurchase", "SSDownloadMetadata"])

    private static func hasClasses(_ names: [String]) -> Bool {
        names.allSatisfy { NSClassFromString($0) != nil }
    }

    private static func hasFunction(_ name: String) -> Bool {
        // RTLD_DEFAULT: search every image loaded in the process.
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) != nil
    }
}

// MARK: - Administrator prompt
/// Runs `command` as root through Authorization Services: macOS asks for an administrator
/// password every time. Used, instead of the always-on helper, for the rare operations that
/// cannot be reduced to a typed helper call. Every interpolated value must go through `shq`.
func runWithAdminPrompt(_ command: String) -> (Bool, String) {
    // Authorization Services only reports whether the prompt succeeded, not the command's exit
    // status, so the shell prints it on a marker line that is parsed and removed here.
    let marker = "__PWARECLEANER_EXIT_STATUS="
    // The root shell inherits the app's environment. A fixed PATH keeps a command written
    // without its folder from being looked up in a folder the user can write (Homebrew's,
    // for instance, when the app was started from a terminal).
    let systemPath = "PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH; "
    let (authorized, output) = performPrivilegedCommands(commands: "\(systemPath){ \(command) ; } 2>&1; echo \"\(marker)$?\"")
    guard authorized else { return (false, output) }
    var lines = output.components(separatedBy: "\n")
    while let last = lines.last, last.isEmpty { lines.removeLast() }
    guard let last = lines.last, last.hasPrefix(marker), let status = Int(last.dropFirst(marker.count)) else {
        return (false, output)
    }
    lines.removeLast()
    return (status == 0, lines.joined(separator: "\n"))
}

// MARK: - Privileged shell commands (administrator prompt only)
/// Runs a root shell command behind the administrator password prompt. The privileged helper
/// no longer runs shell commands at all: it only exposes typed operations
/// (see HelperToolProtocol). Every interpolated value must go through `shq`.
func runSUCommand(
    _ command: String,
    errorContext: String? = nil,
    throwOnFailure: Bool = false
) async throws -> (success: Bool, output: String) {
    let (success, output) = runWithAdminPrompt(command)

    if !success, let context = errorContext {
        printOS("\(context): \(output)")
    }
    if throwOnFailure && !success {
        throw NSError(domain: "SU Command", code: 1, userInfo: [NSLocalizedDescriptionKey: output])
    }
    return (success, output)
}

/// A path inside the user's private temporary folder (not the shared /tmp, where another
/// account could create the same name first).
func privateTempPath(_ name: String) -> String {
    (NSTemporaryDirectory() as NSString).appendingPathComponent(name)
}


// MARK: - User content protection (PwareCleaner fork)
//
// Leftover search also scans folders where people keep their own work (e.g. ~/Documents).
// A folder there that merely shares an app's name (e.g. ~/Documents/OpenSCAD) used to be
// pre-selected and deleted with the app (upstream issue #587). Such paths are still listed,
// but never selected automatically: the user has to tick them explicitly.

/// Folders under the home directory that hold user-created content.
private let userContentFolderNames = ["Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures", "Public"]

/// True when `url` is user content that must not be selected for deletion automatically:
/// anything inside ~/Documents, ~/Desktop, ~/Downloads, ~/Movies, ~/Music, ~/Pictures, ~/Public,
/// iCloud Drive (~/Library/Mobile Documents), or a non-hidden item directly in the home folder.
func isUserContentPath(_ url: URL) -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(home + "/") else { return false }

    let relative = String(path.dropFirst(home.count + 1))
    let components = relative.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard let first = components.first else { return false }

    if userContentFolderNames.contains(first) { return true }
    if components.count >= 2, first == "Library", components[1] == "Mobile Documents" { return true }
    // Direct child of the home folder that is not hidden (hidden ones like ~/.config are app data).
    if components.count == 1, !first.hasPrefix(".") { return true }
    return false
}

/// Removes user content paths from an automatic selection.
func excludingUserContent<S: Sequence>(_ urls: S) -> Set<URL> where S.Element == URL {
    Set(urls.filter { !needsExplicitSelection($0) })
}

/// Shared app-group data (~/Library/Group Containers) can belong to several apps of a vendor:
/// like personal folders, it is listed but never selected automatically.
func needsExplicitSelection(_ url: URL) -> Bool {
    isUserContentPath(url) || url.path.contains("/Library/Group Containers/")
}

/// Small warning shown next to a file that lives in a user content folder.
struct UserContentWarningBadge: View {
    let path: URL

    var body: some View {
        if isUserContentPath(path) {
            Label("Personal folder: not selected automatically, check before deleting", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.orange)
                .help("This item is in a personal folder (Documents, Desktop, home…). It may contain your own files, so it is not selected automatically. Check its contents before selecting it.")
        } else if needsExplicitSelection(path) {
            Label("Shared app data: not selected automatically", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.orange)
                .help("This is a Group Container: data shared by apps of the same developer. No installed app claims it, but it is not selected automatically. Check before selecting it.")
        }
    }
}


// MARK: - Last activity of orphaned items ("safe to delete")
/// Facts gathered from file system dates, used to tell whether an orphaned item has been
/// left untouched for a while. Nothing here is a guess: if a date cannot be read, the item
/// is reported as incomplete and is never marked safe.
struct ActivityInfo: Hashable {
    /// Most recent creation, modification (or read, see `includesReads`) date found in the item.
    let lastActivity: Date?
    /// True when every file and folder inside the item could be examined.
    let complete: Bool
    /// True when last-read dates were taken into account (the volume records every read).
    let includesReads: Bool
}

/// UserDefaults key and default for the "safe to delete" threshold, in days.
let safeOrphanDaysKey = "settings.orphans.safeAfterDays"
let safeOrphanDaysDefault = 90
let safeOrphanDayChoices = [30, 90, 180, 365]

/// Whether the volume holding `url` updates the last-read date on every read (APFS
/// "strictatime"). Without it, macOS only updates that date when it is older than the last
/// modification, so most reads leave no trace and cannot be relied on.
func volumeRecordsEveryRead(_ url: URL) -> Bool {
    var info = statfs()
    guard statfs(url.path, &info) == 0 else { return false }
    let flags = UInt32(truncatingIfNeeded: info.f_flags)
    let noAccessTime = UInt32(truncatingIfNeeded: MNT_NOATIME)
    let strictAccessTime = UInt32(truncatingIfNeeded: MNT_STRICTATIME)
    return flags & noAccessTime == 0 && flags & strictAccessTime != 0
}

/// Size (same logic as `totalSizeOnDisk`) and last activity of an item, in a single pass.
/// Folder last-read dates are ignored: listing a folder, as this scan does, counts as a read.
func sizeAndActivity(for url: URL) -> (size: Int64, activity: ActivityInfo) {
    let fileManager = FileManager.default
    let useReads = volumeRecordsEveryRead(url)
    let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey, .creationDateKey, .contentAccessDateKey]
    var size: Int64 = 0
    var latest: Date?
    var complete = true

    func note(_ values: URLResourceValues?) {
        guard let values else { complete = false; return }
        var dates = [values.contentModificationDate, values.creationDate]
        if useReads && values.isDirectory != true {
            dates.append(values.contentAccessDate)
        }
        if values.contentModificationDate == nil { complete = false }
        for case let date? in dates where latest == nil || date > latest! {
            latest = date
        }
    }

    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        return (0, ActivityInfo(lastActivity: nil, complete: false, includesReads: useReads))
    }

    note(try? url.resourceValues(forKeys: Set(keys)))

    if isDirectory.boolValue {
        if let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: keys, errorHandler: { _, _ in
            complete = false
            return true
        }) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: Set(keys))
                if let fileSize = values?.fileSize {
                    size += Int64(fileSize)
                }
                note(values)
            }
        } else {
            complete = false
        }
    } else if let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
        size = Int64(fileSize)
    }

    return (size, ActivityInfo(lastActivity: latest, complete: complete, includesReads: useReads))
}

/// An orphaned item is "safe to delete" when it was examined completely, is not personal or
/// shared data (see `needsExplicitSelection`), and shows no activity for `days` days.
func isSafeOrphan(_ url: URL, info: ActivityInfo?, days: Int, now: Date = Date()) -> Bool {
    guard let info, info.complete, let last = info.lastActivity, !needsExplicitSelection(url) else {
        return false
    }
    return last <= now.addingTimeInterval(-Double(days) * 86_400)
}

/// Green badge shown next to orphaned items that are safe to delete.
struct SafeOrphanBadge: View {
    let path: URL
    let info: ActivityInfo?
    @AppStorage(safeOrphanDaysKey) private var safeDays: Int = safeOrphanDaysDefault

    var body: some View {
        if isSafeOrphan(path, info: info, days: safeDays), let info, let last = info.lastActivity {
            Label("Safe to delete", systemImage: "checkmark.seal.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
                .help(helpText(info: info, last: last))
        }
    }

    private func helpText(info: ActivityInfo, last: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: last, to: Date()).day ?? 0
        let date = last.formatted(date: .abbreviated, time: .omitted)
        var text = String(localized: "No activity for \(days) days (last on \(date)).")
        if !info.includesReads {
            text += "\n" + String(localized: "Based on modification dates only: this disk does not record every read.")
        }
        return text
    }
}


// MARK: - Trash errors and Full Disk Access
/// Text of the "trash error" banner. macOS protects app data folders (Containers, Group
/// Containers…) even from root: only an app with Full Disk Access may move them.
func trashErrorMessage() -> String {
    var text = String(localized: "A trash error has occurred, please open the debug window(⌘+D) to see what went wrong or try again")
    if PermissionManager.shared.results?.fullDiskAccess == false {
        text += "\n\n" + String(localized: "PwareCleaner does not have Full Disk Access: macOS blocks moving app data folders (such as ~/Library/Containers) without it. Grant it in System Settings > Privacy & Security > Full Disk Access, then relaunch PwareCleaner.")
    }
    return text
}

func openFullDiskAccessSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
        NSWorkspace.shared.open(url)
    }
}
