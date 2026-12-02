//
//  ShortcutController.swift
//  Reef
//
//  Created by Xander Gouws on 12-09-2025.
//

import KeyboardShortcuts
import Cocoa
import Combine

/// a…z with their keys, for layouts saved under a letter.
let letterKeys: [(letter: String, key: KeyboardShortcuts.Key)] = [
    ("a", .a), ("b", .b), ("c", .c), ("d", .d), ("e", .e), ("f", .f), ("g", .g), ("h", .h), ("i", .i),
    ("j", .j), ("k", .k), ("l", .l), ("m", .m), ("n", .n), ("o", .o), ("p", .p), ("q", .q), ("r", .r),
    ("s", .s), ("t", .t), ("u", .u), ("v", .v), ("w", .w), ("x", .x), ("y", .y), ("z", .z),
]

extension Notification.Name {
    /// The modifier settings changed and the shortcuts were registered again.
    static let reefShortcutsChanged = Notification.Name("ReefShortcutsChanged")
}

let numberKeys: [KeyboardShortcuts.Key] = [
    .zero, .one, .two, .three, .four,
    .five, .six, .seven, .eight, .nine
]

// Numeric-keypad equivalents of `numberKeys`. Numpad keys have distinct virtual
// key codes from the main row (e.g. kVK_ANSI_Keypad0 != kVK_ANSI_0), so they
// must be registered as separate global hotkeys to also fire from the numpad.
let keypadKeys: [KeyboardShortcuts.Key] = [
    .keypad0, .keypad1, .keypad2, .keypad3, .keypad4,
    .keypad5, .keypad6, .keypad7, .keypad8, .keypad9
]

extension KeyboardShortcuts.Name {
    static let bindShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("bind\(number)")
    }
    
    static let activateShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("activate\(number)")
    }
    
    static let profileShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("profile\(number)")
    }

    /// Switcher for apps without a number: the activate modifiers + `.
    static let activateOtherApps = Self("activateOtherApps")

    /// Save the windows sharing the screen to a number: the activate modifiers + ⇧.
    static let saveLayoutShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("saveLayout\(number)")
    }
    static let saveLayoutKeypadShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("saveLayoutKeypad\(number)")
    }

    /// The save-layout keys + . (⌥⌘.): asks which letter (or number) to save the layout to.
    static let saveLayoutToKey = Self("saveLayoutToKey")

    /// Activate modifiers + a letter, registered only for letters holding a layout.
    static let letterLayoutShortcuts: [KeyboardShortcuts.Name] = letterKeys.map { Self("letterLayout_\($0.letter)") }

    // Numeric-keypad counterparts registered alongside the main-row shortcuts.
    static let bindKeypadShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("bindKeypad\(number)")
    }

    static let activateKeypadShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("activateKeypad\(number)")
    }

    static let profileKeypadShortcuts: [KeyboardShortcuts.Name] = (0...9).map { number in
        Self("profileKeypad\(number)")
    }
}

@MainActor
final class ShortcutController {
    private let cycleController: CyclePanelController
    private let profileManager: ProfileManager
    private var letterLayoutWatch: AnyCancellable?
    private var shortcutsChangedObserver: NSObjectProtocol?
    
