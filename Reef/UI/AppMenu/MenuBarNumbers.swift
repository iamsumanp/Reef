//
//  MenuBarNumbers.swift
//  Reef
//
//  The number strip in the menu bar: every number that has an app bound, in keyboard
//  order (1…9, 0), with the front app's number drawn in a filled box — like a tiling
//  window manager's workspace list, but for Reef's per-app numbers.
//

import AppKit
import Combine

/// Publishes the bundle id of the frontmost app, whichever way it got there
/// (Reef, ⌘-Tab, a click, the Dock).
@MainActor
final class FrontAppWatch: ObservableObject {
    static let shared = FrontAppWatch()

    @Published private(set) var bundleIdentifier: String?

    private var observer: NSObjectProtocol?

    private init() {
        bundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.bundleIdentifier = id
            }
        }
    }
}

enum MenuBarNumbers {
    /// Keyboard order, the way the keys sit on the number row.
    static let keyOrder = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]

    /// The numbers to show and which one (if any) belongs to the front app.
    static func slots(bindings: [String?], front: String?) -> (numbers: [Int], current: Int?) {
        let normalized = Profile.normalizedBindings(bindings)
        let numbers = keyOrder.filter { normalized[$0] != nil }
        let current = front.flatMap { id in numbers.first(where: { normalized[$0] == id }) }
        return (numbers, current)
    }

    /// One template image holding the Reef glyph and the number strip — a menu bar
    /// label only draws a single image, so both go into it. Template rendering keeps
    /// it right on light and dark menu bars; the current number is a filled box with
    /// the digit knocked out.
    static func image(glyph: NSImage?, numbers: [Int], current: Int?) -> NSImage {
        let height: CGFloat = 18
        let box: CGFloat = 16
        let gap: CGFloat = 3
        let glyphWidth: CGFloat = glyph == nil ? 0 : 18
        let afterGlyph: CGFloat = (glyph == nil || numbers.isEmpty) ? 0 : 6
        let width = max(1, glyphWidth + afterGlyph
            + CGFloat(numbers.count) * box + CGFloat(max(0, numbers.count - 1)) * gap)

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let glyph {
                let side: CGFloat = 16
                glyph.draw(in: NSRect(x: 1, y: (height - side) / 2, width: side, height: side))
            }

            var x = glyphWidth + afterGlyph
            for number in numbers {
                let rect = NSRect(x: x, y: (height - box) / 2, width: box, height: box)
                let digit = NSAttributedString(string: "\(number)", attributes: [
                    .font: font,
                    .foregroundColor: NSColor.black,
                ])
                let size = digit.size()
                let digitPoint = NSPoint(x: rect.midX - size.width / 2,
                                         y: rect.midY - size.height / 2)

                if number == current {
                    NSColor.black.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
                    // Knock the digit out of the filled box.
                    NSGraphicsContext.current?.compositingOperation = .destinationOut
                    digit.draw(at: digitPoint)
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                } else {
                    digit.draw(at: digitPoint)
                }
                x += box + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
