//
//  DeepLinkURL.swift
//  AppleCleaner
//
//  The applecleaner:// links that Sentinel, the Finder extension and the Services menu
//  send to the app to show one application.
//

import Foundation

enum DeepLinkURL {
    static let scheme = "applecleaner"

    /// Link asking the app to show the application at `path`.
    static func openApp(path: String, host: String) -> URL? {
        URL(string: "\(scheme)://\(host)?path=\(path)")
    }
}
