//
//  WindowDetails.swift
//  Reef
//
//  Works out a short second line for a window in the switcher: the website a
//  browser window shows, the folder a Finder window shows, the file a document
//  window has open, or where the window is.
//

import AppKit
import ApplicationServices


/// What the switcher shows under a window's title.
struct WindowDetail: Equatable {
    /// "claude.ai", "~/Desktop/desk", "~/Documents" — or nil when the app reports nothing.
    var location: String?
    /// "Built-in Display", "Minimized" — only filled in when it helps tell windows apart.
    var placement: String?
    /// A fuller title than the window's own, when the app shows one elsewhere (Dia's address bar).
    var pageTitle: String?

    var text: String? {
        let parts = [location, placement].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}


/// Reads window details through the Accessibility API. Every call is cheap except
/// the browser lookup, which walks a small part of the window's element tree.
enum WindowDetails {
    /// Apps whose windows show web pages. Their detail is the website.
    static let browserBundleIDs: Set<String> = [
        "company.thebrowser.dia",
        "company.thebrowser.Browser",       // Arc
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "org.chromium.Chromium",
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox",
        "app.zen-browser.zen",
    ]

    /// Raw facts about one window, gathered off the main thread.
    struct Facts: Sendable {
        var url: URL?
        /// The full page title, when the browser shows one beside the address (Dia does).
        var pageTitle: String?
        var documentURL: URL?
        var frame: CGRect?
        var isMinimized = false
    }

    /// Collects the facts for each window element. Safe to call off the main thread.
    nonisolated static func facts(for elements: [AXUIElement], bundleIdentifier: String?) -> [Facts] {
        let isBrowser = bundleIdentifier.map(browserBundleIDs.contains) ?? false
        let isFinder = bundleIdentifier == "com.apple.finder"

        return elements.map { element in
            // Keep a stuck app from stalling the switcher.
            AXUIElementSetMessagingTimeout(element, 0.25)

            var facts = Facts()
            facts.isMinimized = (element.value(kAXMinimizedAttribute) as? Bool) ?? false
            facts.frame = element.frame

            if let document = element.value(kAXDocumentAttribute) as? String,
               let url = URL(string: document) {
                facts.documentURL = url
            }

            if isBrowser {
                if let page = webPage(in: element) {
                    facts.url = page.url
                    facts.pageTitle = page.title
                }
            } else if isFinder, facts.documentURL == nil {
                facts.documentURL = finderFolder(of: element)
            }

            return facts
        }
    }

    /// Turns the facts for all of an app's windows into one detail line per window.
    @MainActor
    static func details(for facts: [Facts], bundleIdentifier: String?) -> [WindowDetail] {
        let isFinder = bundleIdentifier == "com.apple.finder"
        let screens = NSScreen.screens

        // Only name the screen when this app's windows are spread over more than one.
        let screenNames = facts.map { screenName(for: $0.frame, among: screens) }
        let distinctScreens = Set(facts.indices.filter { !facts[$0].isMinimized }.compactMap { screenNames[$0] })
        let namesScreens = distinctScreens.count > 1

        return facts.indices.map { index in
            let facts = facts[index]
            var detail = WindowDetail()

            detail.pageTitle = facts.pageTitle

            if let url = facts.url {
                detail.location = shortWebAddress(url)
            } else if let documentURL = facts.documentURL {
                if documentURL.isFileURL {
                    // Finder: the folder itself. Documents: the folder the file is in.
                    let path = isFinder ? documentURL.path : documentURL.deletingLastPathComponent().path
                    detail.location = abbreviated(path)
                } else {
                    detail.location = shortWebAddress(documentURL)
                }
            }

            if facts.isMinimized {
                detail.placement = "Minimized"
            } else if namesScreens {
                detail.placement = screenNames[index]
            }

            return detail
        }
    }

    // MARK: - Browsers

