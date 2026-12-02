//
//  MenuBarLabel.swift
//  Reef
//
//  The menu-bar label: the Reef glyph, optionally followed by the bound numbers
//  (front app's number highlighted) and the current profile name.
//

import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var profileManager: ProfileManager
    @ObservedObject private var secureInput = SecureInputWatch.shared
    @ObservedObject private var frontApp = FrontAppWatch.shared
    @AppStorage("showActiveProfileInMenuBar") private var showActiveProfileInMenuBar = false
    @AppStorage("showNumbersInMenuBar") private var showNumbersInMenuBar = false
    @AppStorage("menuBarNumbersStyle") private var menuBarNumbersStyle = "numbers"

    static func labelText(for profile: Profile?) -> String {
        guard let profile else { return "" }
        return profile.name
    }

    private var text: String {
        Self.labelText(for: profileManager.currentProfile)
    }

    private var numbersImage: NSImage {
        let slots = MenuBarNumbers.slots(
            bindings: profileManager.currentProfile?.bindings ?? [],
            front: frontApp.bundleIdentifier
        )
        if menuBarNumbersStyle == "icons" || menuBarNumbersStyle == "both" {
            return MenuBarNumbers.iconImage(
                bindings: profileManager.currentProfile?.bindings ?? [],
                numbers: slots.numbers,
                current: slots.current,
                withNumbers: menuBarNumbersStyle == "both"
            )
        }
        return MenuBarNumbers.image(
            glyph: NSImage(named: "menu_placeholder"),
            numbers: slots.numbers,
            current: slots.current
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            // While shortcuts can't arrive, the icon itself turns into a warning (a menu bar
            // label draws only one image); the menu says why.
            if secureInput.stuck != nil {
                Image(systemName: "exclamationmark.triangle.fill")
            } else if showNumbersInMenuBar {
                Image(nsImage: numbersImage)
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
