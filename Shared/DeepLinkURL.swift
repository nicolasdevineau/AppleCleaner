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
    /// URLComponents encodes the path as one query value, so a name that contains `&`, `#`
    /// or `%` reaches the app unchanged.
    static func openApp(path: String, host: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        return components.url
    }
}
