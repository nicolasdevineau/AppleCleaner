//
//  AppGroupDefaults.swift
//  PwareCleaner
//
//  Created by Alin Lupascu on 9/30/25.
//  Modified in the PwareCleaner fork of Pearcleaner (the git history shows the changes).
//

import Foundation

extension UserDefaults {
    /// "<team ID>.com.nicolasdevineau.PwareCleaner", written into Info.plist at build time.
    /// On macOS an app group prefixed by the team ID needs no provisioning profile, unlike an
    /// iOS-style "group." ID: with a free developer account a profile expires after 7 days.
    static let appGroupIdentifier = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String ?? ""

    static let appGroup = UserDefaults(suiteName: appGroupIdentifier) ?? .standard

    struct Keys {
        static let showAppIconInMenu = "showAppIconInMenu"
    }

    // Setting for showing app icon in context menu
    static var showAppIconInMenu: Bool {
        get {
            return appGroup.bool(forKey: Keys.showAppIconInMenu)
        }
        set {
            appGroup.set(newValue, forKey: Keys.showAppIconInMenu)
        }
    }
}
