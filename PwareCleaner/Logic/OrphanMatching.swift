//
//  OrphanMatching.swift
//  PwareCleaner
//
//  Extra rules of the orphaned files search (PwareCleaner fork).
//
//  The search knows that a file belongs to an installed app when its path contains the
//  app's bundle identifier, or its name when the name has 5 characters or more. Two cases
//  escape that: a folder named after the publisher only ("Riot Games" for
//  com.riotgames.RiotGames.RiotClient), and the files of an app with a short name ("Echo").
//  Both rules only ever keep a file out of the orphan list.
//

import Foundation

enum OrphanMatching {
    /// Parts of a bundle identifier that name neither a publisher nor a product: a folder
    /// called "Helper" or "Desktop" says nothing about who owns it.
    static let genericParts: Set<String> = [
        "com", "org", "net", "edu", "gov", "www", "info", "tech", "name", "cloud", "online", "site",
        "store", "studio", "app", "apps", "application", "mac", "macos", "osx", "ios", "desktop",
        "client", "helper", "agent", "daemon", "launcher", "updater", "installer", "software",
        "labs", "group", "team", "inc", "ltd", "llc", "gmbh"
    ]

    /// Shorter parts are too common as ordinary words to protect a folder.
    static let minimumPublisherKeyLength = 4

    /// App names of this length are handled here; longer ones by the general rule, and
    /// shorter ones are never used (too many unrelated names start with two letters).
    static let shortAppNameLengths = 3...4

    /// Lowercased letters and digits only, as the rest of the search compares names.
    static func normalized(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            result.append(scalar)
        }
        return String(result).lowercased()
    }

    /// The parts of a bundle identifier that can name a publisher's or a product's folder.
    static func publisherKeys(bundleIdentifier: String) -> Set<String> {
        Set(bundleIdentifier.split(separator: ".")
            .map { normalized(String($0)) }
            .filter { $0.count >= minimumPublisherKeyLength && !genericParts.contains($0) })
    }

    /// True when the item's whole name is one of the keys ("Riot Games" for "riotgames").
    static func isNamedAfterPublisher(itemName: String, publisherKeys: Set<String>) -> Bool {
        publisherKeys.contains(normalized(itemName))
    }

    /// True when `itemName` starts with the short app name and the name ends there: end of
    /// the item's name, a character that is not a letter, or a capital letter after a small
    /// one ("EchoServer", "echo-1.log", "Echo.plist", but not "Echoes").
    static func startsWithShortAppName(itemName: String, appName: String) -> Bool {
        let name = Array(appName.trimmingCharacters(in: .whitespaces))
        guard shortAppNameLengths.contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }

        let item = Array(itemName)
        guard item.count >= name.count,
              zip(item, name).allSatisfy({ $0.lowercased() == $1.lowercased() }) else { return false }
        guard item.count > name.count else { return true }

        let next = item[name.count]
        let last = item[name.count - 1]
        if !next.isLetter { return true }
        return next.isUppercase && last.isLowercase
    }
}
