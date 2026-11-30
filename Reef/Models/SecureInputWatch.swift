//
//  SecureInputWatch.swift
//  Reef
//
//  macOS "Secure Input" hides every keystroke from other apps, Reef's shortcuts included.
//  Apps turn it on while you type a password, which is fine, but one that turns it on
//  and never off (an invisible headless Chrome left behind by a script, a password field
//  in a window that closed) leaves every shortcut dead with no sign of why.
//
//  Reef watches for it. While the app in front holds it (you're typing a password) nothing
//  happens. When an app in the background has held it for a while, the menu bar icon gets
//  a warning, the menu names the app (with a way to quit it), and one notification says so.
//

import AppKit
import UserNotifications

@MainActor
final class SecureInputWatch: ObservableObject {
    static let shared = SecureInputWatch()

    /// The app keeping Secure Input on from the background, once it has done so for a while.
    struct Holder: Equatable {
        let pid: pid_t
        let name: String
    }
    @Published private(set) var stuck: Holder?

    private var timer: Timer?
    private var heldSince: (pid: pid_t, since: Date)?
    private var notified: Set<pid_t> = []
    /// A password field in front can keep it on for a moment; only a lasting hold counts.
    private let grace: TimeInterval = 10

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { SecureInputWatch.shared.check() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Quits the app holding Secure Input (asks it to, as Quit in the Dock would).
    func quitHolder() {
        guard let stuck else { return }
        ActivityLog.log("quitting \(stuck.name) (pid \(stuck.pid)) to release Secure Input")
        if let app = NSRunningApplication(processIdentifier: stuck.pid), app.terminate() { return }
        kill(stuck.pid, SIGTERM)
    }

    private func check() {
        guard let pid = Self.holderPID(),
              pid != NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            if let stuck { ActivityLog.log("Secure Input released by \(stuck.name)") }
            heldSince = nil
            stuck = nil
            return
        }
        if heldSince?.pid != pid { heldSince = (pid, Date()) }
        guard let since = heldSince?.since, Date().timeIntervalSince(since) >= grace, stuck?.pid != pid else { return }

        let holder = Holder(pid: pid, name: Self.name(of: pid))
        stuck = holder
        ActivityLog.log("Secure Input held by \(holder.name) (pid \(pid)) from the background; shortcuts are blocked")
        if notified.insert(pid).inserted { Self.notify(holder) }
    }

    #if REEF_DEBUG
    /// `reefctl "secureinput <pid>"` pretends that process holds Secure Input (0 stops).
    static var pretendHolder: pid_t?
    #endif

    /// The process with Secure Input on, from the login session's own record of it.
    private static func holderPID() -> pid_t? {
        #if REEF_DEBUG
        if let pretendHolder { return pretendHolder }
        #endif
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? Int, pid > 0 else { return nil }
        return pid_t(pid)
    }

    /// "Google Chrome", plus "(no window on screen)" when it shows none, the way a
    /// headless browser left running by a script looks.
    private static func name(of pid: pid_t) -> String {
        var name = NSRunningApplication(processIdentifier: pid)?.localizedName
        if name == nil {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
                let path = String(cString: buffer)
                name = path.components(separatedBy: ".app/").first.map { ($0 as NSString).lastPathComponent }
                    ?? (path as NSString).lastPathComponent
            }
        }
        let windows = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && ($0[kCGWindowLayer as String] as? Int) == 0
                && ($0[kCGWindowIsOnscreen as String] as? Bool) == true }
        return (name ?? "pid \(pid)") + (windows ? "" : " (no window on screen)")
    }

    private static func notify(_ holder: Holder) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Keyboard shortcuts are blocked"
            content.body = "\(holder.name) has Secure Input on, which hides keystrokes from every other app. Quit it from Reef's menu to get your shortcuts back."
            center.add(UNNotificationRequest(identifier: "secure-input-\(holder.pid)", content: content, trigger: nil))
        }
    }
}
