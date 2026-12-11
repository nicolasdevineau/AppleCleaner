//
//  OrphanedServicesTests: background services whose owner is gone
//  (PwareCleaner/Logic/OrphanedServices.swift). The launchctl texts below are copied from
//  macOS 27.3 (indentation with tabs, as launchctl prints it).
//

import Foundation

startTests()

// MARK: - launchctl print system: the services section

let domainPrint = [
    "system = {",
    "\ttype = system",
    "\thandle = 0",
    "\tservice stats = {",
    "\t\tcom.apple.launchd.service-stats-default (4096 records)",
    "\t}",
    "\tservices = {",
    "\t\t       0      - \tcom.vix.cron",
    "\t\t       0      0 \tcom.example.GoneApp.Helper",
    "\t\t    1347      - \tNetworkExtension.io.tailscale.ipn.macsys.network-extension.1.106.4.101.106.4",
    "\t\t       0  (pe) \tcom.example.pending",
    "\t}",
    "\tendpoints = {",
    "\t\t0x172bc3    M   D   com.example.GoneApp.Helper",
    "\t}",
    "\tdisabled services = {",
    "\t\t\"com.example.OtherGone.Helper\" => enabled",
    "\t}",
    "}"
].joined(separator: "\n")

do {
    let services = OrphanedServices.services(inDomainPrint: domainPrint)
    check(services.map(\.label) == ["com.vix.cron",
                                    "com.example.GoneApp.Helper",
                                    "NetworkExtension.io.tailscale.ipn.macsys.network-extension.1.106.4.101.106.4",
                                    "com.example.pending"],
          "only the lines of the services section are read (not endpoints, not disabled services)")
    check(services.first?.pid == nil && services.first?.status == "-", "PID 0 means not running")
    check(services[2].pid == "1347", "the PID of a running service is kept")
    check(services[3].status == "(pe)", "a status in parentheses is kept as printed")
    check(OrphanedServices.services(inDomainPrint: "").isEmpty, "an empty text gives no service")
}

// MARK: - launchctl print system/<label>

let orphanHelperPrint = [
    "system/com.example.GoneApp.Helper = {",
    "\tactive count = 0",
    "\tpath = (submitted by smd.36642)",
    "\ttype = Submitted",
    "\tmanaged_by = com.apple.xpc.ServiceManagement",
    "\tstate = not running",
    "",
    "\tprogram identifier = Contents/MacOS/Helper (mode: 2)",
    "\tparent bundle identifier = com.example.GoneApp",
    "\tparent bundle version = 121",
    "\tBTM uuid = 685D6F7B-567D-4018-BB61-41864CDC6649",
    "\tdefault environment = {",
    "\t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin",
    "\t}",
    "",
    "\tresource coalition = {",
    "\t\tID = 33724",
    "\t\ttype = resource",
    "\t\tstate = active",
    "\t}",
    "",
    "\tdomain = system",
    "\truns = 40",
    "\tlast exit code = 0",
    "\tspawn type = daemon (3)",
    "\tjob state = exited",
    "",
    "\tproperties = partial import | resolve program | has LWCR",
    "}"
].joined(separator: "\n")

let loginItemPrint = [
    "gui/501/com.1password.1password-launcher = {",
    "\tactive count = 0",
    "\tpath = (submitted by smd.553)",
    "\ttype = Submitted",
    "\tmanaged_by = com.apple.xpc.ServiceManagement",
    "\tstate = not running",
    "",
    "\tprogram identifier = com.1password.1password-launcher (mode: 1)",
    "\tparent bundle identifier = com.1password.1password",
    "\tlast exit code = 0",
    "}"
].joined(separator: "\n")

let plainDaemonPrint = [
    "system/com.vix.cron = {",
    "\tactive count = 1",
    "\tpath = /System/Library/LaunchDaemons/com.vix.cron.plist",
    "\ttype = LaunchDaemon",
    "\tstate = running",
    "\tprogram = /usr/sbin/cron",
    "\tpid = 412",
    "}"
].joined(separator: "\n")

