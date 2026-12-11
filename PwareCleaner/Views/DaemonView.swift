//
//  DaemonView.swift
//  PwareCleaner
//
//  Created by Alin Lupascu on 8/10/25.
//  Modified in the PwareCleaner fork of Pearcleaner (the git history shows the changes).
//

import SwiftUI
import ServiceManagement
import os
import AlinFoundation

/// launchd label -> state found by `launchctl list`, and the listing it came from
/// ("user": run as the user; "system": run as root by the helper).
typealias RuntimeStatusMap = [String: (pid: String?, status: String, isLoaded: Bool, context: String)]

struct LaunchItem: Identifiable, Hashable, Equatable {
    let id = UUID()
    let label: String
    let path: String
    let domain: String // user, system, gui, etc.
    let status: String // loaded, unloaded, error
    let pid: String?
    let type: LaunchItemType
    let bundlePath: String?
    let embeddedPlistPaths: [String] // Additional embedded plist locations
    /// Set when the app, program or file that the service needs is gone (see OrphanedServices).
    var orphanReason: OrphanedServices.Reason? = nil
    /// Registered by an app through SMAppService (Service Management).
    var isSubmittedByServiceManagement: Bool = false

    var isOrphaned: Bool { orphanReason != nil }

    enum LaunchItemType: String, CaseIterable {
        case agent = "Launch Agent"
        case daemon = "Launch Daemon"
        case service = "XPC Service"

        var title: String {
            switch self {
            case .agent: return String(localized: "Launch Agent")
            case .daemon: return String(localized: "Launch Daemon")
            case .service: return String(localized: "XPC Service")
            }
        }

        var systemImage: String {
            switch self {
            case .agent: return "person.circle"
            case .daemon: return "gear.circle"
            case .service: return "network.circle"
            }
        }
    }
}

