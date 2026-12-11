//
//  OrphanMatchingTests: the two rules that keep, out of the orphan list, files that the
//  name-based search missed although their app is installed
//  (PwareCleaner/Logic/OrphanMatching.swift).
//

import Foundation

startTests()

// Rule 1: a folder named after the publisher part of an installed app's bundle identifier.
do {
    let keys = OrphanMatching.publisherKeys(bundleIdentifier: "com.riotgames.RiotGames.RiotClient")
    check(OrphanMatching.isNamedAfterPublisher(itemName: "Riot Games", publisherKeys: keys),
          "the folder 'Riot Games' belongs to an installed app of com.riotgames")
    check(OrphanMatching.isNamedAfterPublisher(itemName: "riotgames", publisherKeys: keys),
          "the comparison ignores case and spaces")
    check(!OrphanMatching.isNamedAfterPublisher(itemName: "Riot Games Old Launcher", publisherKeys: keys),
          "a longer name is not taken for the publisher folder")
    check(!OrphanMatching.isNamedAfterPublisher(itemName: "com", publisherKeys: keys),
          "'com' is not a publisher")
    check(!keys.contains("com"), "generic parts (com, org, app…) are left out of the keys")
}
do {
    let keys = OrphanMatching.publisherKeys(bundleIdentifier: "io.abc.App")
    check(keys.isEmpty, "parts shorter than 4 characters and generic parts give no key")
    check(!OrphanMatching.isNamedAfterPublisher(itemName: "abc", publisherKeys: keys),
          "a 3-letter part does not protect a folder")
}

// Rule 2: an app whose name is too short for the general rule (fewer than 5 characters).
do {
    check(OrphanMatching.startsWithShortAppName(itemName: "Echo", appName: "Echo"), "the app's exact name matches")
    check(OrphanMatching.startsWithShortAppName(itemName: "EchoServer", appName: "Echo"), "EchoServer belongs to Echo (capital letter after the name)")
    check(OrphanMatching.startsWithShortAppName(itemName: "EchoData", appName: "Echo"), "EchoData belongs to Echo")
    check(OrphanMatching.startsWithShortAppName(itemName: "echo-2026-12-11.log", appName: "Echo"), "echo-… belongs to Echo (separator after the name)")
    check(OrphanMatching.startsWithShortAppName(itemName: "Echo.plist", appName: "Echo"), "Echo.plist belongs to Echo")
    check(OrphanMatching.startsWithShortAppName(itemName: "echo 2", appName: "Echo"), "a space or a digit after the name counts")
    check(!OrphanMatching.startsWithShortAppName(itemName: "Echoes", appName: "Echo"), "Echoes is another word, not Echo")
    check(!OrphanMatching.startsWithShortAppName(itemName: "echolocation", appName: "Echo"), "echolocation is another word")
    check(!OrphanMatching.startsWithShortAppName(itemName: "MyEcho", appName: "Echo"), "the name must be at the start")
    check(!OrphanMatching.startsWithShortAppName(itemName: "GoLand", appName: "Go"), "names of fewer than 3 characters are never used")
    check(!OrphanMatching.startsWithShortAppName(itemName: "Notes Helper", appName: "Notes"), "names of 5 characters or more are left to the general rule")
}

finishTests()
