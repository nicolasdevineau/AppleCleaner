//
//  OrphanedServices.swift
//  PwareCleaner
//
//  Background services whose owner is gone (PwareCleaner fork).
//
//  Two kinds of services can outlive the app that installed them:
//  - a launchd property list left in ~/Library/LaunchAgents, /Library/LaunchAgents or
//    /Library/LaunchDaemons, whose program was deleted with its app;
//  - a service that an app registered with SMAppService. launchd keeps it loaded
//    ("submitted by smd") after the app is deleted, under the app's bundle identifier
//    ("parent bundle identifier").
//  This file only reads texts and property lists: what exists on the disk is asked through
//  the closures, so that the rules can be tested without touching the system.
//

import Foundation

enum OrphanedServices {

    // MARK: - Why a service is an orphan

    enum Reason: Hashable {
        /// The property list defines no label and no program (an empty `<dict/>`, for instance).
        case emptyDefinition
        /// The program, script or app that the service starts no longer exists.
        case missingProgram(String)
        /// No app with this bundle identifier is left on the disk.
        case missingApp(String)
    }

    // MARK: - launchctl print <domain>

    /// One line of the "services" section of `launchctl print system` or `gui/<uid>`.
    struct DomainService: Equatable {
        let label: String
        /// nil when the service is not running.
        let pid: String?
        /// Last exit status as launchctl prints it ("-" when it never ran).
        let status: String
    }

    /// Lines of the "services = {" section, at the first level of the domain. On macOS 27 a
    /// line is two tabs, the PID (0 when not running), the last exit status, a tab, the label.
    static func services(inDomainPrint text: String) -> [DomainService] {
        var result: [DomainService] = []
        var inSection = false
        for line in text.components(separatedBy: "\n") {
            let depth = line.prefix(while: { $0 == "\t" }).count
            let content = line.trimmingCharacters(in: .whitespaces)
            if !inSection {
                if depth == 1 && content == "services = {" { inSection = true }
                continue
            }
            if depth <= 1 && content == "}" { break }
            guard depth == 2 else { continue }
            let label: String
            let columns: [Substring]
            if let tab = line.dropFirst(2).lastIndex(of: "\t") {
                label = String(line[line.index(after: tab)...]).trimmingCharacters(in: .whitespaces)
                columns = line[..<tab].split(whereSeparator: { $0 == " " || $0 == "\t" })
            } else {
                let parts = content.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard parts.count >= 3 else { continue }
                label = String(parts[parts.count - 1])
                columns = Array(parts.dropLast())
            }
            guard !label.isEmpty, columns.count >= 2 else { continue }
            let pid = String(columns[0])
            result.append(DomainService(label: label,
                                        pid: (pid == "0" || pid == "-") ? nil : pid,
                                        status: String(columns[1])))
        }
        return result
    }

    // MARK: - launchctl print <domain>/<label>

    /// What `launchctl print <domain>/<label>` says about a service.
    struct JobInfo: Equatable {
        /// Registered by an app through SMAppService (Service Management).
        let isSubmittedByServiceManagement: Bool
        /// Bundle identifier of the app that registered it.
        let parentBundleIdentifier: String?
        /// Program path inside the app bundle (mode 2) or identifier of a login item (mode 1).
        let programIdentifier: String?
        let isRunning: Bool
        let pid: String?
        let lastExitCode: String?
    }

    /// Reads the first-level "key = value" lines of one service's description. nil when the
    /// text is not a service description (launchctl prints "Could not find service" then).
    static func jobInfo(fromJobPrint text: String) -> JobInfo? {
        var values: [String: String] = [:]
        var sawHeader = false
        for line in text.components(separatedBy: "\n") {
            let depth = line.prefix(while: { $0 == "\t" }).count
            let content = line.trimmingCharacters(in: .whitespaces)
            if depth == 0 && content.hasSuffix("= {") { sawHeader = true; continue }
            guard sawHeader, depth == 1, let separator = content.range(of: " = ") else { continue }
            let key = String(content[..<separator.lowerBound])
            let value = String(content[separator.upperBound...])
            if values[key] == nil { values[key] = value }
        }
        guard sawHeader else { return nil }

        let managedBy = values["managed_by"] ?? ""
        let path = values["path"] ?? ""
        var program = values["program identifier"]
        if let identifier = program, let mode = identifier.range(of: " (mode: ") {
            program = String(identifier[..<mode.lowerBound])
        }
        let pid = values["pid"].flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        return JobInfo(
            isSubmittedByServiceManagement: managedBy == "com.apple.xpc.ServiceManagement" || path.hasPrefix("(submitted by smd"),
            parentBundleIdentifier: values["parent bundle identifier"].flatMap { $0.isEmpty ? nil : $0 },
            programIdentifier: program,
            isRunning: values["state"] == "running" || pid != nil,
            pid: pid,
            lastExitCode: values["last exit code"]
        )
    }

    /// A service registered through SMAppService is an orphan when it is not running and
    /// no app with its parent bundle identifier is left.
    static func orphanReason(forJob job: JobInfo, appExists: (String) -> Bool) -> Reason? {
        guard job.isSubmittedByServiceManagement, !job.isRunning,
              let parent = job.parentBundleIdentifier else { return nil }
        return appExists(parent) ? nil : .missingApp(parent)
    }