    /// The address (and, if shown, the title) of the page a browser window shows.
    nonisolated static func webPage(in window: AXUIElement) -> (url: URL, title: String?)? {
        // Some browsers put it on the window itself.
        if let url = urlValue(window.value(kAXURLAttribute)) {
            return (url, nil)
        }

        // Otherwise the first web area's URL, or the address bar's text. Dia's address
        // bar is a text area reading "claude.ai / Claude Code": the site, then the page title.
        var addressBar: (url: URL, title: String?)?
        let webArea = firstElement(in: window, maxVisited: 600) { element in
            let role = element.value(kAXRoleAttribute) as? String
            if role == "AXWebArea" {
                return urlValue(element.value(kAXURLAttribute)) != nil
            }
            if addressBar == nil,
               role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole,
               let value = element.value(kAXValueAttribute) as? String {
                addressBar = parseAddressBar(value)
            }
            return false
        }

        if let webArea, let url = urlValue(webArea.value(kAXURLAttribute)) {
            let title = (webArea.value(kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (url, title ?? addressBar?.title)
        }

        return addressBar
    }

    /// "claude.ai / Claude Code", "github.com/x/y" or "https://…" → address and optional title.
    nonisolated static func parseAddressBar(_ text: String) -> (url: URL, title: String?)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var address = text
        var title: String?
        if let separator = text.range(of: " / ") {
            address = String(text[..<separator.lowerBound])
            let rest = text[separator.upperBound...].trimmingCharacters(in: .whitespaces)
            title = rest.isEmpty ? nil : rest
        }
        guard looksLikeWebAddress(address),
              let url = URL(string: address.contains("://") ? address : "https://" + address)
        else { return nil }
        return (url, title)
    }

    private nonisolated static func looksLikeWebAddress(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains(" ") else { return false }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return true }
        // "github.com/…": a dot in the part before the first slash.
        let host = text.split(separator: "/").first ?? ""
        return host.contains(".") && !host.hasSuffix(".")
    }

