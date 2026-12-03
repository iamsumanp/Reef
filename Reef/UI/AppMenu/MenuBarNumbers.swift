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
import CoreImage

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

    /// The numbers to show and which one (if any) belongs to the front app. `layouts` maps
    /// a number holding a layout to its apps; the front app's own number wins over a
    /// layout it is part of.
    static func slots(bindings: [String?], layouts: [Int: [String]] = [:],
                      front: String?) -> (numbers: [Int], current: Int?) {
        let normalized = Profile.normalizedBindings(bindings)
        let numbers = keyOrder.filter { normalized[$0] != nil || layouts[$0] != nil }
        let current = front.flatMap { id in
            numbers.first(where: { normalized[$0] == id })
                ?? numbers.first(where: { layouts[$0]?.contains(id) == true })
        }
        return (numbers, current)
    }

    /// A split-window symbol for a number holding a layout: two, three or four panes.
    private static func layoutSymbol(panes: Int, color: NSColor) -> NSImage? {
        let name = panes <= 2 ? "rectangle.split.2x1" : panes == 3 ? "rectangle.split.3x1" : "rectangle.split.2x2"
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: "Layout")?.withSymbolConfiguration(config)
    }

    private static var iconCache: [String: NSImage] = [:]

    /// Loads every bound app's icon ahead of time. The compact strip only draws the
    /// front app's, so each app's first time in front used to load its icon right then,
    /// and macOS's first icon load can block for a few hundred milliseconds mid-switch.
    /// Loading takes ~1.5 s for a handful of apps, so it happens off the main thread
    /// and only the finished images are stored on it.
    @MainActor
    static func prewarmIcons(for bundleIdentifiers: [String]) {
        let mono = UserDefaults.standard.string(forKey: "menuBarNumbersStyle") == "mono"
        let ids = Array(Set(bundleIdentifiers)).filter { iconCache[mono ? "mono:" + $0 : $0] == nil }
        guard !ids.isEmpty else { return }
        let started = CFAbsoluteTimeGetCurrent()
        DispatchQueue.global(qos: .utility).async {
            let loaded: [(String, NSImage)] = ids.compactMap { id in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                var icon = NSWorkspace.shared.icon(forFile: url.path)
                // Draw it once so the bitmap is decoded here, not on first use.
                _ = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
                if mono, let gray = grayscale(icon) { icon = gray }
                return (mono ? "mono:" + id : id, icon)
            }
            DispatchQueue.main.async {
                for (key, icon) in loaded where iconCache[key] == nil { iconCache[key] = icon }
                ActivityLog.log("menu bar icons loaded for \(loaded.count) apps in \(ActivityLog.ms(since: started)) ms, in the background")
            }
        }
    }

    private static func icon(for bundleIdentifier: String, mono: Bool) -> NSImage? {
        let key = mono ? "mono:" + bundleIdentifier : bundleIdentifier
        if let cached = iconCache[key] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
        else { return nil }
        var icon = NSWorkspace.shared.icon(forFile: url.path)
        if mono, let gray = grayscale(icon) { icon = gray }
        iconCache[key] = icon
        return icon
    }

    /// The icon with its colour taken out (and a touch more contrast), so the strip
    /// sits quietly in the menu bar like the system's own items.
    private static func grayscale(_ icon: NSImage) -> NSImage? {
        guard let tiff = icon.tiffRepresentation, let input = CIImage(data: tiff),
              let filter = CIFilter(name: "CIColorControls") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(0, forKey: kCIInputSaturationKey)
        filter.setValue(1.15, forKey: kCIInputContrastKey)
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: icon.size)
    }

    /// Compact mode's "2 | 4": the front app's number (bold), then how many apps are
    /// bound (lighter). "∗" (the centred asterisk, level with the digits) stands in when
    /// the front app has no number.
    struct Count {
        /// The front app's key: its number, or the letter of a layout it's in.
        let current: String?
        /// Everything set up: numbers and letter layouts.
        let total: Int
    }

    private static func countString(_ count: Count, color: NSColor) -> NSAttributedString {
        let text = NSMutableAttributedString(string: count.current ?? "\u{2217}", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
            .foregroundColor: color,
        ])
        text.append(NSAttributedString(string: " | \(count.total)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: color.withAlphaComponent(0.55),
        ]))
        return text
    }

    private static func countWidth(_ count: Count?) -> CGFloat {
        guard let count else { return 0 }
        return ceil(countString(count, color: .black).size().width) + 5
    }

    private static func drawCount(_ count: Count, endingAt right: CGFloat, height: CGFloat, color: NSColor) {
        let text = countString(count, color: color)
        let size = text.size()
        text.draw(at: NSPoint(x: right - size.width, y: (height - size.height) / 2))
    }

    /// App icons at menu bar size can come out as hard-edged squares (Claude's does);
    /// clip them to the rounded shape every Mac app icon uses.
    private static func drawIcon(_ icon: NSImage, in rect: NSRect, fraction: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let radius = rect.width * 0.23
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The same strip drawn with each bound app's icon instead of its number. Just the
    /// icons, no background: the front app's is at full strength, the others dimmed.
    static func iconImage(bindings: [String?], numbers: [Int], current: Int?,
                          withNumbers: Bool = false, mono: Bool = false,
                          layoutPanes: [Int: Int] = [:],
                          frontAppIcon: String? = nil,
                          count: Count? = nil) -> NSImage {
        let normalized = Profile.normalizedBindings(bindings)
        // Compact mode draws the app you're in, whatever its key is (a number, or a letter
        // layout that has no app of its own to look up).
        let numbers = frontAppIcon == nil ? numbers : [-1]
        let height: CGFloat = 20
        let side: CGFloat = 17
        let digitWidth: CGFloat = withNumbers ? 9 : 0
        let box: CGFloat = 20 + digitWidth
        let gap: CGFloat = 2
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let width = max(1, CGFloat(numbers.count) * box + CGFloat(max(0, numbers.count - 1)) * gap
                        + countWidth(count))
        // No box behind the front app's icon: it stays at full strength and the others dim.
        // The digit has to read on any menu bar; take the menu bar's own text colour.
        let digitColor: NSColor = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .white : .black

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for number in numbers {
                let cell = NSRect(x: x, y: (height - box) / 2, width: box, height: box)
                if let panes = layoutPanes[number],
                   let symbol = layoutSymbol(panes: panes, color: digitColor.withAlphaComponent(
                       number == current || current == nil ? 1 : 0.45)) {
                    let size = symbol.size
                    symbol.draw(in: NSRect(x: cell.minX + (20 - size.width) / 2, y: cell.midY - size.height / 2 - 1,
                                           width: size.width, height: size.height))
                } else if let id = number == -1 ? frontAppIcon : normalized[number],
                          let icon = icon(for: id, mono: mono) {
                    // A point lower than centre, so the icon lines up with the digits'
                    // baseline-centred text beside it rather than sitting above it.
                    let rect = NSRect(x: cell.minX + (20 - side) / 2, y: cell.midY - side / 2 - 1,
                                      width: side, height: side)
                    drawIcon(icon, in: rect, fraction: number == current || current == nil ? 1 : 0.45)
                }
                if withNumbers {
                    let digit = NSAttributedString(string: "\(number)", attributes: [
                        .font: font,
                        .foregroundColor: digitColor.withAlphaComponent(number == current ? 1 : 0.75),
                    ])
                    let size = digit.size()
                    digit.draw(at: NSPoint(x: cell.minX + 20 + (digitWidth - size.width) / 2 - 2,
                                           y: cell.midY - size.height / 2))
                }
                x += box + gap
            }
            if let count {
                drawCount(count, endingAt: width, height: height, color: digitColor)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// One template image holding the Reef glyph and the number strip — a menu bar
    /// label only draws a single image, so both go into it. Template rendering keeps
    /// it right on light and dark menu bars; the current number is a filled box with
    /// the digit knocked out.
    static func image(glyph: NSImage?, numbers: [Int], current: Int?, count: Count? = nil) -> NSImage {
        let height: CGFloat = 18
        let box: CGFloat = 16
        let gap: CGFloat = 3
        let glyphWidth: CGFloat = glyph == nil ? 0 : 18
        let afterGlyph: CGFloat = (glyph == nil || (numbers.isEmpty && count == nil)) ? 0 : 6
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let width = max(1, glyphWidth + afterGlyph
            + CGFloat(numbers.count) * box + CGFloat(max(0, numbers.count - 1)) * gap + countWidth(count))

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
            if let count {
                // Template images only use alpha, so the lighter "| 4" reads as secondary.
                drawCount(count, endingAt: width, height: height, color: .black)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
