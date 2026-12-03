//
//  WindowLayout.swift
//  Reef
//
//  A number can hold a layout instead of one app: several windows side by side (Blender
//  on the left half, Claude on the right). "Save this screen's layout to ▸ N" in the menu
//  records the windows sharing the screen; ⌥ N puts them back.
//
//  Places are kept as fractions of the screen, so a layout fits whichever screen it is
//  restored on. Restoring takes each app's window out of full screen, brings it back
//  from the Dock or another desktop, sets its frame and raises it, back to front, then
//  focuses the window that was in front when the layout was saved.
//

import AppKit

struct WindowLayout: Codable, Equatable {
    struct Slot: Codable, Equatable {
        let bundleIdentifier: String
        /// The window's title when saved, to pick the same window of an app that has several.
        let title: String
        /// Position and size as fractions of the screen's usable area (top-left origin).
        let x: Double, y: Double, width: Double, height: Double
        /// It was the front window when the layout was saved.
        var focused: Bool
    }

    /// Front to back, as they were on screen.
    var slots: [Slot]
    /// The screen it was saved on (display UUID). It goes back there while that screen
    /// is connected, wherever you're working; otherwise onto the screen you're on.
    var screen: String? = nil

    /// The same apps in the same places (within 2% of the screen) on the same screen,
    /// whatever the order.
    func matches(_ other: WindowLayout) -> Bool {
        guard slots.count == other.slots.count,
              screen == nil || other.screen == nil || screen == other.screen else { return false }
        var remaining = other.slots
        for slot in slots {
            guard let index = remaining.firstIndex(where: { candidate in
                candidate.bundleIdentifier == slot.bundleIdentifier
                    && abs(candidate.x - slot.x) < 0.02 && abs(candidate.y - slot.y) < 0.02
                    && abs(candidate.width - slot.width) < 0.02 && abs(candidate.height - slot.height) < 0.02
            }) else { return false }
            remaining.remove(at: index)
        }
        return true
    }

    /// "Blender + Claude", for the menu and Preferences.
    var name: String {
        slots.map { slot in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: slot.bundleIdentifier)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
                ?? slot.bundleIdentifier
        }.joined(separator: " + ")
    }
}

/// The layout last opened with its key, so the menu bar can name it ("S | 5") while you
/// work in its windows, even in an app that also has a number of its own.
@MainActor
final class ActiveLayout: ObservableObject {
    static let shared = ActiveLayout()
    @Published private(set) var key: String?
    @Published private(set) var apps: Set<String> = []

    func set(_ key: String, _ layout: WindowLayout) {
        self.key = key
        apps = Set(layout.slots.map(\.bundleIdentifier))
    }

    /// Opening a single app by its number leaves the layout.
    func clear() {
        guard key != nil else { return }
        key = nil
        apps = []
    }
}

@MainActor
enum WindowLayouts {
    // MARK: - Saving

    /// The windows sharing the screen you're working on (the front window's, else the
    /// pointer's): on screen, at least partly unobstructed, and big enough to matter.
    /// Nil when there is none.
    static func capture() -> WindowLayout? {
        guard let screen = currentScreen() else { return nil }
        let area = quartzRect(screen.visibleFrame)
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }

        var above: [CGRect] = []
        var slots: [WindowLayout.Slot] = []
        for entry in info {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = (entry[kCGWindowBounds as String] as? NSDictionary)
                    .flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let inArea = bounds.intersection(area)
            guard !inArea.isNull else { continue }
            defer { above.append(bounds) }

            // Small windows (palettes, popovers) and ones mostly hidden behind others
            // aren't part of the arrangement.
            let size = inArea.width * inArea.height
            guard size >= area.width * area.height * 0.06, !InvisibleWindows.isInvisible(id) else { continue }
            let hidden = above.reduce(0) { total, rect in
                let overlap = rect.intersection(inArea)
                return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
            guard hidden / size < 0.5,
                  let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }

            slots.append(WindowLayout.Slot(
                bundleIdentifier: bundleIdentifier,
                title: entry[kCGWindowName as String] as? String ?? "",
                x: Double((inArea.minX - area.minX) / area.width),
                y: Double((inArea.minY - area.minY) / area.height),
                width: Double(inArea.width / area.width),
                height: Double(inArea.height / area.height),
                focused: slots.isEmpty
            ))
        }
        ActivityLog.log("layout captured: \(slots.map(\.bundleIdentifier))")
        return slots.isEmpty ? nil : WindowLayout(slots: slots, screen: displayUUID(screen))
    }

    // MARK: - Restoring

    private static var restoring = false

    /// Puts every window of the layout back in its place on the screen you're on.
    static func apply(_ layout: WindowLayout, number: Int) {
        apply(layout, key: "\(number)")
    }

    static func apply(_ layout: WindowLayout, key: String) {
        guard !restoring else { return }
        restoring = true
        ActiveLayout.shared.set(key, layout)
        Task { @MainActor in
            defer { restoring = false }
            await restore(layout, number: key.uppercased())
        }
    }

    private struct Item {
        let slot: WindowLayout.Slot
        let window: Window
        let element: AXUIElement
    }

    /// In stages, so slow steps run once for every window together: out of full screen,
    /// onto a desktop, back from the Dock, over from other desktops, then into place.
    private static func restore(_ layout: WindowLayout, number: String) async {
        let started = CFAbsoluteTimeGetCurrent()
        // The screen it was saved on, if still connected; else the one you're on.
        guard let screen = layout.screen.flatMap({ saved in NSScreen.screens.first { displayUUID($0) == saved } })
                ?? currentScreen() else { return }
        let area = quartzRect(screen.visibleFrame)
        ActivityLog.log("layout \(number): \(layout.name) on \(screen.localizedName)")

        // 1. Each slot's window: the one with the saved title, else the app's most recent.
        var used = Set<CGWindowID>()
        var items: [Item] = []
        for slot in layout.slots {
            guard let app = Application(bundleIdentifier: slot.bundleIdentifier), app.isRunning else {
                if CyclePanelState.closedAppAction == .open, let url = NSWorkspace.shared
                    .urlForApplication(withBundleIdentifier: slot.bundleIdentifier) {
                    ActivityLog.log("  \(slot.bundleIdentifier) isn't running; opening it (placed next time)")
                    NSWorkspace.shared.openApplication(at: url, configuration: .init(), completionHandler: nil)
                } else {
                    ActivityLog.log("  \(slot.bundleIdentifier) isn't running; left out")
                }
                continue
            }
            let candidates = app.getWindows().filter { $0.id != 0 && !used.contains($0.id) }
            guard let window = candidates.first(where: { !slot.title.isEmpty && $0.title == slot.title })
                    ?? candidates.first else {
                ActivityLog.log("  \(app.title) has no window; left out")
                continue
            }
            used.insert(window.id)
            guard let element = await element(for: window) else {
                ActivityLog.log("  \(app.title) [\(window.id)]: can't reach the window (app not answering?); left out")
                continue
            }
            items.append(Item(slot: slot, window: window, element: element))
        }
        guard !items.isEmpty else { NSSound.beep(); return }

        // 2. Out of full screen, all at once: the exit animation (~0.7 s) runs once.
        let fullScreen = items.filter { bool($0.element, "AXFullScreen") == true }
        if !fullScreen.isEmpty {
            ActivityLog.log("  taking \(fullScreen.map(\.window.application.title)) out of full screen")
            for item in fullScreen {
                AXUIElementSetAttributeValue(item.element, "AXFullScreen" as CFString, kCFBooleanFalse)
            }
            for _ in 0..<30 where fullScreen.contains(where: { bool($0.element, "AXFullScreen") == true }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(700))
        }

        // 3. A layout lives on a desktop. If the screen shows some other full-screen app,
        //    go to the desktop one of the layout's windows is on.
        if Spaces.visibleSpaceIsFullScreen(of: screen),
           let anchor = items.first(where: { Spaces.isOnDesktop(windowID: $0.window.id, of: screen) }) {
            ActivityLog.log("  leaving the full-screen space for the layout's desktop")
            InstantSpaceSwitch.reveal(windowID: anchor.window.id)
        }

        // 4. Back from the Dock, all together.
        let minimized = items.filter { bool($0.element, kAXMinimizedAttribute) == true }
        if !minimized.isEmpty {
            for item in minimized {
                AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            try? await Task.sleep(for: .milliseconds(450))
        }

        // 5. Over from other desktops. No app may move a window between desktops, but a
        //    window coming back from the Dock opens on the desktop on screen; so send
        //    those there and back, together.
        // A window on another screen's visible desktop just moves with its position;
        // only ones on desktops nobody is looking at need this.
        let elsewhere = items.filter { !Spaces.isOnAnyVisibleSpace(windowID: $0.window.id) }
        if !elsewhere.isEmpty {
            ActivityLog.log("  bringing \(elsewhere.map(\.window.application.title)) over from another desktop")
            for item in elsewhere {
                AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }
            for _ in 0..<15 where elsewhere.contains(where: { bool($0.element, kAXMinimizedAttribute) != true }) {
                try? await Task.sleep(for: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(150))
            for item in elsewhere {
                AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            try? await Task.sleep(for: .milliseconds(450))
        }

        // 6. Into place. Only one app can come forward at a time, so with several windows
        //    they'd appear one after another; a still picture of the screen covers the
        //    change and fades out once all are in front, so they appear together.
        let coverStarted = CFAbsoluteTimeGetCurrent()
        let cover = items.count > 1 ? ScreenCover.cover(screen) : nil
        defer { cover?.fadeOut() }
        if cover != nil {
            // One frame for the cover to reach the screen.
            try? await Task.sleep(for: .milliseconds(17))
            ActivityLog.log("  screen covered in \(ActivityLog.ms(since: coverStarted)) ms")
        }
        for item in items {
            let slot = item.slot
            let frame = CGRect(x: area.minX + slot.x * area.width, y: area.minY + slot.y * area.height,
                               width: slot.width * area.width, height: slot.height * area.height).integral
            setFrame(item.element, frame)
            ActivityLog.log("  placed \(item.window.application.title) [\(item.window.id)] at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
        }

        // 7. Forward, back to front: raising a window only orders it within its own app,
        //    so each app is brought forward with that window. The saved front window
        //    goes last and keeps the focus. Otherwise only that one shows and the others
        //    stay behind whatever app you were in.
        let focused = items.first(where: \.slot.focused) ?? items[0]
        let forwardStarted = CFAbsoluteTimeGetCurrent()
        // Each app's activation finishes on its own time; starting the next one before it
        // has would leave that window behind. So wait until it is actually in front
        // (a few ms each), never a fixed pause.
        for item in items.reversed() where item.window.id != focused.window.id {
            let itemStarted = CFAbsoluteTimeGetCurrent()
            bringForward(item)
            let sent = ActivityLog.ms(since: itemStarted)
            var polls = 0
            for _ in 0..<30 where !isFrontmost(item.window.id) {
                polls += 1
                let slept = CFAbsoluteTimeGetCurrent()
                try? await Task.sleep(for: .milliseconds(5))
                if CFAbsoluteTimeGetCurrent() - slept > 0.05 {
                    ActivityLog.log("      a 5 ms wait took \(ActivityLog.ms(since: slept)) ms")
                }
            }
            ActivityLog.log("    \(item.window.application.title): asked in \(sent) ms, in front after \(ActivityLog.ms(since: itemStarted)) ms (\(polls) checks\(isFrontmost(item.window.id) ? "" : ", never seen in front"))")
        }
        bringForward(focused)
        ActivityLog.log("  brought \(items.count) forward in \(ActivityLog.ms(since: forwardStarted)) ms")
        ActivityLog.log("layout \(number) restored in \(ActivityLog.ms(since: started)) ms")
    }

    /// The window is the topmost normal window on screen.
    private static func isFrontmost(_ id: CGWindowID) -> Bool {
        let started = CFAbsoluteTimeGetCurrent()
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        if CFAbsoluteTimeGetCurrent() - started > 0.05 {
            ActivityLog.log("      window list took \(ActivityLog.ms(since: started)) ms")
        }
        let top = info.first { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) != getpid() }
        return (top?[kCGWindowNumber as String] as? CGWindowID) == id
    }

    /// Brings the window's app forward with this window as its key one, then raises it.
    private static func bringForward(_ item: Item) {
        if let pid = item.window.application.pid {
            _ = Spaces.makeKey(windowID: item.window.id, pid: pid)
        }
        AXUIElementPerformAction(item.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(item.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    /// A window found only by the window server (full screen, another desktop) has no
    /// Accessibility element of its own yet; find it by id.
    private static func element(for window: Window) async -> AXUIElement? {
        if !window.isOffscreen { return window.element }
        guard let pid = window.application.pid else { return nil }
        let id = window.id
        return await Task.detached { Spaces.accessibilityElementSync(windowID: id, pid: pid) }.value
    }

    /// Size, position, then size again: an app can refuse a size that doesn't fit where
    /// the window still is.
    private static func setFrame(_ element: AXUIElement, _ frame: CGRect) {
        var size = frame.size
        var origin = frame.origin
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    // MARK: - Screens

    private static func screenUnderPointer() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// The screen of the window you're in, else the pointer's.
    private static func currentScreen() -> NSScreen? {
        if let id = Window.getFrontWindow()?.id, id != 0,
           let entry = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
           let bounds = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
           let screen = NSScreen.screens.first(where: { quartzRect($0.frame).contains(CGPoint(x: bounds.midX, y: bounds.midY)) }) {
            return screen
        }
        return screenUnderPointer()
    }

    /// A screen's lasting identity (it survives restarts and reconnecting the display).
    static func displayUUID(_ screen: NSScreen) -> String? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            .map { CFUUIDCreateString(nil, $0) as String }
    }

    /// AppKit's bottom-left screen coordinates to the top-left ones windows use.
    static func quartzRect(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A still picture of a screen, shown above everything while windows are rearranged
/// underneath, then faded out: the change reads as one step instead of window by window.
/// One window, made at launch and reused: showing a screen-sized picture the first time
/// costs ~0.3 s, which would otherwise land on the first layout press.
@MainActor
final class ScreenCover {
    private static var shared: ScreenCover?
    private let window: NSWindow
    private let view: NSView
    private var shownAt = 0

    /// Builds the window ahead of time and draws one frame, so the first real use is fast.
    static func prepare() {
        guard shared == nil, let screen = NSScreen.main else { return }
        let cover = ScreenCover(frame: screen.frame)
        shared = cover
        // A real screen picture, nearly transparent: the first one is what's slow.
        cover.view.layer?.contents = CGWindowListCreateImage(WindowLayouts.quartzRect(screen.frame),
                                                             .optionOnScreenOnly, kCGNullWindowID, .bestResolution)
        cover.window.alphaValue = 0.01
        cover.window.orderFrontRegardless()
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            cover.window.orderOut(nil)
            cover.view.layer?.contents = nil
        }
    }

    private init(frame: NSRect) {
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contentsGravity = .resize
        window.contentView = view
    }

    /// Covers `screen` with what it shows right now. Nil if it couldn't be pictured.
    static func cover(_ screen: NSScreen) -> ScreenCover? {
        guard let image = CGWindowListCreateImage(WindowLayouts.quartzRect(screen.frame), .optionOnScreenOnly,
                                                  kCGNullWindowID, .bestResolution) else { return nil }
        let cover = shared ?? ScreenCover(frame: screen.frame)
        shared = cover
        cover.shownAt += 1
        let showing = cover.shownAt
        cover.window.setFrame(screen.frame, display: false)
        cover.view.frame = NSRect(origin: .zero, size: screen.frame.size)
        // Straight into the layer: drawing it through an image view took ~0.3 s.
        cover.view.layer?.contents = image
        cover.window.alphaValue = 1
        cover.window.orderFrontRegardless()
        CATransaction.flush()
        // Never leave the screen frozen, whatever happens underneath.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if cover.shownAt == showing { cover.fadeOut() }
        }
        return cover
    }

    func fadeOut() {
        let showing = shownAt
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A newer cover may have started meanwhile; leave that one up.
                guard let self, self.shownAt == showing else { return }
                self.window.orderOut(nil)
                self.view.layer?.contents = nil
            }
        })
    }
}