    init(_ cycleController: CyclePanelController, _ profileManager: ProfileManager) {
        self.cycleController = cycleController
        self.profileManager = profileManager
        cycleController.profileManager = profileManager
        
        setupShortcuts()
        #if REEF_DEBUG
        NotificationCenter.default.addObserver(forName: .reefDebugPress, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                switch note.object {
                case let number as Int: self?.handleActivate(number: number)
                case "otherapps" as String: self?.handleOtherApps()
                case "release" as String: self?.cycleController.activateSelectedWindow()
                case let bind as String where bind.hasPrefix("bind"):
                    if let number = Int(bind.dropFirst(4)) { self?.handleBind(number: number) }
                default: break
                }
            }
        }
        #endif
    }
    
    private func setupShortcuts() {
        KeyboardShortcuts.onKeyDown(for: .activateOtherApps) {
            self.handleOtherApps()
        }

        // On press, not release: the prompt takes the keyboard, and the release of ` can
        // then go to it instead, leaving the shortcut waiting for a release that never comes.
        KeyboardShortcuts.onKeyDown(for: .saveLayoutToKey) {
            self.handleSaveLayoutToKey()
        }
        for (index, entry) in letterKeys.enumerated() {
            KeyboardShortcuts.onKeyDown(for: .letterLayoutShortcuts[index]) {
                self.handleLetterLayout(entry.letter)
            }
        }
        // ⌥ + a letter only belongs to Reef while that letter holds a layout.
        letterLayoutWatch = profileManager.$profiles.combineLatest(profileManager.$currentProfileID)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateLetterShortcuts() }
        shortcutsChangedObserver = NotificationCenter.default.addObserver(
            forName: .reefShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLetterShortcuts() }
        }

        for number in 0...9 {
            // Register both the main-row and numeric-keypad shortcut for each
            // number so either physical key triggers the same action.
            for name in [KeyboardShortcuts.Name.bindShortcuts[number], .bindKeypadShortcuts[number]] {
                KeyboardShortcuts.onKeyUp(for: name) {
                    self.handleBind(number: number)
                }
            }

            for name in [KeyboardShortcuts.Name.activateShortcuts[number], .activateKeypadShortcuts[number]] {
                KeyboardShortcuts.onKeyDown(for: name) {
                    self.handleActivate(number: number)
                }
            }

            for name in [KeyboardShortcuts.Name.saveLayoutShortcuts[number], .saveLayoutKeypadShortcuts[number]] {
                KeyboardShortcuts.onKeyUp(for: name) {
                    self.handleSaveLayout(number: number)
                }
            }

            for name in [KeyboardShortcuts.Name.profileShortcuts[number], .profileKeypadShortcuts[number]] {
                KeyboardShortcuts.onKeyDown(for: name) {
                    self.handleProfile(number: number)
                }
            }
        }
    }
    
    private func handleOtherApps() {
        ActivityLog.log("key ` pressed (panel \(cycleController.panel.isVisible ? "up" : "down"), front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        if cycleController.isActive, cycleController.isShowingOtherApps {
            cycleController.cycleNext()
        } else {
            cycleController.showOtherApps()
        }
    }

    private func handleBind(number: Int) {
        // In the other-apps switcher the bind shortcut binds the selected app (replacing any).
        if cycleController.panel.isVisible, cycleController.isShowingOtherApps {
            cycleController.bindSelectedApp(to: number, replacing: true)
            return
        }

        guard let application = Application.getFrontApplication() else {
            NSSound.beep()
            return
        }

        guard let bundleIdentifier = application.bundleIdentifier else {
            NSSound.beep()
            return
        }

        // Pressing the bind shortcut again on the number the app already has removes it.
        if profileManager.bundleIdentifier(for: number) == bundleIdentifier {
            profileManager.unbind(slot: number)
            NSSound(named: "Pop")?.play()
            BindToast.show(appTitle: application.title, bundleIdentifier: bundleIdentifier,
                           number: number, keys: activateKeys, kind: .unbound)
            print("Unbound \(application.title) from \(number)")
            return
        }

        let replaced = profileManager.application(for: number)?.title
        let movedFrom = profileManager.currentProfile?.slot(for: bundleIdentifier)
        profileManager.bind(bundleIdentifier: bundleIdentifier, to: number)
        NSSound(named: "Tink")?.play()
        BindToast.show(appTitle: application.title, bundleIdentifier: bundleIdentifier,
                       number: number, keys: activateKeys,
                       kind: .bound(replaced: replaced, movedFrom: movedFrom))

        print("Bound \(application.title) to \(number)")
    }
    
    /// ⌥⇧ + number: saves the windows sharing the screen you're on as a layout on that
    /// number (replacing the app or layout there). ⌥ + number then puts them back.
    private func handleSaveLayout(number: Int) {
        ActivityLog.log("save layout \(number) pressed")
        guard let layout = WindowLayouts.capture() else {
            NSSound.beep()
            return
        }
        // Pressing it again with the windows still as saved removes the layout, the way
        // the bind shortcut removes an app's number.
        if let saved = profileManager.layout(for: number), saved.matches(layout) {
            profileManager.setLayout(nil, slot: number)
            NSSound(named: "Pop")?.play()
            BindToast.show(appTitle: saved.name, bundleIdentifier: saved.slots[0].bundleIdentifier,
                           number: number, keys: activateKeys, kind: .unbound)
            ActivityLog.log("removed layout \(number): \(saved.name)")
            return
        }
        let replaced = profileManager.application(for: number)?.title
            ?? profileManager.layout(for: number)?.name
        profileManager.setLayout(layout, slot: number)
        NSSound(named: "Tink")?.play()
        BindToast.show(appTitle: layout.name, bundleIdentifier: layout.slots[0].bundleIdentifier,
                       number: number, keys: activateKeys,
                       kind: .bound(replaced: replaced, movedFrom: nil))
        ActivityLog.log("saved layout to \(number): \(layout.name)")
    }

    /// Registers activate modifiers + letter for the letters holding a layout, and
    /// releases the rest so those keys type as usual.
    private func updateLetterShortcuts() {
        let modifiers = AppDelegate.modifierManager?.activateModifiers ?? .option
        let saved = Set(profileManager.currentProfile?.letterLayoutKeys ?? [])
        for (index, entry) in letterKeys.enumerated() {
            let shortcut: KeyboardShortcuts.Shortcut? = saved.contains(entry.letter) && !modifiers.isEmpty
                ? .init(entry.key, modifiers: modifiers) : nil
            if KeyboardShortcuts.getShortcut(for: .letterLayoutShortcuts[index]) != shortcut {
                KeyboardShortcuts.setShortcut(shortcut, for: .letterLayoutShortcuts[index])
            }
        }
    }

    private func handleLetterLayout(_ letter: String) {
        ActivityLog.log("key \(letter.uppercased()) pressed (layout)")
        guard let layout = profileManager.layout(forKey: letter) else { return }
        cycleController.dismiss()
        WindowLayouts.apply(layout, key: letter)
    }

    /// The save keys + . (⌥⌘.): records what's on screen now, then asks where to put it. A
    /// letter or number takes it; the same key again with the windows unchanged removes it.
    private func handleSaveLayoutToKey() {
        ActivityLog.log("save layout to a key pressed")
        guard let layout = WindowLayouts.capture() else {
            NSSound.beep()
            return
        }
        SaveLayoutPrompt.show(layoutName: layout.name) { [weak self] key in
            guard let self, let key else { return }
            let label = key.uppercased()
            if let saved = self.profileManager.layout(forKey: key), saved.matches(layout) {
                self.profileManager.setLayout(nil, key: key)
                NSSound(named: "Pop")?.play()
                BindToast.show(appTitle: saved.name, bundleIdentifier: saved.slots[0].bundleIdentifier,
                               key: label, keys: self.activateKeys, kind: .unbound)
                ActivityLog.log("removed layout \(label): \(saved.name)")
                return
            }
            let replaced = Int(key).flatMap { self.profileManager.application(for: $0)?.title }
                ?? self.profileManager.layout(forKey: key)?.name
            self.profileManager.setLayout(layout, key: key)
            NSSound(named: "Tink")?.play()
            BindToast.show(appTitle: layout.name, bundleIdentifier: layout.slots[0].bundleIdentifier,
                           key: label, keys: self.activateKeys, kind: .bound(replaced: replaced, movedFrom: nil))
            ActivityLog.log("saved layout to \(label): \(layout.name)")
        }
    }

    /// "⌥" — the keys you hold to jump to a number, for the bind note.
    private var activateKeys: String {
        AppDelegate.modifierManager?.activateModifierSymbols ?? "⌥"
    }

    private func handleActivate(number: Int) {
        ActivityLog.log("key \(number) pressed (panel \(cycleController.panel.isVisible ? "up" : "down"), front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        // In the other-apps switcher, a free number gives the selected app that number.
        if cycleController.panel.isVisible, cycleController.isShowingOtherApps,
           cycleController.bindSelectedApp(to: number, replacing: false) {
            return
        }

        // A number holding a layout puts its windows back in place instead.
        if let layout = profileManager.layout(for: number) {
            cycleController.dismiss()
            WindowLayouts.apply(layout, number: number)
            return
        }

        guard let binding = profileManager.application(for: number) else {
            NSSound.beep()
            return
        }
        ActiveLayout.shared.clear()
        
        // If panel is already visible (or about to be), cycle if same app; otherwise switch to the newly requested app.
        if cycleController.isActive {
            if cycleController.isShowingSwitcher(for: binding) {
                cycleController.cycleNext()
            } else {
                cycleController.showSwitcher(for: binding, number: number)
            }
            
            return
        }

        // Already in this app: the switcher opens at once, still on the window you're in
        // (the original Reef started on its second window).
        let alreadyInApp = Application.getFrontApplication()?.title == binding.title
        cycleController.showSwitcher(for: binding, number: number, alreadyInApp: alreadyInApp)
    }
    
    func handleProfile(number: Int) {
        guard let profileID = profileManager.profileID(forNumber: number) else {
            NSSound.beep()
            return
        }
        
        profileManager.switchProfile(id: profileID)
    }
}
