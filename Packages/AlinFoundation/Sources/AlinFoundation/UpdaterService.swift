//
//  UpdaterService.swift
//
//
//  Created by Alin Lupascu on 7/8/24.
//

import Foundation
import Security
import Combine
import AppKit

class UpdaterService: ObservableObject {
    @Published var releases: [Release] = []
    @Published var updateAvailable: Bool = false
    @Published var sheet: Bool = false
    @Published var force: Bool = false
    @Published var forceUpdate: Bool = false
    @Published var progressBar: (String, Double) = ("", 0.0)
    weak var updater: Updater?

    public let owner: String
    public let repo: String
    private let token: String

    init(owner: String, repo: String, token: String) {
        self.owner = owner
        self.repo = repo
        self.token = token
    }

    func setUpdater(_ updater: Updater) {
        self.updater = updater
    }



    func checkReleaseNotes() {
        fetchReleases { [weak self] releases in
            self?.releases = releases
        }
    }

    func loadGithubReleases(sheet: Bool, force: Bool = false, forceUpdate: Bool = false) {
        fetchReleases { [weak self] releases in
            guard let self = self else { return }
            self.releases = releases
            self.checkForUpdate(sheet: sheet, force: force, forceUpdate: forceUpdate)
        }
    }

    private func checkForUpdate(sheet: Bool, force: Bool = false, forceUpdate: Bool = false) {
        guard let latestRelease = releases.first else { return }
        let currentVersion = updater?.currentVersion ?? "0.0.0"

        // Numeric comparison ("5.10.0" > "5.9.0"); a plain String comparison got this wrong.
        updateAvailable = Self.isVersion(latestRelease.tagName, newerThan: currentVersion)

        // Set the sheet behavior
        DispatchQueue.main.async() {
            if sheet {
                self.sheet = true
                self.force = force && !self.updateAvailable
                self.forceUpdate = forceUpdate
            } else {
                self.sheet = false
                self.force = false
                self.forceUpdate = false
            }
        }

    }

    func ensureAppIsInApplicationsFolder() -> Bool {
        let appDirectory = Bundle.main.bundleURL.deletingLastPathComponent().path

        // Check if the app is in /Applications or ~/Applications
        let globalApplicationsPath = "/Applications"
        let userApplicationsPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path

        if appDirectory.hasPrefix(globalApplicationsPath) || appDirectory.hasPrefix(userApplicationsPath) {
            return true
        } else {
            var response: NSApplication.ModalResponse = .abort
            let alert = NSAlert()
            alert.messageText = "Attention!".localized()
            alert.informativeText = String(format: "To avoid updater permission issues, please move %@ to your Applications folder before updating.".localized(), Bundle.main.name)
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Okay".localized())
            alert.addButton(withTitle: "Ignore".localized())
            response = alert.runModal()
            return response == .alertSecondButtonReturn
        }
    }

    func downloadUpdate() {
        if !ensureAppIsInApplicationsFolder() {
            return
        }

        self.progressBar.0 = "Update in progress".localized()
        self.progressBar.1 = 0.1

        guard let latestRelease = self.releases.first else {
            DispatchQueue.main.async {
                self.progressBar.0 = "No releases available".localized()
                self.progressBar.1 = 0.0
            }
            return
        }
        
        guard let asset = selectAppropriateAsset(from: latestRelease.assets) else {
            DispatchQueue.main.async {
                self.progressBar.0 = "No downloadable update found".localized()
                self.progressBar.1 = 0.0
            }
            return
        }
        
        guard let url = URL(string: asset.url) else {
            DispatchQueue.main.async {
                self.progressBar.0 = "Invalid download URL".localized()
                self.progressBar.1 = 0.0
            }
            return
        }
        DispatchQueue.main.async {
            self.progressBar.1 = 0.2
        }
        
        var request = makeRequest(url: url, token: token)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        let appSupportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let destinationURL = appSupportDirectory
            .appendingPathComponent(Bundle.main.name)
            .appendingPathComponent(asset.name)

        let fileExists = FileManager.default.fileExists(atPath: destinationURL.path)

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            guard let data = data, error == nil else {
                printOS("Error fetching asset: \(error?.localizedDescription ?? "Unknown error")", category: LogCategory.updater)
                DispatchQueue.main.async {
                    self.progressBar.0 = "Download failed".localized()
                    self.progressBar.1 = 0.0
                }
                return
            }

            DispatchQueue.main.async {
                self.progressBar.1 = 0.3
            }

            do {
                if fileExists {
                    try FileManager.default.removeItem(at: destinationURL)
                }

                try data.write(to: destinationURL)

                DispatchQueue.main.async {
                    self.progressBar.1 = 0.4
                }

                self.unzipAndReplace(downloadedFileURL: destinationURL.path)

            } catch {
                printOS("Error saving downloaded file: \(error.localizedDescription)", category: LogCategory.updater)
                DispatchQueue.main.async {
                    self.progressBar.0 = "Failed to save update".localized()
                    self.progressBar.1 = 0.0
                }
            }
        }