do {
    guard let job = OrphanedServices.jobInfo(fromJobPrint: orphanHelperPrint) else {
        check(false, "the description of an SMAppService daemon is read"); finishTests()
    }
    check(job.isSubmittedByServiceManagement, "'submitted by smd' + managed_by ServiceManagement is an SMAppService job")
    check(job.parentBundleIdentifier == "com.example.GoneApp", "the parent bundle identifier is read")
    check(job.programIdentifier == "Contents/MacOS/Helper", "the program identifier is read without its mode")
    check(!job.isRunning && job.pid == nil, "'state = not running' is not running")
    check(job.lastExitCode == "0", "the last exit code is read")
    check(job.isRunning == false, "the 'state = active' of a nested section is ignored")

    check(OrphanedServices.orphanReason(forJob: job, appExists: { _ in false })
            == .missingApp("com.example.GoneApp"),
          "an SMAppService job whose app is gone is an orphan")
    check(OrphanedServices.orphanReason(forJob: job, appExists: { $0 == "com.example.GoneApp" }) == nil,
          "an SMAppService job whose app is present is not an orphan")
}
do {
    let job = OrphanedServices.jobInfo(fromJobPrint: loginItemPrint)
    check(job?.parentBundleIdentifier == "com.1password.1password" && job?.programIdentifier == "com.1password.1password-launcher",
          "a login item (mode 1) is read too")
}
do {
    guard let job = OrphanedServices.jobInfo(fromJobPrint: plainDaemonPrint) else {
        check(false, "the description of a plain daemon is read"); finishTests()
    }
    check(!job.isSubmittedByServiceManagement, "a daemon loaded from a plist is not an SMAppService job")
    check(job.isRunning && job.pid == "412", "'state = running' and its PID are read")
    check(OrphanedServices.orphanReason(forJob: job, appExists: { _ in false }) == nil,
          "a job that is not from SMAppService is never judged by its parent app")
    let running = OrphanedServices.JobInfo(isSubmittedByServiceManagement: true, parentBundleIdentifier: "com.gone.App",
                                           programIdentifier: nil, isRunning: true, pid: "9", lastExitCode: nil)
    check(OrphanedServices.orphanReason(forJob: running, appExists: { _ in false }) == nil,
          "a running service is never an orphan")
    let noParent = OrphanedServices.JobInfo(isSubmittedByServiceManagement: true, parentBundleIdentifier: nil,
                                            programIdentifier: nil, isRunning: false, pid: nil, lastExitCode: "0")
    check(OrphanedServices.orphanReason(forJob: noParent, appExists: { _ in false }) == nil,
          "a submitted job without a parent app (a network extension, for instance) is not judged")
}
do {
    let missing = "Bad request.\nCould not find service \"com.example.OtherGone.Helper\" in domain for system"
    check(OrphanedServices.jobInfo(fromJobPrint: missing) == nil, "'Could not find service' gives no job")
}

// MARK: - What a property list starts

do {
    typealias T = OrphanedServices.Target
    check(OrphanedServices.targets(program: nil, arguments: ["/opt/app/bin/agent", "--quiet"]) == [T.path("/opt/app/bin/agent")],
          "ProgramArguments[0] is the program")
    check(OrphanedServices.targets(program: "/opt/app/bin/agent", arguments: ["agent", "/tmp/x"]) == [T.path("/opt/app/bin/agent")],
          "Program wins; its own arguments are not checked")
    check(OrphanedServices.targets(program: nil, arguments: ["/bin/zsh", "/Users/n/EchoAuto/src/auto/echo-auto.sh"])
            == [T.path("/bin/zsh"), T.path("/Users/n/EchoAuto/src/auto/echo-auto.sh")],
          "a shell script is checked, not only the shell")
    check(OrphanedServices.targets(program: nil, arguments: ["/bin/bash", "-l", "/opt/run.sh"]) == [T.path("/bin/bash"), T.path("/opt/run.sh")],
          "the options of the shell are skipped")
    check(OrphanedServices.targets(program: nil, arguments: ["/bin/sh", "-c", "/opt/gone/tool --flag"]) == [T.path("/bin/sh")],
          "an inline shell command gives nothing to check beyond the shell")
    check(OrphanedServices.targets(program: nil, arguments: ["/bin/zsh", "-lc", "/opt/gone/tool"]) == [T.path("/bin/zsh")],
          "a grouped -c option is an inline command too")
    check(OrphanedServices.targets(program: nil, arguments: ["/usr/bin/open", "-a", "/Applications/Baskul.app"])
            == [T.path("/usr/bin/open"), T.path("/Applications/Baskul.app")],
          "open -a <path> checks the app")
    check(OrphanedServices.targets(program: nil, arguments: ["/usr/bin/open", "-b", "com.example.App", "--args", "/nope"])
            == [T.path("/usr/bin/open"), T.bundleIdentifier("com.example.App")],
          "open -b checks the app by bundle identifier, and what follows --args is not checked")
    check(OrphanedServices.targets(program: nil, arguments: ["/usr/bin/open", "-a", "Safari"]) == [T.path("/usr/bin/open")],
          "open -a <name> cannot be checked")
    check(OrphanedServices.targets(program: nil, arguments: ["/usr/bin/env", "PATH=/x", "/opt/tool"]) == [T.path("/usr/bin/env"), T.path("/opt/tool")],
          "env: the program after the variables is checked")
    check(OrphanedServices.targets(program: nil, arguments: ["relative/tool"]).isEmpty, "a relative path is never checked")
    check(OrphanedServices.targets(program: nil, arguments: []).isEmpty, "no program, nothing to check")
}