    static func shortWebAddress(_ url: URL) -> String {
        if url.isFileURL { return abbreviated(url.path) }
        guard var host = url.host(percentEncoded: false), !host.isEmpty else {
            return url.absoluteString
        }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    // MARK: - Finder

    /// The folder a Finder window shows. Finder does not report it on the window, but
    /// the path bar (when shown) and every file in the window carry file URLs.
    nonisolated static func finderFolder(of window: AXUIElement) -> URL? {
        let title = window.value(kAXTitleAttribute) as? String

        // 1. The path bar: "Macintosh HD › Users › … › desk" (plus the selected file, if any).
        if let pathBar = firstElement(in: window, maxVisited: 400, where: { element in
            (element.value(kAXRoleAttribute) as? String) == kAXListRole
                && (element.value(kAXDescriptionAttribute) as? String) == "path"
        }) {
            let urls = ((pathBar.value(kAXChildrenAttribute) as? [AXUIElement]) ?? [])
                .compactMap { fileURL($0.value(kAXURLAttribute)) }
            // The deepest folder named like the window; else the last folder in the bar.
            if let match = urls.last(where: { $0.lastPathComponent == title && $0.hasDirectoryPath }) {
                return match
            }
            if let lastFolder = urls.last(where: { $0.hasDirectoryPath }) {
                return lastFolder
            }
        }

        // 2. Any file in the window: its folder is the window's folder.
        var folder: URL?
        _ = firstElement(in: window, maxVisited: 400) { element in
            guard let url = fileURL(element.value(kAXURLAttribute)) else { return false }
            let parent = url.deletingLastPathComponent()
            if title == nil || parent.lastPathComponent == title {
                folder = parent
                return true
            }
            return false
        }
        return folder
    }

    /// Resolves Finder's file reference URLs (file:///.file/id=…) to normal paths.
    private nonisolated static func fileURL(_ value: AnyObject?) -> URL? {
        guard let url = urlValue(value), url.isFileURL else { return nil }
        return (url as NSURL).filePathURL ?? url
    }

    // MARK: - Placement

    @MainActor
    static func screenName(for frame: CGRect?, among screens: [NSScreen]) -> String? {
        guard let frame, let primary = screens.first else { return nil }
        // AX frames are top-left based; NSScreen frames are bottom-left based.
        let flipped = CGRect(
            x: frame.minX,
            y: primary.frame.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        )
        let best = screens.max { a, b in
            a.frame.intersection(flipped).area < b.frame.intersection(flipped).area
        }
        guard let best, best.frame.intersection(flipped).area > 0 else { return nil }
        return best.localizedName
    }

    // MARK: - Helpers

    static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private nonisolated static func urlValue(_ value: AnyObject?) -> URL? {
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }

    /// Breadth-first search, visiting at most `maxVisited` elements.
    nonisolated static func firstElement(
        in root: AXUIElement,
        maxVisited: Int,
        where matches: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        var queue: [AXUIElement] = [root]
        var head = 0
        while head < queue.count, head < maxVisited {
            let element = queue[head]
            head += 1
            if element != root, matches(element) { return element }
            if let children = element.value(kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }
}


extension AXUIElement {
    /// Raw attribute value, or nil.
    nonisolated func value(_ attribute: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    /// The element's frame in screen coordinates (top-left origin), if it reports one.
    nonisolated var frame: CGRect? {
        guard let positionValue = value(kAXPositionAttribute),
              let sizeValue = value(kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }

        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}


private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}


#if REEF_DEBUG
/// Debug only: `reefctl dump` writes what each app reports about its windows to
/// ~/Library/Logs/Reef/windows.txt, so the details can be checked without the UI.
extension Notification.Name {
    static let reefDebugPress = Notification.Name("reefDebugPress")
}

enum WindowDetailsDebug {
    static let notificationName = Notification.Name("io.github.iamsumanp.reef.debug")

    @MainActor
    static func install() {
        DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { notification in
            let command = notification.object as? String ?? ""
            Task { @MainActor in run(command) }
        }
    }

    @MainActor
    private static func run(_ command: String) {
        if command == "others" {
            let bound = Set((AppDelegate.profileManager.currentProfile?.bindings ?? []).compactMap { $0 })
            let started = CFAbsoluteTimeGetCurrent()
            let result = OtherApps.collect(excludingBundleIdentifiers: bound)
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            var out = "bound: \(bound.sorted())\ncollect took \(ms) ms\n\nwindows (front first):\n"
            for window in result.windows {
                out += "  [\(window.id)] \(window.application.title): \(window.title)\(window.offscreenPlacement.map { "  (\($0.label ?? "this desktop, AX silent"))" } ?? "")\n"
            }
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Reef")
            try? out.write(to: dir.appendingPathComponent("others.txt"), atomically: true, encoding: .utf8)
            return
        }
        if command.hasPrefix("remember ") {
            // Note the app's focused window as if the user had just left it, then list
            // its windows in the order a tap would use.
            let bundleID = String(command.dropFirst(9))
            guard let app = Application(bundleIdentifier: bundleID), let pid = app.pid else { return }
            LastUsedWindows.record(pid: pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                ActivityLog.log("remember \(app.title): last used \(LastUsedWindows.window(for: pid).map { "\($0)" } ?? "none")")
                for window in app.getWindows() {
                    ActivityLog.log("    [\(window.id)] \(window.title)  \(window.offscreenPlacement.map { "\($0)" } ?? "via AX")")
                }
            }
            return
        }
        if command.hasPrefix("probe ") {
            // One app by bundle id, bound or not.
            let bundleID = String(command.dropFirst(6))
            guard let app = Application(bundleIdentifier: bundleID), app.pid != nil else { return }
            let started = CFAbsoluteTimeGetCurrent()
            let windows = app.getWindows()
            ActivityLog.log("probe \(app.title): \(windows.count) windows, \(ActivityLog.ms(since: started)) ms total")
            for window in windows {
                let subrole = window.element.value(kAXSubroleAttribute) as? String ?? "-"
                let role = window.element.value(kAXRoleAttribute) as? String ?? "-"
                let level = (CGWindowListCopyWindowInfo([.optionIncludingWindow], window.id) as? [[String: Any]])?.first?[kCGWindowLayer as String] as? Int ?? -1
                ActivityLog.log("    [\(window.id)] \(window.title)  \(window.offscreenPlacement.map { "\($0)" } ?? "via AX")  role=\(role) subrole=\(subrole) close=\(window.element.value(kAXCloseButtonAttribute) != nil) min=\(window.element.value(kAXMinimizeButtonAttribute) != nil) layer=\(level) frame=\(window.element.frame.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-")")
            }
            return
        }
        if command == "thumbs" {
            // Capture every ⌥ ` window's picture, as the switcher would, and log the time.
            let bound = Set((AppDelegate.profileManager.currentProfile?.bindings ?? []).compactMap { $0 })
            let ids = OtherApps.collect(excludingBundleIdentifiers: bound).windows.map(\.id)
            ActivityLog.log("thumbs for \(ids.count) windows")
            Task {
                await WindowThumbnailer.shared.captureThumbnails(
                    for: ids, fitting: CyclePanelLayout.captureSize, scale: 2) { _, _ in }
            }
            return
        }
        if command.hasPrefix("focus ") {
            // focus <window id>: bring that window forward the way an off-screen one is.
            guard let id = CGWindowID(command.dropFirst(6)),
                  let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return }
            let ok = Spaces.focus(windowID: id, pid: pid)
            ActivityLog.log("focus \(id) (pid \(pid)) → \(ok)")
            return
        }
        if command == "otherapps" || command == "release" {
            NotificationCenter.default.post(name: .reefDebugPress, object: command)
            return
        }
        if command.hasPrefix("switchto ") {
            // switchto <bundle id> [window id]: focus that window (or the one a number key
            // would pick) the same way, then log which window the app says has focus.
            let parts = command.split(separator: " ")
            guard parts.count >= 2, let app = Application(bundleIdentifier: String(parts[1])) else { return }
            let windows = app.getWindows()
            let wanted = parts.count > 2 ? CGWindowID(parts[2]) : nil
            guard let window = wanted.flatMap({ id in windows.first { $0.id == id } }) ?? windows.first else { return }
            ActivityLog.log("switchto \(app.title) [\(window.id)]")
            window.focus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let focused = app.getFocusedWindow()?.id ?? 0
                ActivityLog.log("  \(app.title) focused window now [\(focused)] \(focused == window.id ? "✓" : "✗ wanted \(window.id)")")
            }
            return
        }
        if command.hasPrefix("savelayout ") {
            // savelayout <n>: what the menu's "Save this screen's layout to ▸ n" does.
            guard let number = Int(command.dropFirst(11)), let manager = AppDelegate.profileManager else { return }
            if let layout = WindowLayouts.capture() {
                manager.setLayout(layout, slot: number)
                ActivityLog.log("saved layout to \(number): \(layout.name) \(layout.slots.map { "\($0.bundleIdentifier) \(Int($0.x * 100)),\(Int($0.y * 100)) \(Int($0.width * 100))x\(Int($0.height * 100))%" })")
            } else {
                ActivityLog.log("savelayout: nothing on screen")
            }
            return
        }
        if command.hasPrefix("fullscreen ") || command.hasPrefix("minimize ") {
            // fullscreen|minimize <bundle id>: do that to the app's front window.
            let parts = command.split(separator: " ")
            guard parts.count == 2, let app = Application(bundleIdentifier: String(parts[1])),
                  let window = app.getWindows().first(where: { !$0.isOffscreen }) else { return }
            let attribute = parts[0] == "fullscreen" ? "AXFullScreen" : kAXMinimizedAttribute
            let result = AXUIElementSetAttributeValue(window.element, attribute as CFString, kCFBooleanTrue)
            ActivityLog.log("\(parts[0]) \(app.title) [\(window.id)] → \(result.rawValue)")
            return
        }
        if command.hasPrefix("removelayout ") {
            // removelayout <number or letter>
            let key = String(command.dropFirst(13))
            AppDelegate.profileManager?.setLayout(nil, key: key)
            ActivityLog.log("removed layout \(key)")
            return
        }
        if command.hasPrefix("secureinput ") {
            let pid = pid_t(command.dropFirst(12)) ?? 0
            SecureInputWatch.pretendHolder = pid > 0 ? pid : nil
            ActivityLog.log("pretending pid \(pid) holds Secure Input")
            return
        }
        if command.hasPrefix("pointer ") {
            // pointer <fx> <fy> [click]: glide the pointer to that fraction of the open
            // switcher panel (0-1, from its top left), optionally click, then put it back.
            let parts = command.split(separator: " ")
            guard parts.count >= 3, let fx = Double(parts[1]), let fy = Double(parts[2]),
                  let panel = NSApp.windows.first(where: { $0 is CyclePanel && $0.isVisible }),
                  let screenHeight = NSScreen.screens.first?.frame.height else {
                ActivityLog.log("pointer: no panel up")
                return
            }
            let click = parts.count > 3
            let frame = panel.frame
            // Cocoa (bottom-left) to Quartz (top-left) coordinates.
            let target = CGPoint(x: frame.minX + frame.width * fx, y: screenHeight - (frame.maxY - frame.height * fy))
            let home = CGEvent(source: nil)?.location ?? target
            let source = CGEventSource(stateID: .hidSystemState)
            for step in 1...10 {
                let t = Double(step) / 10
                let point = CGPoint(x: home.x + (target.x - home.x) * t, y: home.y + (target.y - home.y) * t)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * t * 10) {
                    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
                        .post(tap: .cghidEventTap)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                ActivityLog.log("pointer at \(Int(fx * 100))%,\(Int(fy * 100))% of the panel\(click ? ", clicking" : "")")
                if click {
                    CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
                    CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    CGWarpMouseCursorPosition(home)
                }
            }
            return
        }
        if command.hasPrefix("place ") {
            // place <bundle id> <x> <y> <w> <h>: set the app's first window frame (top-left coords).
            let parts = command.split(separator: " ")
            guard parts.count == 6, let app = Application(bundleIdentifier: String(parts[1])),
                  let window = app.getWindows().first(where: { !$0.isOffscreen }),
                  let x = Double(parts[2]), let y = Double(parts[3]), let w = Double(parts[4]), let h = Double(parts[5]) else { return }
            var size = CGSize(width: w, height: h), origin = CGPoint(x: x, y: y)
            AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
            AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
            ActivityLog.log("placed \(app.title) at \(Int(x)),\(Int(y)) for a test")
            return
        }
        if command.hasPrefix("type ") {
            // type <key code>: one plain key press, no modifiers (answers the save prompt).
            guard let code = CGKeyCode(command.dropFirst(5)) else { return }
            let source = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                event?.flags = []
                event?.post(tap: .cghidEventTap)
            }
            return
        }
        if command.hasPrefix("keys ") {
            // keys <key code> <hold ms> [presses] [shift]: real ⌥ (+ ⇧) + key events, let go
            // after the hold, logging whether the panel appeared. Tests tap vs hold.
            var parts = command.split(separator: " ")
            // A trailing "shift" or "cmd" holds that key with ⌥ too.
            let extra = parts.last == "shift" ? "shift" : parts.last == "cmd" ? "cmd" : nil
            if extra != nil { parts.removeLast() }
            let shift = extra != nil
            let extraKey: CGKeyCode = extra == "cmd" ? 55 : 56
            let extraFlag: CGEventFlags = extra == "cmd" ? .maskCommand : .maskShift
            guard parts.count >= 3, let code = CGKeyCode(parts[1]), let hold = Double(parts[2]) else { return }
            let presses = parts.count > 3 ? Int(parts[3]) ?? 1 : 1
            let held: CGEventFlags = shift ? [.maskAlternate, extraFlag] : .maskAlternate
            let source = CGEventSource(stateID: .hidSystemState)
            func post(_ key: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
            post(58, true, .maskAlternate)
            if shift { post(extraKey, true, held) }
            for press in 0..<presses {
                // Further presses come as a quick double tap would, 80 ms apart.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(press)) {
                    post(code, true, held)
                    post(code, false, held)
                }
            }
            let started = CFAbsoluteTimeGetCurrent()
            var sawPanel = false
            func check() {
                if NSApp.windows.contains(where: { $0 is CyclePanel && $0.isVisible }) { sawPanel = true }
                if CFAbsoluteTimeGetCurrent() - started < hold / 1000 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: check)
                } else {
                    if shift { post(extraKey, false, .maskAlternate) }
                    post(58, false, [])
                    ActivityLog.log("keys \(code) held \(Int(hold)) ms → panel seen: \(sawPanel)")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: check)
            return
        }
        if command.hasPrefix("bind ") {
            // As if the bind shortcut for this number were pressed on the front app.
            NotificationCenter.default.post(name: .reefDebugPress, object: "bind" + command.dropFirst(5))
            return
        }
        if command.hasPrefix("press ") {
            // As if the activate shortcut for this number were pressed (and let go at once).
            NotificationCenter.default.post(name: .reefDebugPress, object: Int(command.dropFirst(6)))
            return
        }
        if command == "probe" {
            // Time the window lookup of every bound app, as a key press would.
            ActivityLog.log("probe")
            for bundleID in (AppDelegate.profileManager.currentProfile?.bindings ?? []).compactMap({ $0 }) {
                guard let app = Application(bundleIdentifier: bundleID), app.pid != nil else { continue }
                let started = CFAbsoluteTimeGetCurrent()
                let count = app.getWindows().count
                ActivityLog.log("  \(app.title): \(count) windows, \(ActivityLog.ms(since: started)) ms total")
            }
            return
        }
        if command.hasPrefix("tree ") {
            tree(bundleIdentifier: String(command.dropFirst(5)))
            return
        }
        guard command == "dump" else { return }

        var out = "AX trusted: \(AXIsProcessTrusted())  screen capture: \(CGPreflightScreenCaptureAccess())\n"
        out += "screens: \(NSScreen.screens.map(\.localizedName))\n\n"

        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        for running in apps {
            let app = Application(running)
            let windows = app.getWindows()
            guard !windows.isEmpty else { continue }

            let started = CFAbsoluteTimeGetCurrent()
            let facts = WindowDetails.facts(for: windows.map(\.element), bundleIdentifier: app.bundleIdentifier)
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            let details = WindowDetails.details(for: facts, bundleIdentifier: app.bundleIdentifier)
            let titles = CyclePanelState.displayTitles(for: windows.map(\.title))

            out += "== \(app.title) (\(app.bundleIdentifier ?? "?")) — \(windows.count) windows, \(ms) ms\n"
            for (index, window) in windows.enumerated() {
                let f = facts[index]
                out += "  [\(window.id)] \"\(window.title)\"\(window.offscreenPlacement.map { "  (\($0.label ?? "this desktop, AX silent"))" } ?? "")\n"
                out += "      shown as: \"\(titles[index])\" / \(details[index].text ?? "—")\n"
                out += "      page=\(f.pageTitle ?? "-") url=\(f.url?.absoluteString ?? "-") document=\(f.documentURL?.absoluteString ?? "-") min=\(f.isMinimized) frame=\(f.frame.map { "\($0)" } ?? "-")\n"
                let names = (window.element.attributeNames ?? []).joined(separator: ",")
                out += "      attributes: \(names)\n"
            }
            out += "\n"
        }

        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Reef")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? out.write(to: dir.appendingPathComponent("windows.txt"), atomically: true, encoding: .utf8)
    }
}

extension WindowDetailsDebug {
    /// Writes the element tree of the app's first two windows to ~/Library/Logs/Reef/tree.txt.
    @MainActor
    static func tree(bundleIdentifier: String) {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else { return }
        let app = Application(running)
        var out = ""
        var visited = 0
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard visited < 2500, depth < 40 else { return }
            visited += 1
            let role = element.value(kAXRoleAttribute) as? String ?? "?"
            let subrole = element.value(kAXSubroleAttribute) as? String
            let title = element.value(kAXTitleAttribute) as? String
            let desc = element.value(kAXDescriptionAttribute) as? String
            let value = element.value(kAXValueAttribute)
            let url = element.value(kAXURLAttribute)
            let doc = element.value(kAXDocumentAttribute)
            var line = String(repeating: "  ", count: depth) + role
            if let subrole { line += "/\(subrole)" }
            if let title, !title.isEmpty { line += " title=\"\(title.prefix(60))\"" }
            if let desc, !desc.isEmpty { line += " desc=\"\(desc.prefix(60))\"" }
            if let value = value as? String, !value.isEmpty { line += " value=\"\(value.prefix(80))\"" }
            if let url { line += " URL=\(url)" }
            if let doc { line += " DOC=\(doc)" }
            if let help = element.value(kAXHelpAttribute) as? String, !help.isEmpty { line += " HELP=\"\(help.prefix(80))\"" }
            if let ident = element.value(kAXIdentifierAttribute) as? String, !ident.isEmpty { line += " ID=\(ident.prefix(40))" }
            if let rd = element.value(kAXRoleDescriptionAttribute) as? String { line += " RD=\(rd)" }
            if let placeholder = element.value(kAXPlaceholderValueAttribute) as? String, !placeholder.isEmpty { line += " PH=\"\(placeholder.prefix(60))\"" }
            if let sel = element.value(kAXSelectedAttribute) as? Bool, sel { line += " SELECTED" }
            out += line + "\n"
            for child in (element.value(kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        for window in app.getWindows().prefix(2) {
            out += "### window \(window.id) \(window.title)\n"
            visited = 0
            walk(window.element, 0)
            out += "(visited \(visited))\n\n"
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Reef")
        try? out.write(to: dir.appendingPathComponent("tree.txt"), atomically: true, encoding: .utf8)
    }
}

private extension AXUIElement {
    var attributeNames: [String]? {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(self, &names) == .success else { return nil }
        return names as? [String]
    }
}
#endif