        task.resume()
    }

    private func selectAppropriateAsset(from assets: [Asset]) -> Asset? {
        let currentArch = isOSArm() ? "arm" : "intel"
        let appName = Bundle.main.name

        let zipAssets = assets.filter { asset in
            asset.name.hasSuffix(".zip") && !asset.name.hasSuffix(".dmg")
        }

        let archSpecificAsset = zipAssets.first { asset in
            asset.name.contains("\(appName)-\(currentArch).zip")
        }

        if let archAsset = archSpecificAsset {
            return archAsset
        }

        let genericAsset = zipAssets.first { asset in
            asset.name == "\(appName).zip"
        }

        if let generic = genericAsset {
            return generic
        }
        
        return zipAssets.first
    }

    // MARK: - Secure install (AppleCleaner fork)
    //
    // The original implementation deleted the installed app first, then unzipped whatever was
    // downloaded in its place (retrying with administrator rights), without verifying anything.
    // This version:
    //   1. extracts the archive into a private staging folder (the installed app is untouched),
    //   2. requires exactly one .app named like the running app,
    //   3. verifies its code signature strictly: same bundle identifier, Apple-issued
    //      certificate, same Team ID as the running app,
    //   4. only then swaps it in with FileManager.replaceItemAt (the old app is kept if that fails),
    //      falling back, only when permissions require it, to an admin script that copies the
    //      bundle, makes the copy root-owned and checks its signature again before the swap
    //      (see adminInstallCommand).
    // A running app with no Team ID (ad-hoc / unsigned build) refuses to self-update.

    enum SecureUpdateError: Error, CustomStringConvertible {
        case extractionFailed(Int32)
        case unexpectedArchiveContent(String)
        case missingTeamIdentifier
        case signatureInvalid(OSStatus)

        var description: String {
            switch self {
            case .extractionFailed(let code): return "ditto failed with status \(code)"
            case .unexpectedArchiveContent(let detail): return "unexpected archive content: \(detail)"
            case .missingTeamIdentifier: return "running app has no Team ID; refusing to self-update"
            case .signatureInvalid(let status): return "code signature check failed (OSStatus \(status))"
            }
        }
    }

    private func setProgress(_ value: Double, _ text: String? = nil) {
        DispatchQueue.main.async {
            if let text { self.progressBar.0 = text }
            self.progressBar.1 = value
        }
    }

    private func unzipAndReplace(downloadedFileURL fileURL: String) {
        let zipURL = URL(fileURLWithPath: fileURL)
        let installedURL = Bundle.main.bundleURL
        var stagingDir: URL?

        defer {
            try? FileManager.default.removeItem(at: zipURL)
            if let stagingDir { try? FileManager.default.removeItem(at: stagingDir) }
        }

        do {
            setProgress(0.5)
            // Staging folder on the same volume as the installed app, private to this user.
            let staging = try FileManager.default.url(for: .itemReplacementDirectory,
                                                      in: .userDomainMask,
                                                      appropriateFor: installedURL,
                                                      create: true)
            stagingDir = staging

            try Self.extract(zip: zipURL, to: staging)
            setProgress(0.6)

            let newAppURL = try Self.locateSingleApp(in: staging, expectedName: installedURL.lastPathComponent)
            try Self.verifySignature(of: newAppURL)
            try Self.refuseDowngrade(newAppURL: newAppURL)
            printOS("Updater: downloaded app signature verified", category: LogCategory.updater)
            setProgress(0.8)

            do {
                _ = try FileManager.default.replaceItemAt(installedURL, withItemAt: newAppURL,
                                                          backupItemName: nil, options: [])
            } catch {
                printOS("Updater: replace without privileges failed (\(error)), asking for admin rights", category: LogCategory.updater)
                let command = Self.adminInstallCommand(stagedApp: newAppURL.path,
                                                       installedApp: installedURL.path,
                                                       requirement: try Self.updateRequirement())
                let (success, output) = runOSACommand(command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))
                guard success else {
                    printOS("Updater OSA failed: \(output ?? "")", category: LogCategory.updater)
                    setProgress(0.0, "Update failed - check permissions".localized())
                    return
                }
            }

            DispatchQueue.main.async {
                self.progressBar.0 = "Update completed".localized()
                self.progressBar.1 = 1.0
                self.updater?.setNextUpdateDate()
            }
        } catch {
            printOS("Updater: update rejected: \(error)", category: LogCategory.updater)
            setProgress(0.0, "Update rejected: signature check failed".localized())
        }
    }

    private static func extract(zip: URL, to directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-xk", zip.path, directory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SecureUpdateError.extractionFailed(process.terminationStatus)
        }
    }

    private static func locateSingleApp(in directory: URL, expectedName: String) throws -> URL {
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
        let apps = items.filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else {
            throw SecureUpdateError.unexpectedArchiveContent("expected exactly one .app, found \(apps.count)")
        }
        guard app.lastPathComponent == expectedName else {
            throw SecureUpdateError.unexpectedArchiveContent("app is named \(app.lastPathComponent), expected \(expectedName)")
        }
        if (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw SecureUpdateError.unexpectedArchiveContent("app bundle is a symbolic link")
        }
        return app
    }

    static func runningTeamIdentifier() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        return team
    }

    /// What an update must be: same bundle identifier, Apple-issued certificate, same team
    /// as the running app.
    private static func updateRequirement() throws -> String {
        guard let team = runningTeamIdentifier() else { throw SecureUpdateError.missingTeamIdentifier }
        guard let bundleID = Bundle.main.bundleIdentifier else {
            throw SecureUpdateError.unexpectedArchiveContent("running app has no bundle identifier")
        }
        return "identifier \"\(bundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Root script of the fallback used when the app cannot be replaced without privileges.
    ///
    /// The staging folder belongs to the user, so its content can change after the check made
    /// by this process. The script therefore copies the bundle next to the installed app,
    /// gives the copy to root so that nothing else can alter it, checks the signature of
    /// that copy against the same requirement, and only then swaps it in. The new app gets
    /// the owner and group of the app it replaces.
    static func adminInstallCommand(stagedApp: String, installedApp: String, requirement: String) -> String {
        let src = shellQuoted(stagedApp)
        let dst = shellQuoted(installedApp)
        let tmp = shellQuoted(installedApp + ".updating")
        let req = shellQuoted(requirement)
        return "OWNER=$(/usr/bin/stat -f %u:%g \(dst)) && /bin/rm -rf \(tmp) && /usr/bin/ditto \(src) \(tmp)"
            + " && /usr/sbin/chown -R 0:0 \(tmp)"
            + " && /usr/bin/codesign --verify --deep --strict -R=\(req) \(tmp)"
            + " && /bin/rm -rf \(dst) && /bin/mv \(tmp) \(dst) && /usr/sbin/chown -R \"$OWNER\" \(dst)"
            + " || { /bin/rm -rf \(tmp) ; exit 1 ; }"
    }

    private static func verifySignature(of appURL: URL) throws {
        let requirementText = try updateRequirement()

        var requirement: SecRequirement?
        var status = SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else { throw SecureUpdateError.signatureInvalid(status) }

        var staticCode: SecStaticCode?
        status = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard status == errSecSuccess, let staticCode else { throw SecureUpdateError.signatureInvalid(status) }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        status = SecStaticCodeCheckValidity(staticCode, flags, requirement)
        guard status == errSecSuccess else { throw SecureUpdateError.signatureInvalid(status) }
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func clean(_ v: String) -> String {
            v.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        }
        return clean(candidate).compare(clean(current), options: .numeric) == .orderedDescending
    }

    /// Refuse to install a bundle whose version is older than the running app (downgrade attack).
    private static func refuseDowngrade(newAppURL: URL) throws {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard let newVersion = Bundle(url: newAppURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            throw SecureUpdateError.unexpectedArchiveContent("downloaded app has no version")
        }
        if isVersion(current, newerThan: newVersion) {
            throw SecureUpdateError.unexpectedArchiveContent("downloaded version \(newVersion) is older than installed \(current)")
        }
    }

    private static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func fetchReleases(completion: @escaping ([Release]) -> Void) {
        let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases")!
        let request = makeRequest(url: url, token: token)
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard self != nil else { return }

            if handleGitHubResponseErrors(response: response, error: error) {
                return
            }

            guard let data = data,
                  let decodedResponse = try? JSONDecoder().decode([Release].self, from: data) else {
                return
            }

            let releases = Array(decodedResponse.prefix(3))
            DispatchQueue.main.async {
                completion(releases)
            }
        }.resume()
    }
}