// MARK: - Orphaned property lists

do {
    let existing: Set<String> = ["/bin/zsh", "/usr/bin/open", "/Applications/Baskul.app", "/Volumes/Macintosh NVMe"]
    let exists: (String) -> Bool = { existing.contains($0) }
    let noApp: (String) -> Bool = { _ in false }

    check(OrphanedServices.orphanReason(forPlist: [:], fileExists: exists, appExists: noApp) == .emptyDefinition,
          "an empty <dict/> (left by Google Keystone) is an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "com.valvesoftware.steamclean",
                                                   "ProgramArguments": ["/Users/n/Library/Application Support/Steam/SteamApps/steamclean"]],
                                        fileExists: exists, appExists: noApp)
            == .missingProgram("/Users/n/Library/Application Support/Steam/SteamApps/steamclean"),
          "a plist whose program is gone is an orphan (Steam's steamclean)")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "net.starbreakers.baskul",
                                                   "ProgramArguments": ["/usr/bin/open", "-a", "/Applications/Baskul.app"]],
                                        fileExists: exists, appExists: noApp) == nil,
          "open -a with an app that exists is not an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "ProgramArguments": ["/bin/zsh", "/opt/gone.sh"]],
                                        fileExists: exists, appExists: noApp) == .missingProgram("/opt/gone.sh"),
          "a shell job whose script is gone is an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "ProgramArguments": ["/usr/bin/open", "-b", "com.gone.App"]],
                                        fileExists: exists, appExists: noApp) == .missingApp("com.gone.App"),
          "open -b with an app that is gone is an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "Program": "/Volumes/Offline Disk/App.app/Contents/MacOS/App"],
                                        fileExists: exists, appExists: noApp) == nil,
          "a program on a volume that is not mounted is not called an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "Program": "/Volumes/Macintosh NVMe/gone/tool"],
                                        fileExists: exists, appExists: noApp) == .missingProgram("/Volumes/Macintosh NVMe/gone/tool"),
          "a program missing from a mounted volume is an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "ProgramArguments": ["tool"]],
                                        fileExists: exists, appExists: noApp) == nil,
          "a program looked up in PATH cannot be judged, so it is not an orphan")
    check(OrphanedServices.orphanReason(forPlist: ["Label": "x", "BundleProgram": "Contents/MacOS/x"],
                                        fileExists: exists, appExists: noApp) == nil,
          "a plist with only a BundleProgram is not called empty")
}

// MARK: - Present apps and removal rules

do {
    let paths = ["/Applications/PwareCleaner.app", "/Users/n/.Trash/Old.app", "/Applications/Gone.app"]
    let existing: Set<String> = ["/Applications/PwareCleaner.app", "/Users/n/.Trash/Old.app"]
    check(OrphanedServices.presentAppPaths(paths, fileExists: { existing.contains($0) }) == ["/Applications/PwareCleaner.app"],
          "an app that LaunchServices remembers but that is gone, or that is in the Trash, does not count")

    let home = "/Users/n"
    check(OrphanedServices.isRemovablePlistLocation("/Users/n/Library/LaunchAgents/com.x.plist", homeDirectory: home),
          "a plist of ~/Library/LaunchAgents can be moved to the Trash")
    check(OrphanedServices.isRemovablePlistLocation("/Library/LaunchDaemons/com.x.plist", homeDirectory: home),
          "a plist of /Library/LaunchDaemons can be moved to the Trash")
    check(!OrphanedServices.isRemovablePlistLocation("/System/Library/LaunchDaemons/com.x.plist", homeDirectory: home),
          "a plist of /System is never moved")
    check(!OrphanedServices.isRemovablePlistLocation("/Applications/A.app/Contents/Library/LaunchDaemons/com.x.plist", homeDirectory: home),
          "a plist inside an app bundle is never moved")
    check(!OrphanedServices.isRemovablePlistLocation("/Library/LaunchDaemons/../LaunchDaemons/com.x.plist", homeDirectory: home),
          "a path with .. is refused")
    check(!OrphanedServices.isRemovablePlistLocation("Runtime Only", homeDirectory: home),
          "a service without a file has nothing to move")

    check(OrphanedServices.isAlreadyGone(bootoutOutput: "Boot-out failed: 3: No such process"),
          "bootout of a service that is already gone counts as done")
    check(OrphanedServices.isAlreadyGone(bootoutOutput: "Boot-out failed: 113: Could not find specified service"),
          "error 113 counts as done")
    check(!OrphanedServices.isAlreadyGone(bootoutOutput: "Boot-out failed: 1: Operation not permitted"),
          "a refusal is not counted as done")
}

finishTests()