struct DaemonView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @State private var launchItems: [LaunchItem] = []
    @State private var isLoading: Bool = false
    @State private var lastRefreshDate: Date?
    @State private var selectedFilter: LaunchItemFilter = .all
    @State private var searchText: String = ""
    @State private var isRemovingOrphans: Bool = false
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    
    enum LaunchItemFilter: String, CaseIterable {
        case all = "All"
        case loaded = "Loaded"
        case unloaded = "Unloaded"
        case running = "Running"
        case agents = "Launch Agents"
        case daemons = "Launch Daemons"
        case services = "XPC Services"
        case orphaned = "Orphaned"

        var title: String {
            switch self {
            case .all: return String(localized: "All")
            case .loaded: return String(localized: "Loaded")
            case .unloaded: return String(localized: "Unloaded")
            case .running: return String(localized: "Running")
            case .agents: return String(localized: "Launch Agents")
            case .daemons: return String(localized: "Launch Daemons")
            case .services: return String(localized: "XPC Services")
            case .orphaned: return String(localized: "Orphaned")
            }
        }

        var systemImage: String {
            switch self {
            case .all: return "list.bullet"
            case .loaded: return "checkmark.circle"
            case .unloaded: return "xmark.circle"
            case .running: return "play.circle"
            case .agents: return "person.circle"
            case .daemons: return "gear.circle"
            case .services: return "network"
            case .orphaned: return "exclamationmark.triangle"
            }
        }
    }

    /// Orphans among the services the page shows (Apple's are never listed).
    private var orphanedItems: [LaunchItem] {
        launchItems.filter { $0.isOrphaned && !$0.label.hasPrefix("com.apple.") }
    }
    
    private var filteredItems: [LaunchItem] {
        var items = launchItems.filter { !$0.label.hasPrefix("com.apple.") }

        // Apply search filter
        if !searchText.isEmpty {
            items = items.filter { item in
                item.label.localizedCaseInsensitiveContains(searchText) ||
                item.path.localizedCaseInsensitiveContains(searchText) ||
                (item.bundlePath?.localizedCaseInsensitiveContains(searchText) ?? false)
            }
        }
        
        // Apply type/status filter
        switch selectedFilter {
        case .all:
            return items
        case .loaded:
            return items.filter { isItemLoaded($0) }
        case .unloaded:
            return items.filter { !isItemLoaded($0) }
        case .running:
            return items.filter { isItemRunning($0) }
        case .agents:
            return items.filter { $0.type == .agent }
        case .daemons:
            return items.filter { $0.type == .daemon }
        case .services:
            return items.filter { $0.type == .service }
        case .orphaned:
            return items.filter { $0.isOrphaned }
        }
    }
    
    private func isItemLoaded(_ item: LaunchItem) -> Bool {
        // Simple logic: if status is "Not Loaded", it's not loaded
        // If it has any other status, it was found in launchctl list and is loaded
        return item.status != "Not Loaded"
    }

    private func isItemRunning(_ item: LaunchItem) -> Bool {
        LaunchStatusInfo(status: item.status, pid: item.pid).isRunning
    }
    
    private func friendlyStatus(for item: LaunchItem) -> String {
        LaunchStatusInfo(status: item.status, pid: item.pid).text
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            
            // Search bar
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                TextField("Search...", text: $searchText)
                    .textFieldStyle(.plain)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            .controlGroup(Capsule(style: .continuous), level: .primary)
            .padding(.top, 5)

            if isLoading {
                VStack(alignment: .center, spacing: 10) {
                    Spacer()
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Loading launch services...")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if filteredItems.isEmpty {
                VStack(alignment: .center) {
                    Spacer()
                    Image(systemName: selectedFilter.systemImage)
                        .font(.system(size: 48))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text(launchItems.isEmpty ? "No launch services found" : "No items match the current filters")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    if !searchText.isEmpty {
                        Text("Try adjusting your search or filters")
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                
                // Stats header
                HStack {
                    Text("\(filteredItems.count) services")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    if selectedFilter == .all && !launchItems.isEmpty {
                        let loadedCount = filteredItems.filter { isItemLoaded($0) }.count
                        let unloadedCount = filteredItems.count - loadedCount

                        Text(verbatim: "•")
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                        Text("\(loadedCount) loaded")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.blue)

                        Text(verbatim: "•")
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                        Text("\(unloadedCount) not loaded")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.orange)

                        let orphanCount = filteredItems.filter(\.isOrphaned).count
                        if orphanCount > 0 {
                            Text(verbatim: "•")
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                            Button {
                                selectedFilter = .orphaned
                            } label: {
                                Text("\(orphanCount) orphaned")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .help("Show only the orphaned services")
                        }
                    }

                    Spacer()

                    if let lastRefresh = lastRefreshDate {
                        TimelineView(.periodic(from: lastRefresh, by: 1.0)) { _ in
                            Text("Updated \(formatRelativeTime(lastRefresh))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        }
                    }
                }
                .padding(.vertical)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredItems, id: \.id) { item in
                            LaunchItemRowView(item: item) {
                                refreshLaunchItems()
                            }
                        }
                    }
                }
                .scrollIndicators(scrollIndicators ? .automatic : .never)
            }
            
//            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding([.horizontal], 20)
        .onAppear {
            if launchItems.isEmpty {
                refreshLaunchItems()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DaemonViewShouldRefresh"))) { _ in
            refreshLaunchItems()
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading) {
                    Text("Launch Services Manager")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Manage launch agents, daemons, and XPC services")
                        .font(.callout)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }

            ToolbarItem { Spacer() }

            TahoeToolbarItem(isGroup: true) {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        consoleManager.showConsole.toggle()
                    }
                } label: {
                    Label("Console", systemImage: consoleManager.showConsole ? "terminal.fill" : "terminal")
                }
                .help("Toggle console output")
                
                Menu {
                    ForEach(LaunchItemFilter.allCases, id: \.self) { filter in
                        Button {
                            selectedFilter = filter
                        } label: {
                            Label(filter.title, systemImage: filter.systemImage)
                        }
                    }
                } label: {
                    Label(selectedFilter.title, systemImage: selectedFilter.systemImage)
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)

                if !orphanedItems.isEmpty {
                    Button {
                        confirmRemoveOrphans()
                    } label: {
                        Label("Remove Orphans (\(orphanedItems.count))", systemImage: "trash")
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(isLoading || isRemovingOrphans)
                    .help("Remove the services whose app or program no longer exists")
                }

                Button {
                    refreshLaunchItems()
                } label: {
                    Label("Refresh", systemImage: "arrow.counterclockwise")
                }
                .disabled(isLoading)


            }

        }
    }
    
    private func confirmRemoveOrphans() {
        let orphans = orphanedItems
        guard !orphans.isEmpty, !isRemovingOrphans else { return }
        isRemovingOrphans = true
        let list = orphans.map { "• \($0.label)" }.joined(separator: "\n")
        showCustomAlert(
            title: String(localized: "Remove Orphaned Services"),
            message: String(localized: "These services belong to an app or a program that no longer exists. PwareCleaner will stop them and move their property lists to the Trash (you can restore them from the deletion history):") + "\n\n" + list,
            okText: String(localized: "Remove"),
            style: .warning,
            onOk: {
                Task { @MainActor in
                    let failures = await OrphanServiceRemover.remove(orphans)
                    isRemovingOrphans = false
                    OrphanServiceRemover.report(removed: orphans, failures: failures)
                    refreshLaunchItems()
                }
            },
            onCancel: {
                isRemovingOrphans = false
            }
        )
    }

    private func refreshLaunchItems() {
        GlobalConsoleManager.shared.appendOutput("Refreshing launch services...\n", source: CurrentPage.services.title)
        isLoading = true
        // Apps found by the app list, as a second source next to LaunchServices.
        let knownBundleIdentifiers = Set(appState.sortedApps.map(\.bundleIdentifier).filter { !$0.isEmpty })

        Task {
            let items = await loadLaunchItems(knownBundleIdentifiers: knownBundleIdentifiers)

            await MainActor.run {
                self.launchItems = items.sorted { first, second in
                    return first.label.localizedCaseInsensitiveCompare(second.label) == .orderedAscending
                }
                self.lastRefreshDate = Date()
                self.isLoading = false
                GlobalConsoleManager.shared.appendOutput("✓ Loaded \(items.count) launch services\n", source: CurrentPage.services.title)
                let orphans = items.filter { $0.isOrphaned && !$0.label.hasPrefix("com.apple.") }
                if !orphans.isEmpty {
                    GlobalConsoleManager.shared.appendOutput("⚠️ \(orphans.count) orphaned service(s): \(orphans.map(\.label).joined(separator: ", "))\n", source: CurrentPage.services.title)
                }
            }
        }
    }
    
    private func loadLaunchItems(knownBundleIdentifiers: Set<String>) async -> [LaunchItem] {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var items: [LaunchItem] = []
                
                // First, get runtime status from launchctl list
                let runtimeStatus = self.getRuntimeStatus()
                
                // First pass: collect all embedded plist locations
                let embeddedPlists = self.collectEmbeddedPlists()
                
                // Scan directories for plist files in priority order
                items.append(contentsOf: self.scanLaunchAgents(runtimeStatus: runtimeStatus, embeddedPlists: embeddedPlists))
                items.append(contentsOf: self.scanLaunchDaemons(runtimeStatus: runtimeStatus, embeddedPlists: embeddedPlists))
                
                // Scan app bundles, but skip any labels we've already found
                items.append(contentsOf: self.scanAppBundles(runtimeStatus: runtimeStatus, existingItems: items))
                
                // Add any services found in launchctl but missing plist files
                items.append(contentsOf: self.addMissingRuntimeServices(runtimeStatus: runtimeStatus, existingItems: items))

                // Services whose app, program or file is gone
                items = self.markOrphans(items, knownBundleIdentifiers: knownBundleIdentifiers)

                continuation.resume(returning: items)
            }
        }
    }
    
    // MARK: - Orphaned services

    /// Marks the services whose app, program or file is gone, and adds the services registered
    /// through SMAppService that launchd keeps after their app was deleted. The `launchctl print`
    /// texts are readable without administrator rights, also for the system domain.
    private func markOrphans(_ items: [LaunchItem], knownBundleIdentifiers: Set<String>) -> [LaunchItem] {
        var appPresence: [String: Bool] = [:]
        let appExists: (String) -> Bool = { identifier in
            if let known = appPresence[identifier] { return known }
            let present = knownBundleIdentifiers.contains(identifier) || !OrphanedServices.presentAppPaths(
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier).map(\.path),
                fileExists: { FileManager.default.fileExists(atPath: $0) }).isEmpty
            appPresence[identifier] = present
            return present
        }
        let fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

        var result = items
        for index in result.indices {
            let item = result[index]
            // Property lists of the LaunchAgents/LaunchDaemons folders (not /System, not in an app).
            guard item.bundlePath == nil, item.path.hasPrefix("/"), !item.path.hasPrefix("/System/"),
                  let data = FileManager.default.contents(atPath: item.path) else { continue }
            guard let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
                continue   // unreadable: cannot be judged
            }
            result[index].orphanReason = OrphanedServices.orphanReason(forPlist: plist, fileExists: fileExists, appExists: appExists)
        }

        // SMAppService registrations, in the system domain and in the user's GUI domain.
        let uid = getuid()
        for (domain, domainTarget) in [("global", "system"), ("user", "gui/\(uid)")] {
            let listing = runLaunchctl(["print", domainTarget])
            guard listing.status == 0 else { continue }
            for service in OrphanedServices.services(inDomainPrint: listing.output)
            where !service.label.hasPrefix("com.apple.") && !service.label.hasPrefix("application.") {
                let existingIndex = result.firstIndex { $0.label == service.label }
                // A service whose plist sits inside an installed app bundle has its app.
                if let existingIndex, result[existingIndex].bundlePath != nil { continue }
                let description = runLaunchctl(["print", "\(domainTarget)/\(service.label)"])
                guard description.status == 0,
                      let job = OrphanedServices.jobInfo(fromJobPrint: description.output),
                      job.isSubmittedByServiceManagement else { continue }
                let reason = OrphanedServices.orphanReason(forJob: job, appExists: appExists)
                if let existingIndex {
                    result[existingIndex].isSubmittedByServiceManagement = true
                    if result[existingIndex].orphanReason == nil { result[existingIndex].orphanReason = reason }
                } else {
                    var item = LaunchItem(
                        label: service.label,
                        path: "Runtime Only",
                        domain: domain,
                        status: job.lastExitCode ?? service.status,
                        pid: job.pid ?? service.pid,
                        type: domain == "global" ? .daemon : .agent,
                        bundlePath: nil,
                        embeddedPlistPaths: []
                    )
                    item.orphanReason = reason
                    item.isSubmittedByServiceManagement = true
                    result.append(item)
                }
            }
        }
        return result
    }

    private func collectEmbeddedPlists() -> [String: [String]] {
        var embeddedPlists: [String: [String]] = [:]
        let fileManager = FileManager.default
        
        let appPaths = [
            "/Applications",
            "/System/Applications", 
            "/System/Applications/Utilities",
            "~/Applications"
        ]
        
        for basePath in appPaths {
            let expandedPath = NSString(string: basePath).expandingTildeInPath
            guard let apps = try? fileManager.contentsOfDirectory(atPath: expandedPath) else { continue }
            
            for app in apps where app.hasSuffix(".app") {
                let appPath = "\(expandedPath)/\(app)"
                
                let possiblePaths = [
                    "\(appPath)/Contents/Library/LaunchAgents",
                    "\(appPath)/Contents/Library/LaunchDaemons",
                    "\(appPath)/Contents/Resources/LaunchAgents",
                    "\(appPath)/Contents/Resources/LaunchDaemons",
                    "\(appPath)/Contents/XPCServices",
                    "\(appPath)/Contents/Helpers",
                    "\(appPath)/Contents/MacOS"
                ]
                
                for plistPath in possiblePaths {
                    guard let plistFiles = try? fileManager.contentsOfDirectory(atPath: plistPath) else { continue }
                    
                    for filename in plistFiles where filename.hasSuffix(".plist") {
                        let fullPath = "\(plistPath)/\(filename)"
                        let actualLabel = readLabelFromPlist(path: fullPath)
                        let fallbackLabel = String(filename.dropLast(6))
                        let label = actualLabel ?? fallbackLabel
                        
                        if embeddedPlists[label] == nil {
                            embeddedPlists[label] = []
                        }
                        embeddedPlists[label]?.append(fullPath)
                    }
                }
            }
        }
        
        return embeddedPlists
    }
    
    private func scanLaunchAgents(runtimeStatus: RuntimeStatusMap, embeddedPlists: [String: [String]]) -> [LaunchItem] {
        let agentPaths = [
            "~/Library/LaunchAgents",
            "/Library/LaunchAgents",
            "/System/Library/LaunchAgents"
        ]
        
        return scanPlistDirectory(paths: agentPaths, type: .agent, runtimeStatus: runtimeStatus, embeddedPlists: embeddedPlists)
    }
    
    private func scanLaunchDaemons(runtimeStatus: RuntimeStatusMap, embeddedPlists: [String: [String]]) -> [LaunchItem] {
        let daemonPaths = [
            "/Library/LaunchDaemons",
            "/System/Library/LaunchDaemons"
        ]
        
        return scanPlistDirectory(paths: daemonPaths, type: .daemon, runtimeStatus: runtimeStatus, embeddedPlists: embeddedPlists)
    }
    
    private func scanPlistDirectory(paths: [String], type: LaunchItem.LaunchItemType, runtimeStatus: RuntimeStatusMap, embeddedPlists: [String: [String]]) -> [LaunchItem] {
        var items: [LaunchItem] = []
        let fileManager = FileManager.default
        
        for path in paths {
            let expandedPath = NSString(string: path).expandingTildeInPath
            
            guard let contents = try? fileManager.contentsOfDirectory(atPath: expandedPath) else { 
                continue
            }
            
            for filename in contents where filename.hasSuffix(".plist") {
                let fullPath = "\(expandedPath)/\(filename)"
                
                // Read the actual Label from the plist file instead of using filename
                let actualLabel = readLabelFromPlist(path: fullPath)
                let fallbackLabel = String(filename.dropLast(6))
                let label = actualLabel ?? fallbackLabel
                
                // Get runtime status
                let runtime = runtimeStatus[label]
                let isLoaded = runtime?.isLoaded ?? false
                let status = runtime?.status ?? "0"
                let pid = runtime?.pid
                
                // Determine domain
                let domain = determineDomainFromPath(expandedPath)
                
                // Create custom status based on loaded state
                let displayStatus = isLoaded ? status : "Not Loaded"
                
                // Get embedded plist paths for this label
                let embeddedPaths = embeddedPlists[label] ?? []
                
                let item = LaunchItem(
                    label: label,
                    path: fullPath,
                    domain: domain,
                    status: displayStatus,
                    pid: pid,
                    type: type,
                    bundlePath: nil,
                    embeddedPlistPaths: embeddedPaths
                )
                
                items.append(item)
            }
        }
        
        return items
    }
    
    private func readLabelFromPlist(path: String) -> String? {
        guard let plistData = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let label = plist["Label"] as? String else {
            return nil
        }
        return label
    }
    
    private func determineDomainFromPath(_ path: String) -> String {
        // Agents of /Library/LaunchAgents run in each user's GUI domain, like those of
        // ~/Library/LaunchAgents: Start/Stop must act on the user's domain, not the system's.
        if path.contains("/LaunchAgents") && !path.hasPrefix("/System/") {
            return "user"
        }
        if path.contains("/System/") {
            return "system"
        } else if path.contains("~/Library/") || path.contains("/Users/") {
            return "user"
        } else {
            return "global"
        }
    }

    private func addMissingRuntimeServices(runtimeStatus: RuntimeStatusMap, existingItems: [LaunchItem]) -> [LaunchItem] {
        var items: [LaunchItem] = []
        let existingLabels = Set(existingItems.map { $0.label })
        
        // Find services in runtime status that don't have plist files
        for (label, runtime) in runtimeStatus {
            // Skip if we already found this service via plist scanning
            if existingLabels.contains(label) { continue }
            
            // Only include non-Apple services (to match our filtering)
            if label.hasPrefix("com.apple.") { continue }
            
            // Skip system application instances (these are temporary)
            if label.hasPrefix("application.") { continue }

            // Determine type based on label patterns
            let type: LaunchItem.LaunchItemType
            if label.contains(".helper") || label.contains(".daemon") {
                type = .daemon
            } else if label.contains(".xpc") || label.contains("Service") {
                type = .service
            } else {
                type = .agent
            }
            
            // Domain: the listing the service was found in (`launchctl list` run as the user
            // shows the user's GUI domain; run by the helper, the system domain). Before, every
            // runtime-only service was taken for a system one, so Stop/Remove aimed at the
            // wrong domain for the user's own agents.
            let domain = runtime.context == "user" ? "user" : determineRuntimeDomain(for: label, type: type)
            
            // Determine path description - all runtime-only services get the same description
            let pathDescription = "Runtime Only"

            let item = LaunchItem(
                label: label,
                path: pathDescription,
                domain: domain,
                status: runtime.status,
                pid: runtime.pid,
                type: type,
                bundlePath: nil,
                embeddedPlistPaths: []
            )

            items.append(item)
        }
        
        return items
    }

    private func determineRuntimeDomain(for label: String, type: LaunchItem.LaunchItemType) -> String {
        if label.hasPrefix("com.apple.") {
            return "system"
        } else if label.hasPrefix("application.") {
            return "system"
        } else if label.hasPrefix("~/Library/") || label.hasPrefix("/Users/") {
            return "user"
        } else {
            return "global"
        }
    }

    private func getRuntimeStatus() -> RuntimeStatusMap {
        var statusMap: RuntimeStatusMap = [:]
        
        // Get user context services
        let userResult = runLaunchctl(["list"])
        if userResult.status == 0 {
            parseStatusOutput(userResult.output, into: &statusMap, context: "user")
        }
        
        // System domain services: `launchctl list` must run as root to see them. The old
        // `sudo launchctl list` always failed without a terminal, so every system daemon showed
        // as "Not Loaded". Ask the helper (read-only typed call) when it is installed.
        if HelperToolManager.shared.isHelperToolInstalled {
            final class ResultBox: @unchecked Sendable { var value: (Bool, String) = (false, "") }
            let box = ResultBox()
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                box.value = await HelperToolManager.shared.listSystemServices()
                semaphore.signal()
            }
            if semaphore.wait(timeout: .now() + 10) == .success, box.value.0 {
                parseStatusOutput(box.value.1, into: &statusMap, context: "system")
            }
        }
        
        return statusMap
    }
    
    private func parseStatusOutput(_ output: String, into statusMap: inout RuntimeStatusMap, context: String) {
        let lines = output.components(separatedBy: .newlines)
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("PID") { continue }
            
            let components = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard components.count >= 3 else { continue }
            
            let pid = components[0] == "-" ? nil : components[0]
            let status = components[1]
            let label = components[2]
            
            // If it appears in launchctl list, it's loaded (regardless of status code)
            statusMap[label] = (pid: pid, status: status, isLoaded: true, context: context)
        }
    }

    private func scanAppBundles(runtimeStatus: RuntimeStatusMap, existingItems: [LaunchItem]) -> [LaunchItem] {
        var items: [LaunchItem] = []
        let fileManager = FileManager.default
        let existingLabels = Set(existingItems.map { $0.label })
        
        let appPaths = [
            "/Applications",
            "/System/Applications", 
            "/System/Applications/Utilities",
            "~/Applications"
        ]
        
        for basePath in appPaths {
            let expandedPath = NSString(string: basePath).expandingTildeInPath
            guard let apps = try? fileManager.contentsOfDirectory(atPath: expandedPath) else { continue }
            
            for app in apps where app.hasSuffix(".app") {
                let appPath = "\(expandedPath)/\(app)"
                
                // Check multiple possible locations within app bundles
                let possiblePaths = [
                    "\(appPath)/Contents/Library/LaunchAgents",
                    "\(appPath)/Contents/Library/LaunchDaemons",
                    "\(appPath)/Contents/Resources/LaunchAgents",
                    "\(appPath)/Contents/Resources/LaunchDaemons",
                    "\(appPath)/Contents/XPCServices",
                    "\(appPath)/Contents/Helpers",
                    "\(appPath)/Contents/MacOS"
                ]
                
                for plistPath in possiblePaths {
                    guard let plistFiles = try? fileManager.contentsOfDirectory(atPath: plistPath) else { continue }
                    
                    for filename in plistFiles where filename.hasSuffix(".plist") {
                        let fullPath = "\(plistPath)/\(filename)"
                        
                        // Read the actual Label from the plist file instead of using filename
                        let actualLabel = readLabelFromPlist(path: fullPath)
                        let fallbackLabel = String(filename.dropLast(6))
                        let label = actualLabel ?? fallbackLabel
                        
                        // Skip this embedded plist if we already have an item with the same label
                        // This prioritizes system-installed plists over embedded ones
                        if existingLabels.contains(label) {
                            continue
                        }
                        
                        let runtime = runtimeStatus[label]
                        let isLoaded = runtime?.isLoaded ?? false
                        let status = runtime?.status ?? "0"
                        let pid = runtime?.pid
                        
                        // Determine type based on path
                        let type: LaunchItem.LaunchItemType
                        if plistPath.contains("LaunchAgents") {
                            type = .agent
                        } else if plistPath.contains("LaunchDaemons") {
                            type = .daemon
                        } else {
                            type = .service
                        }
                        
                        let displayStatus = isLoaded ? status : "Not Loaded"
                        
                        let item = LaunchItem(
                            label: label,
                            path: fullPath,
                            domain: type == .daemon ? "global" : "user",
                            status: displayStatus,
                            pid: pid,
                            type: type,
                            bundlePath: appPath,
                            embeddedPlistPaths: []
                        )
                        
                        items.append(item)
                    }
                }
            }
        }
        
        return items
    }
}

