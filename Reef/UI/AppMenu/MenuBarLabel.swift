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
    @ObservedObject private var activeLayout = ActiveLayout.shared
    @AppStorage("showActiveProfileInMenuBar") private var showActiveProfileInMenuBar = false
    @AppStorage("showNumbersInMenuBar") private var showNumbersInMenuBar = false
    @AppStorage("menuBarNumbersStyle") private var menuBarNumbersStyle = "numbers"
    @AppStorage("menuBarNumbersCompact") private var menuBarNumbersCompact = false

    static func labelText(for profile: Profile?) -> String {
        guard let profile else { return "" }
        return profile.name
    }

    private var text: String {
        Self.labelText(for: profileManager.currentProfile)
    }

    private var numbersImage: NSImage {
        let profile = profileManager.currentProfile
        let bindings = profile?.bindings ?? []
        var layouts: [Int: [String]] = [:]
        for number in profile?.layoutSlots ?? [] {
            layouts[number] = profile?.layout(for: number)?.slots.map(\.bundleIdentifier)
        }
        let slots = MenuBarNumbers.slots(bindings: bindings, layouts: layouts, front: frontApp.bundleIdentifier)

        // Compact: the front app's icon (in the icon styles), then "2 | 4": its number and
        // how many apps are bound. An app without a number shows "* | 4".
        var numbers = slots.numbers
        var count: MenuBarNumbers.Count?
        if menuBarNumbersCompact {
            let showsIcon = menuBarNumbersStyle != "numbers"
            numbers = showsIcon ? (slots.current.map { [$0] } ?? []) : []
            // Letter layouts count too, and name the front app when it has no number of its own.
            let letters = profile?.letterLayoutKeys ?? []
            let letter = frontApp.bundleIdentifier.flatMap { id in
                letters.first { profile?.layout(forKey: $0)?.slots.contains { $0.bundleIdentifier == id } == true }
            }
            // The layout you last opened wins while you're in one of its windows: Finder can
            // be 4 on its own and part of S, and after ⌥S it should say S.
            let opened = activeLayout.key.flatMap { key in
                frontApp.bundleIdentifier.map(activeLayout.apps.contains) == true ? key.uppercased() : nil
            }
            count = MenuBarNumbers.Count(current: opened ?? slots.current.map(String.init) ?? letter?.uppercased(),
                                         total: slots.numbers.count + letters.count)
        }

        switch menuBarNumbersStyle {
        case "icons", "mono", "both":
            return MenuBarNumbers.iconImage(
                bindings: bindings,
                numbers: numbers,
                current: slots.current,
                withNumbers: menuBarNumbersStyle == "both" && !menuBarNumbersCompact,
                mono: menuBarNumbersStyle == "mono",
                layoutPanes: layouts.mapValues(\.count),
                // Compact: the icon of the app you're in, when the count names a key for it.
                frontAppIcon: menuBarNumbersCompact && count?.current != nil ? frontApp.bundleIdentifier : nil,
                count: count
            )
        default:
            return MenuBarNumbers.image(
                glyph: NSImage(named: "menu_placeholder"),
                numbers: numbers,
                current: slots.current,
                count: count
            )
        }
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
