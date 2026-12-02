//
//  ModifierManager.swift
//  Reef
//
//  Created by Xander Gouws on 30-01-2026.
//

import SwiftUI
import KeyboardShortcuts

@MainActor
final class ModifierManager: ObservableObject {
    @AppStorage("bindEnabled") private var bindEnabledStored = true
    @AppStorage("bindControl") var bindControl = true {
        didSet { updateShortcuts() }
    }
    @AppStorage("bindOption") var bindOption = true {
        didSet { updateShortcuts() }
    }
    @AppStorage("bindCommand") var bindCommand = false {
        didSet { updateShortcuts() }
    }
    @AppStorage("bindShift") var bindShift = true {
        didSet { updateShortcuts() }
    }
    
    @AppStorage("activateEnabled") private var activateEnabledStored = true
    @AppStorage("activateControl") var activateControl = true {
        didSet { updateShortcuts() }
    }
    @AppStorage("activateOption") var activateOption = false {
        didSet { updateShortcuts() }
    }
    @AppStorage("activateCommand") var activateCommand = false {
        didSet { updateShortcuts() }
    }
    @AppStorage("activateShift") var activateShift = false {
        didSet { updateShortcuts() }
    }
    
    @AppStorage("profileEnabled") private var profileEnabledStored = true
    @AppStorage("profileControl") var profileControl = true {
        didSet { updateShortcuts() }
    }
    @AppStorage("profileOption") var profileOption = true {
        didSet { updateShortcuts() }
    }
    @AppStorage("profileCommand") var profileCommand = false {
        didSet { updateShortcuts() }
    }
    @AppStorage("profileShift") var profileShift = false {
        didSet { updateShortcuts() }
    }

    var bindEnabled: Bool { !bindModifiers.isEmpty }
    var activateEnabled: Bool { !activateModifiers.isEmpty }
    var profileEnabled: Bool { !profileModifiers.isEmpty }

    
    init() {
        // Initialize shortcuts with saved modifiers on first launch
        updateShortcuts()
    }

    /// Re-registers every shortcut, e.g. after the other-apps switcher is turned on or off.
    func refreshShortcuts() {
        updateShortcuts()
    }
    
    var bindModifiers: NSEvent.ModifierFlags {
        var modifiers: NSEvent.ModifierFlags = []
        if bindControl { modifiers.insert(.control) }
        if bindOption { modifiers.insert(.option) }
        if bindCommand { modifiers.insert(.command) }
        if bindShift { modifiers.insert(.shift) }
        return modifiers
    }
    
    var activateModifiers: NSEvent.ModifierFlags {
        var modifiers: NSEvent.ModifierFlags = []
        if activateControl { modifiers.insert(.control) }
        if activateOption { modifiers.insert(.option) }
        if activateCommand { modifiers.insert(.command) }
        if activateShift { modifiers.insert(.shift) }
        return modifiers
    }
    
    /// Saving a layout: the activate modifiers plus ⇧ (⌥⇧ + number), or plus ⌘ should
    /// that collide with the bind or profile shortcut.
    var layoutModifiers: NSEvent.ModifierFlags {
        var modifiers = activateModifiers
        guard !modifiers.isEmpty else { return [] }
        modifiers.insert(.shift)
        if modifiers == bindModifiers || modifiers == profileModifiers || modifiers == activateModifiers {
            modifiers = activateModifiers.union(.command)
        }
        return modifiers
    }

    var profileModifiers: NSEvent.ModifierFlags {
        var modifiers: NSEvent.ModifierFlags = []
        if profileControl { modifiers.insert(.control) }
        if profileOption { modifiers.insert(.option) }
        if profileCommand { modifiers.insert(.command) }
        if profileShift { modifiers.insert(.shift) }
        return modifiers
    }
    
