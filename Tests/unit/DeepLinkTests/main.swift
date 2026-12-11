//
//  DeepLinkTests: the applecleaner:// links that Sentinel, the Finder extension and the
//  Services menu send to the app (Shared/DeepLinkURL.swift).
//

import Foundation

startTests()

/// What the app reads back from a link (same calls as DeeplinkManager.handleDeepLinkedApps).
func pathRead(from url: URL?) -> String? {
    guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
    return components.queryItems?.first(where: { $0.name == "path" })?.value
}

let awkwardPaths = [
    "/Applications/Plain.app",
    "/Applications/With Space.app",
    "/Applications/Tom & Jerry.app",
    "/Applications/Issue #1.app",
    "/Applications/Why?.app",
    "/Applications/a=b+c.app",
    "/Applications/100%.app",
    "/Applications/Café ☕️.app",
    "/Users/me/.Trash/A & B #2?.app",
]

for path in awkwardPaths {
    let url = DeepLinkURL.openApp(path: path, host: "openApp")
    check(pathRead(from: url) == path, "the app reads back the path \(path)")
}

do {
    let url = DeepLinkURL.openApp(path: "/Applications/Tom & Jerry.app", host: "com.example.App")
    check(url?.scheme == "applecleaner", "the link uses the applecleaner scheme")
    check(url?.host == "com.example.App", "the link keeps the host it was given")
    let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true) }?.queryItems ?? []
    check(items.count == 1, "the link carries a single query item even when the path contains &")
    check(url?.fragment == nil, "a # in the path does not become a fragment")
}

finishTests()
