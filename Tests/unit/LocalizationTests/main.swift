//
//  LocalizationTests/main.swift
//  Every text that macOS shows for PwareCleaner outside its own windows (the Services menu
//  of the Finder, the Finder extension's menu item) must exist in every language of the app.
//
//  The repository is found from this file's own path, as compiled by run.sh.
//

import Foundation

startTests()

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().path

func json(_ path: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: root + "/" + path) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// language -> translated value, for one key of a string catalog.
func translations(_ catalog: [String: Any]?, _ key: String) -> [String: String] {
    let strings = catalog?["strings"] as? [String: Any]
    let entry = strings?[key] as? [String: Any]
    let localizations = entry?["localizations"] as? [String: Any] ?? [:]
    var result: [String: String] = [:]
    for (language, value) in localizations {
        let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any]
        if unit?["state"] as? String == "translated", let text = unit?["value"] as? String, !text.isEmpty {
            result[language] = text
        }
    }
    return result
}

// The languages of the app: every language used in its main string catalog, besides English.
let appCatalog = json("PwareCleaner/Resources/Localizable.xcstrings")
var appLanguages = Set<String>()
for case let entry as [String: Any] in (appCatalog?["strings"] as? [String: Any] ?? [:]).values {
    appLanguages.formUnion((entry["localizations"] as? [String: Any] ?? [:]).keys)
}
// The source language is the key itself: a catalog needs no entry for it.
appLanguages.remove(appCatalog?["sourceLanguage"] as? String ?? "en")
check(appLanguages.count >= 19, "the app's catalog has its 19 languages (found \(appLanguages.count))")

// 1. Services menu: macOS looks up the NSMenuItem default title in ServicesMenu.strings
//    (developer.apple.com, Services Implementation Guide, "Services Properties").
let infoData = FileManager.default.contents(atPath: root + "/PwareCleaner/Resources/Info.plist") ?? Data()
let info = (try? PropertyListSerialization.propertyList(from: infoData, format: nil)) as? [String: Any]
let services = info?["NSServices"] as? [[String: Any]] ?? []
check(!services.isEmpty, "Info.plist declares the Services menu entry")
let servicesCatalog = json("PwareCleaner/Resources/ServicesMenu.xcstrings")
check(servicesCatalog != nil, "PwareCleaner/Resources/ServicesMenu.xcstrings exists and is valid JSON")
for service in services {
    guard let title = (service["NSMenuItem"] as? [String: String])?["default"] else {
        check(false, "a Services entry has a default menu title")
        continue
    }
    let found = translations(servicesCatalog, title)
    let missing = appLanguages.subtracting(found.keys).sorted()
    check(missing.isEmpty, "Services entry \"\(title)\" is translated in every app language (missing: \(missing))")
}
let project = (try? String(contentsOfFile: root + "/PwareCleaner.xcodeproj/project.pbxproj", encoding: .utf8)) ?? ""
check(project.contains("ServicesMenu.xcstrings in Resources"), "ServicesMenu.xcstrings is copied into the app")

// 2. Finder extension: its own catalog must cover the same languages as the app.
let finderCatalog = json("FinderOpen/Localizable.xcstrings")
let finderKeys = (finderCatalog?["strings"] as? [String: Any] ?? [:]).keys.sorted()
check(!finderKeys.isEmpty, "the Finder extension's catalog has strings")
for key in finderKeys {
    let missing = appLanguages.subtracting(translations(finderCatalog, key).keys).sorted()
    check(missing.isEmpty, "Finder extension \"\(key)\" is translated in every app language (missing: \(missing))")
}

finishTests()