    var activateEventModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if activateControl { modifiers.insert(.control) }
        if activateOption { modifiers.insert(.option) }
        if activateCommand { modifiers.insert(.command) }
        if activateShift { modifiers.insert(.shift) }
        return modifiers
    }
    
    var profileEventModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if profileControl { modifiers.insert(.control) }
        if profileOption { modifiers.insert(.option) }
        if profileCommand { modifiers.insert(.command) }
        if profileShift { modifiers.insert(.shift) }
        return modifiers
    }
    
    /// "⌥" or "⌃ ⇧": the keys held to open the switcher.
    var activateModifierSymbols: String {
        var symbols: [String] = []
        if activateControl { symbols.append("⌃") }
        if activateOption  { symbols.append("⌥") }
        if activateShift   { symbols.append("⇧") }
        if activateCommand { symbols.append("⌘") }
        return symbols.joined(separator: " ")
    }

    var profileModifierSymbols: String {
        var symbols = ""
        if profileControl  { symbols += "⌃ " }
        if profileOption   { symbols += "⌥ " }
        if profileShift    { symbols += "⇧ " }
        if profileCommand  { symbols += "⌘ " }
        return symbols
    }

    func resetToDefaults() {
        activateControl = true
        activateOption = false
        activateShift = false
        activateCommand = false

        profileControl = true
        profileOption = true
        profileShift = false
        profileCommand = false

        bindControl = true
        bindOption = true
        bindShift = true
        bindCommand = false
    }
    
    private func updateShortcuts() {
        let bindMods = bindModifiers
        let activateMods = activateModifiers
        let profileMods = profileModifiers
        let bindIsEnabled = !bindMods.isEmpty
        let activateIsEnabled = !activateMods.isEmpty
        let profileIsEnabled = !profileMods.isEmpty

        bindEnabledStored = bindIsEnabled
        activateEnabledStored = activateIsEnabled
        profileEnabledStored = profileIsEnabled

        // ⌥ + ` (the activate modifiers + the key left of 1): apps without a number.
        KeyboardShortcuts.setShortcut(
            activateIsEnabled && OtherApps.isEnabled ? .init(.backtick, modifiers: activateMods) : nil,
            for: .activateOtherApps
        )

        for number in 0...9 {
            setNumberShortcut(number, enabled: bindIsEnabled, modifiers: bindMods,
                              mainName: .bindShortcuts[number], keypadName: .bindKeypadShortcuts[number])

            setNumberShortcut(number, enabled: activateIsEnabled, modifiers: activateMods,
                              mainName: .activateShortcuts[number], keypadName: .activateKeypadShortcuts[number])

            setNumberShortcut(number, enabled: profileIsEnabled, modifiers: profileMods,
                              mainName: .profileShortcuts[number], keypadName: .profileKeypadShortcuts[number])

            setNumberShortcut(number, enabled: activateIsEnabled, modifiers: layoutModifiers,
                              mainName: .saveLayoutShortcuts[number], keypadName: .saveLayoutKeypadShortcuts[number])
        }

        // The save keys + . (⌥⌘.): save the screen's layout to a letter you press next. Not `: ⌘ ` belongs to macOS window cycling and the shortcut arrived only now and then.
        KeyboardShortcuts.setShortcut(
            activateIsEnabled ? .init(.period, modifiers: layoutModifiers) : nil,
            for: .saveLayoutToKey
        )
        NotificationCenter.default.post(name: .reefShortcutsChanged, object: nil)
    }

    /// Registers a number shortcut on both the main-row key and its numeric-keypad
    /// equivalent so the shortcut fires regardless of which key the user presses.
    private func setNumberShortcut(
        _ number: Int,
        enabled: Bool,
        modifiers: NSEvent.ModifierFlags,
        mainName: KeyboardShortcuts.Name,
        keypadName: KeyboardShortcuts.Name
    ) {
        KeyboardShortcuts.setShortcut(
            enabled ? .init(numberKeys[number], modifiers: modifiers) : nil,
            for: mainName
        )
        KeyboardShortcuts.setShortcut(
            enabled ? .init(keypadKeys[number], modifiers: modifiers) : nil,
            for: keypadName
        )
    }
}