struct LaunchItemRowView: View {
    @Environment(\.colorScheme) var colorScheme
    let item: LaunchItem
    let onUpdate: () -> Void
    @State private var isPerformingAction = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            
            HStack(alignment: .top, spacing: 12) {
                
                // Type icon and status indicator
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(typeColor.opacity(0.2))
                            .frame(width: 32, height: 32)
                        
                        Image(systemName: item.type.systemImage)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(typeColor)
                    }
                    
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                }
                
                // Main content
                VStack(alignment: .leading, spacing: 6) {
                    
                    // Service name and type
                    HStack(alignment: .center) {
                        Text(item.label)
                            .font(.headline)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                            .lineLimit(1)
                        

                        Text(item.type.title)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(typeColor.opacity(0.2))
                            .foregroundStyle(typeColor)
                            .cornerRadius(4)

                        if let reason = item.orphanReason {
                            Text("Orphaned")
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.2))
                                .foregroundStyle(.orange)
                                .cornerRadius(4)
                                .help(OrphanServiceRemover.describe(reason))
                        }

                        Spacer()

                    }
                    
                    // Status and PID
                    HStack {
                        HStack(spacing: 4) {
                            Text("Status:")
                                .font(.caption)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            
                            Text(friendlyStatus(for: item))
                                .font(.caption)
                                .foregroundStyle(statusColor)
                        }
                        
                        if let pid = item.pid {
                            Text(verbatim: "•")
                                .font(.caption)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            
                            Text("PID: \(pid)")
                                .font(.caption)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        }
                        
                        Spacer()
                    }

                    if let reason = item.orphanReason {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                            Text(OrphanServiceRemover.describe(reason))
                                .font(.caption)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(.orange)
                    }
                    
                    // Path information
                    if !item.path.isEmpty && item.path != "Not found" {
                        HStack(alignment: .center, spacing: 8) {
                            
                            Button {
                                if let bundlePath = item.bundlePath {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: bundlePath))
                                } else {
                                    let path = URL(fileURLWithPath: item.path)
                                    NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                            .help("Open in Finder")
                            
                            VStack(alignment: .leading, spacing: 2) {
                                if let bundlePath = item.bundlePath {
                                    Text("Bundle: \(bundlePath)")
                                        .font(.caption)
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                
                                Text("Plist: \(item.path)")
                                    .font(.caption)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                
                                // Show additional embedded plist locations if they exist
                                if !item.embeddedPlistPaths.isEmpty {
                                    ForEach(Array(item.embeddedPlistPaths.enumerated()), id: \.offset) { index, embeddedPath in
                                        HStack {
                                            Image(systemName: "doc.badge.plus")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                            Text("Also in: \(embeddedPath)")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                }
                            }
                            
                            Spacer()
                        }
                    }
                }
                
                // Action buttons
                VStack(spacing: 6) {
                    
                    HStack(spacing: 6) {
                        
                        if isLoaded {
                            Button("Stop") {
                                performLaunchctlAction("unload", showConfirmation: true)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.mini)
                            .foregroundStyle(.orange)
                            .disabled(isPerformingAction)
                            .help("Unload the service")
                            
                            Button("Restart") {
                                performLaunchctlAction("kickstart", showConfirmation: false)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.mini)
                            .foregroundStyle(.blue)
                            .disabled(isPerformingAction)
                            .help("Restart the service")
                            
                        } else {
                            Button("Start") {
                                performLaunchctlAction("load", showConfirmation: false)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.mini)
                            .foregroundStyle(.green)
                            .disabled(isPerformingAction)
                            .help("Load the service")
                        }
                        
                        Button("Remove") {
                            if item.isOrphaned {
                                removeOrphan()
                            } else {
                                performLaunchctlAction("remove", showConfirmation: true)
                            }
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.mini)
                        .foregroundStyle(.red)
                        .disabled(isPerformingAction)
                        .help(removeHelp)
                    }
                    
                    if isPerformingAction {
                        ProgressView()
                            .scaleEffect(0.7)
                    }
                }
            }
        }
        .padding()
        .background(ThemeColors.shared(for: colorScheme).secondaryBG.clipShape(RoundedRectangle(cornerRadius: 8)))
    }
    
    private var removeHelp: LocalizedStringKey {
        item.isOrphaned ? "Stop the orphaned service and move its property list to the Trash" : "Remove the service registration"
    }

    private var isLoaded: Bool {
        // Simple logic: if status is "Not Loaded", it's not loaded
        // If it has any other status, it was found in launchctl list and is loaded
        return item.status != "Not Loaded"
    }

    private var statusColor: Color {
        let info = LaunchStatusInfo(status: item.status, pid: item.pid)
        if info.isError {
            return .red
        } else if info.isRunning {
            return .green  // Actually running (has PID)
        } else if isLoaded {
            return .blue   // Loaded but not running
        } else {
            return .orange // Not loaded
        }
    }

    private var typeColor: Color {
        switch item.type {
        case .agent: return .blue
        case .daemon: return .purple
        case .service: return .teal
        }
    }
    
    private func friendlyStatus(for item: LaunchItem) -> String {
        LaunchStatusInfo(status: item.status, pid: item.pid).text
    }

    /// Same removal as the page's "Remove Orphans" button, for this service only.
    private func removeOrphan() {
        guard !isPerformingAction, let reason = item.orphanReason else { return }
        isPerformingAction = true
        showCustomAlert(
            title: String(localized: "Remove Orphaned Service"),
            message: item.label + "\n\n" + OrphanServiceRemover.describe(reason) + "\n\n"
                + String(localized: "PwareCleaner will stop it and move its property list to the Trash (you can restore it from the deletion history)."),
            okText: String(localized: "Remove"),
            style: .warning,
            onOk: {
                Task { @MainActor in
                    let failures = await OrphanServiceRemover.remove([item])
                    isPerformingAction = false
                    OrphanServiceRemover.report(removed: [item], failures: failures)
                    onUpdate()
                }
            },
            onCancel: {
                isPerformingAction = false
            }
        )
    }

    /// Name of a button's action, as the button shows it.
    private func actionTitle(_ action: String) -> String {
        switch action {
        case "unload": return String(localized: "Stop")
        case "kickstart": return String(localized: "Restart")
        case "load": return String(localized: "Start")
        case "remove": return String(localized: "Remove")
        default: return action
        }
    }

    private func performLaunchctlAction(_ action: String, showConfirmation: Bool) {
        let actionText = actionTitle(action)
        let message: String
        switch action {
        case "unload": message = String(localized: "Are you sure you want to stop '\(item.label)'?")
        case "remove": message = String(localized: "Are you sure you want to remove '\(item.label)'?")
        default: message = "\(actionText): \(item.label)"
        }
        
        // Ignore a second click while a confirmation or an action is already pending
        // (two stacked confirmations could run the same action twice).
        guard !isPerformingAction else { return }

        if showConfirmation {
            isPerformingAction = true   // disables the buttons until the alert is answered
            showCustomAlert(
                title: actionText,
                message: message,
                okText: actionText,
                style: .warning,
                onOk: {
                    executeLaunchctlCommand(action)
                },
                onCancel: {
                    isPerformingAction = false
                }
            )
        } else {
            executeLaunchctlCommand(action)
        }
    }
    
    private func executeLaunchctlCommand(_ action: String) {
        isPerformingAction = true

        Task {
            let needsSudo = isDaemonOrSystemService()
            let domain = item.domain == "user" ? "gui/\(getuid())" : "system"

            // Map the UI action to one launchctl operation (same choices as before).
            let hasPath = !item.path.isEmpty && item.path != "Not found"
            let launchctlAction: String
            var plistPath: String? = nil
            switch action {
            case "load":
                launchctlAction = hasPath ? "load" : "enable"
                if hasPath { plistPath = item.path }
            case "unload":
                launchctlAction = hasPath ? "unload" : "disable"
                if hasPath { plistPath = item.path }
            case "kickstart", "remove":
                launchctlAction = action
            default:
                await MainActor.run {
                    isPerformingAction = false
                }
                return
            }

            // Arguments for /bin/launchctl, used directly for user agents and as the
            // administrator-prompt fallback when the helper is not installed.
            let target = "\(domain)/\(item.label)"
            let arguments: [String]
            switch launchctlAction {
            case "load", "unload": arguments = [launchctlAction, plistPath ?? ""]
            case "kickstart": arguments = ["kickstart", "-k", target]
            case "remove": arguments = ["remove", item.label]
            default: arguments = [launchctlAction, target]
            }
            let command = (["/bin/launchctl"] + arguments).map(shq).joined(separator: " ")

            var success = false
            var output = ""

            if needsSudo {
                if HelperToolManager.shared.isHelperToolInstalled {
                    // Typed helper call: fixed executable, validated label/domain/plist.
                    let result = await HelperToolManager.shared.launchctl(action: launchctlAction, domain: domain, label: item.label, plistPath: plistPath)
                    success = result.0
                    output = result.1
                } else {
                    let result = runWithAdminPrompt(command)
                    success = result.0
                    output = result.1
                }
                if !success {
                    printOS("Daemon operation failed: \(output)")
                }
            } else {
                // User agents: run as the user, no shell.
                let result = await Task.detached { () -> (Bool, String) in
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                    process.arguments = arguments
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe
                    do { try process.run() } catch { return (false, error.localizedDescription) }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return (process.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
                }.value
                success = result.0
                output = result.1
                if !success {
                    printOS("User launch command failed: \(output)")
                }
            }

            await MainActor.run {
                isPerformingAction = false

                if success {
                    printOS("Successfully executed: \(command)", logType: .default)
                    // Success - refresh the list after a short delay
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        onUpdate()
                    }
                } else {
                    // Show error
                    showCustomAlert(
                        title: String(localized: "Action Failed"),
                        message: "\(actionTitle(action)) – \(item.label):\n\(output)",
                        style: .critical
                    )
                }
            }
        }
    }

    private func isDaemonOrSystemService() -> Bool {
        // Check if it's a daemon type
        if item.type == .daemon {
            return true
        }

        // Check if path contains daemon directories
        if item.path.contains("/LaunchDaemons/") ||
            item.path.contains("/System/") ||
            item.label.hasPrefix("com.apple.") {
            return true
        }

        // Check if it's a system domain service
        if item.domain == "system" || item.domain == "global" {
            return true
        }

        return false
    }
}