// Helper function to create URLRequests with an optional token
public func makeRequest(url: URL, token: String) -> URLRequest {
    var request = URLRequest(url: url)
    if !token.isEmpty {
        request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
    }
    return request
}

// Helper for github responses
public func handleGitHubResponseErrors(response: URLResponse?, error: Error?) -> Bool {
    if let error = error {
        printOS("Updater Network error: \(error.localizedDescription)", category: LogCategory.updater)
        return true
    }

    guard let httpResponse = response as? HTTPURLResponse else {
        printOS("Updater: invalid response type", category: LogCategory.updater)
        return true
    }

    guard httpResponse.statusCode == 200 else {
        printOS("Updater HTTP error: \(httpResponse.statusCode) — \(httpResponse.url?.absoluteString ?? "No URL")", category: LogCategory.updater)
        return true
    }

    return false
}


public func runShellCommand(_ command: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", command]
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw NSError(domain: "ShellCommandError", code: Int(process.terminationStatus), userInfo: nil)
    }
}

func runOSACommand(_ shellCommand: String) -> (Bool, String?) {
    let prompt = "\(Bundle.main.name) needs permission to complete the update"
    let appleScript = "do shell script \"\(shellCommand)\" with administrator privileges with prompt \"\(prompt)\""
    let task = Process()
    task.launchPath = "/usr/bin/osascript"
    task.arguments = ["-e", appleScript]

    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe

    do {
        try task.run()
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (task.terminationStatus == 0, output)
    } catch {
        printOS("osascript failed: \(error)")
        return (false, nil)
    }
}
