//
//  ReefApp.swift
//  Reef
//
//  Created by Xander Gouws on 12-09-2025.
//

import SwiftUI
import KeyboardShortcuts
import ServiceManagement

@main
struct ReefApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var profileManager: ProfileManager
    @StateObject private var sparkleConnector = SparkleConnector()
    @AppStorage("launchOnLogin") private var launchOnLogin = true

    init() {
        let profileManager = ProfileManager()
        _profileManager = StateObject(wrappedValue: profileManager)
        AppDelegate.profileManager = profileManager
        
        // Sync launch at login state with system
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            _launchOnLogin = AppStorage(wrappedValue: status == .enabled, "launchOnLogin")
        }
    }

    var body: some Scene {
        Settings {
            PreferencesView()
                .environmentObject(profileManager)
                .environmentObject(sparkleConnector)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarView()
                .environmentObject(profileManager)
                .environmentObject(sparkleConnector)
        } label: {
            MenuBarLabel(profileManager: profileManager)
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var instance: AppDelegate!
    static var profileManager: ProfileManager!
    static private(set) var modifierManager: ModifierManager!
    
    private var cycleController: CyclePanelController!
    private var shortcutManager: ShortcutController!
    private var windowManager: PreferencesController!
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.instance = self
        AppDelegate.modifierManager = ModifierManager()
        
        cycleController = CyclePanelController(modifierManager: AppDelegate.modifierManager)
        shortcutManager = ShortcutController(cycleController, AppDelegate.profileManager)
        windowManager = PreferencesController()
        
        NSApp.setActivationPolicy(.accessory)
        LastUsedWindows.start()
        SecureInputWatch.shared.start()
        // Layouts cover the screen while they rearrange it; have that window ready.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            ScreenCover.prepare()
            // Icons of every bound app and every app in a layout, before any switch needs one.
            let profile = AppDelegate.profileManager.currentProfile
            let ids = (profile?.bindings ?? []).compactMap { $0 }
                + (profile?.layoutSlots ?? []).flatMap { profile?.layout(for: $0)?.slots.map(\.bundleIdentifier) ?? [] }
            MenuBarNumbers.prewarmIcons(for: ids)
        }

        // Window previews in the switcher need Screen Recording; ask once.
        WindowThumbnailer.requestPermissionOnFirstLaunchIfNeeded()

        #if REEF_DEBUG
        WindowDetailsDebug.install()
        #endif
        ActivityLog.startHeartbeat()
        InvisibleWindows.checkAllWindows()

        // Cap how long one app that doesn't answer can hold up a switch (the default is
        // 6 s). Windows it doesn't list in time come from the window server instead.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.profileManager.saveNow()
    }
}