/// Runs /bin/launchctl as the user, without a shell. Blocking: call it off the main thread.
/// The output is read before waiting for the exit, so a long listing cannot fill the pipe
/// and block launchctl.
private func runLaunchctl(_ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Orphaned services removal

/// Removes orphaned services: first their launchd registration (`launchctl bootout`), then,
/// for a property list of a LaunchAgents/LaunchDaemons folder, the file itself, moved to the
/// Trash with undo and history like every other deletion. System services go through the
/// helper's typed launchctl call, or the administrator prompt when the helper is off.
enum OrphanServiceRemover {

    static func describe(_ reason: OrphanedServices.Reason) -> String {
        switch reason {
        case .emptyDefinition:
            return String(localized: "Orphaned: this property list defines no service")
        case .missingProgram(let path):
            return String(localized: "Orphaned: \(path) no longer exists")
        case .missingApp(let identifier):
            return String(localized: "Orphaned: no app with the identifier \(identifier) is left")
        }
    }

    /// The launchd domain the service is loaded in.
    static func domainTarget(for item: LaunchItem) -> String {
        let user = "gui/\(getuid())"
        if item.path.contains("/LaunchDaemons/") { return "system" }
        if item.path.contains("/LaunchAgents/") { return user }
        return item.domain == "user" ? user : "system"
    }

    /// Returns one message per failure (empty when everything was removed).
    @MainActor
    static func remove(_ items: [LaunchItem]) async -> [String] {
        var failures: [String] = []
        var failedLabels: Set<String> = []
        var systemLabels: [String] = []

        for item in items where item.status != "Not Loaded" {
            let target = domainTarget(for: item)
            if target == "system" {
                systemLabels.append(item.label)
                continue
            }
            let label = item.label
            let result = await Task.detached { runLaunchctl(["bootout", "\(target)/\(label)"]) }.value
            if result.status != 0 && !OrphanedServices.isAlreadyGone(bootoutOutput: result.output) {
                failures.append("\(label): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
                failedLabels.insert(label)
            }
        }

        if !systemLabels.isEmpty {
            if HelperToolManager.shared.isHelperToolInstalled {
                for label in systemLabels {
                    let result = await HelperToolManager.shared.launchctl(action: "bootout", domain: "system", label: label)
                    if !result.0 && !OrphanedServices.isAlreadyGone(bootoutOutput: result.1) {
                        failures.append("\(label): \(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
                        failedLabels.insert(label)
                    }
                }
            } else {
                // One password prompt for all of them. The prompt only reports the last
                // command's status, so each service is looked up again afterwards.
                let command = systemLabels.map { "/bin/launchctl bootout \(shq("system/\($0)"))" }.joined(separator: "; ")
                let result = await Task.detached { runWithAdminPrompt(command) }.value
                for label in systemLabels {
                    let lookup = await Task.detached { runLaunchctl(["print", "system/\(label)"]) }.value
                    if lookup.status == 0 {
                        let detail = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
                        failures.append("\(label): \(detail.isEmpty ? String(localized: "still registered") : detail)")
                        failedLabels.insert(label)
                    }
                }
            }
        }

        let home = NSHomeDirectory()
        let plists = items
            .filter { !failedLabels.contains($0.label) }
            .map(\.path)
            .filter { OrphanedServices.isRemovablePlistLocation($0, homeDirectory: home) && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !plists.isEmpty && !FileManagerUndo.shared.deleteFiles(at: plists, bundleName: "Services") {
            failures.append(String(localized: "Some property lists could not be moved to the Trash."))
        }
        return failures
    }

    /// Tells the user what happened. For services registered through SMAppService, macOS may
    /// keep the entry in Login Items & Extensions for a while: the user can turn it off there.
    @MainActor
    static func report(removed items: [LaunchItem], failures: [String]) {
        if !failures.isEmpty {
            printOS("Orphaned services removal failed: \(failures.joined(separator: " | "))")
            showCustomAlert(title: String(localized: "Action Failed"),
                            message: failures.joined(separator: "\n"),
                            style: .critical)
            return
        }
        printOS("Removed orphaned services: \(items.map(\.label).joined(separator: ", "))", logType: .default)
        if items.contains(where: \.isSubmittedByServiceManagement) {
            showCustomAlert(
                title: String(localized: "Orphaned Services Removed"),
                message: String(localized: "macOS may keep showing them in System Settings for a while. You can turn them off there."),
                okText: String(localized: "Open System Settings"),
                style: .informational,
                onOk: { SMAppService.openSystemSettingsLoginItems() }
            )
        }
    }
}

// MARK: - launchctl list status

/// Interprets one `launchctl list` row. Column 1 is the PID ("-" when not running), column 2
/// the last exit status: positive = exit code, negative = terminated by that signal.
/// Before, any non-zero value was shown as an error, so a service restarted with
/// `kickstart -k` (old instance stopped by SIGTERM) appeared as "Error (-15)" while running.
struct LaunchStatusInfo {
    let text: String
    let isRunning: Bool
    let isError: Bool

    static let normalStopSignals: Set<Int> = [1, 2, 9, 15]   // HUP, INT, KILL, TERM
    static let signalNames: [Int: String] = [1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 4: "SIGILL", 5: "SIGTRAP",
                                             6: "SIGABRT", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 15: "SIGTERM"]

    init(status: String, pid: String?) {
        if status == "Not Loaded" {
            self.init(text: String(localized: "Not Loaded"), isRunning: false, isError: false); return
        }
        let hasPID = pid != nil && pid != "-" && !(pid ?? "").isEmpty
        if hasPID {
            self.init(text: String(localized: "Running"), isRunning: true, isError: false); return
        }
        guard let code = Int(status) else {
            self.init(text: status.capitalized, isRunning: false, isError: false); return
        }
        if code == 0 {
            self.init(text: String(localized: "Loaded"), isRunning: false, isError: false)
        } else if code > 0 {
            self.init(text: String(localized: "Error (Exit \(code))"), isRunning: false, isError: true)
        } else {
            let signal = -code
            let name = LaunchStatusInfo.signalNames[signal] ?? "signal \(signal)"
            if LaunchStatusInfo.normalStopSignals.contains(signal) {
                self.init(text: String(localized: "Loaded (stopped by \(name))"), isRunning: false, isError: false)
            } else {
                self.init(text: String(localized: "Crashed (\(name))"), isRunning: false, isError: true)
            }
        }
    }

    private init(text: String, isRunning: Bool, isError: Bool) {
        self.text = text
        self.isRunning = isRunning
        self.isError = isError
    }
}