    // MARK: - launchd property lists

    /// What a property list starts: a file (program, script or app) or an app by bundle identifier.
    enum Target: Equatable {
        case path(String)
        case bundleIdentifier(String)
    }

    /// Programs that run the file named by their first argument that is not an option.
    static let interpreters: Set<String> = [
        "/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash", "/bin/ksh", "/bin/csh", "/bin/tcsh",
        "/usr/bin/perl", "/usr/bin/python3", "/usr/bin/ruby", "/usr/bin/osascript"
    ]

    /// The files and apps that a launchd job needs, from its `Program` and `ProgramArguments`.
    /// Only what can be checked is returned: a relative path, a program looked up in PATH or
    /// an inline shell command (`sh -c "…"`) gives nothing to check beyond the interpreter.
    static func targets(program: String?, arguments: [String]) -> [Target] {
        guard let executable = program ?? arguments.first, !executable.isEmpty else { return [] }
        // With or without `Program`, ProgramArguments[0] is the program's own name (argv[0]).
        let rest = Array(arguments.dropFirst())
        var result: [Target] = []
        if executable.hasPrefix("/") { result.append(.path(executable)) }

        switch executable {
        case _ where interpreters.contains(executable):
            for argument in rest {
                if argument.hasPrefix("-") {
                    // `-c` (alone or grouped, as in `-lc`) runs the next argument as code.
                    if !argument.hasPrefix("--") && argument.dropFirst().contains("c") { return result }
                    if argument == "-e" { return result }   // perl, ruby, osascript inline code
                    continue
                }
                if argument.hasPrefix("/") { result.append(.path(argument)) }
                break
            }
        case "/usr/bin/env":
            for argument in rest where !argument.hasPrefix("-") && !argument.contains("=") {
                if argument.hasPrefix("/") { result.append(.path(argument)) }
                break
            }
        case "/usr/bin/open":
            var index = 0
            while index < rest.count {
                let argument = rest[index]
                if argument == "--args" { break }
                if argument == "-a" || argument == "-b" {
                    guard index + 1 < rest.count else { break }
                    let value = rest[index + 1]
                    if argument == "-b" {
                        result.append(.bundleIdentifier(value))
                    } else if value.hasPrefix("/") {
                        result.append(.path(value))
                    }
                    index += 2
                    continue
                }
                if !argument.hasPrefix("-") && argument.hasPrefix("/") { result.append(.path(argument)) }
                index += 1
            }
        default:
            break
        }
        return result
    }

    /// Why the launchd job defined by `plist` is an orphan, or nil when it is not, or when that
    /// cannot be known. A path on a volume that is not mounted (/Volumes/<name>) never makes
    /// an orphan: the disk may simply be unplugged.
    static func orphanReason(forPlist plist: [String: Any],
                             fileExists: (String) -> Bool,
                             appExists: (String) -> Bool) -> Reason? {
        let label = plist["Label"] as? String
        let program = plist["Program"] as? String
        let arguments = (plist["ProgramArguments"] as? [Any])?.compactMap { $0 as? String } ?? []
        if (label ?? "").isEmpty && (program ?? "").isEmpty && arguments.isEmpty
            && plist["BundleProgram"] == nil {
            return .emptyDefinition
        }
        for target in targets(program: program, arguments: arguments) {
            switch target {
            case .path(let path):
                if fileExists(path) { continue }
                if let volume = volumeRoot(of: path), !fileExists(volume) { continue }
                return .missingProgram(path)
            case .bundleIdentifier(let identifier):
                if !appExists(identifier) { return .missingApp(identifier) }
            }
        }
        return nil
    }

    /// "/Volumes/<name>" for a path on another volume, nil otherwise.
    static func volumeRoot(of path: String) -> String? {
        let components = (path as NSString).pathComponents   // ["/", "Volumes", "<name>", …]
        guard components.count >= 3, components[0] == "/", components[1] == "Volumes" else { return nil }
        return "/Volumes/" + components[2]
    }

    // MARK: - Which apps count as present

    /// Keeps the app locations that really exist and are not in a Trash: the LaunchServices
    /// database still lists apps that were deleted, and an app in the Trash is on its way out.
    static func presentAppPaths(_ paths: [String], fileExists: (String) -> Bool) -> [String] {
        paths.filter { path in
            fileExists(path) && !(path as NSString).pathComponents.contains(".Trash")
        }
    }

    // MARK: - Removal

    /// Property list folders where removing the file is what unregisters the service.
    /// A plist inside an app bundle, or a service that has no file ("Runtime Only"), is never
    /// moved: only the launchd registration is removed then.
    static func isRemovablePlistLocation(_ path: String, homeDirectory: String) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        let allowed = ["/Library/LaunchAgents", "/Library/LaunchDaemons",
                       (homeDirectory as NSString).appendingPathComponent("Library/LaunchAgents")]
        return path.hasSuffix(".plist") && allowed.contains(folder)
            && (path as NSString).standardizingPath == path
    }

    /// launchctl answers these when the service is already gone: removing it again is a success.
    static func isAlreadyGone(bootoutOutput output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("no such process") || text.contains("could not find specified service")
            || text.contains("could not find service") || text.contains("boot-out failed: 3:")
            || text.contains("boot-out failed: 113:")
    }
}
