//
//  MenuBarLabel.swift
//  Reef
//
//  The menu-bar label: the Reef glyph, optionally followed by the current
//  profile name.
//

import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var profileManager: ProfileManager
    @ObservedObject private var secureInput = SecureInputWatch.shared
    @AppStorage("showActiveProfileInMenuBar") private var showActiveProfileInMenuBar = false

    static func labelText(for profile: Profile?) -> String {
        guard let profile else { return "" }
        return profile.name
    }

    private var text: String {
        Self.labelText(for: profileManager.currentProfile)
    }

    var body: some View {
        HStack(spacing: 4) {
            // While shortcuts can't arrive, the icon itself turns into a warning (a menu bar
            // label draws only one image); the menu says why.
            if secureInput.stuck != nil {
                Image(systemName: "exclamationmark.triangle.fill")
            } else {
                Image("menu_placeholder")
                    .renderingMode(.template)
            }
            if showActiveProfileInMenuBar, !text.isEmpty {
                Text(text)
            }
        }
    }
}
