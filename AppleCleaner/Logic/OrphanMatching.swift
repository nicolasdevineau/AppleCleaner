//
//  OrphanMatching.swift
//  AppleCleaner
//
//  Extra rules of the orphaned files search (AppleCleaner fork).
//

import Foundation

enum OrphanMatching {
    static func publisherKeys(bundleIdentifier: String) -> Set<String> {
        []
    }

    static func isNamedAfterPublisher(itemName: String, publisherKeys: Set<String>) -> Bool {
        false
    }

    static func startsWithShortAppName(itemName: String, appName: String) -> Bool {
        false
    }
}
