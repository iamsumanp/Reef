//
//  BindToast.swift
//  Reef
//
//  A short on-screen note after a keyboard bind or unbind, e.g. "Blender  ⌥ 5", so you
//  can see the shortcut took without opening the menu. Fades out on its own.
//

import AppKit
import SwiftUI

@MainActor
enum BindToast {
    enum Kind {
        case bound(replaced: String?, movedFrom: Int?)
        case unbound
    }

    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(appTitle: String, bundleIdentifier: String, number: Int,
                     keys: String, kind: Kind) {
        show(appTitle: appTitle, bundleIdentifier: bundleIdentifier, key: "\(number)", keys: keys, kind: kind)
    }

    /// The same note for a letter key ("S") as well as a number.
    static func show(appTitle: String, bundleIdentifier: String, key: String,
                     keys: String, kind: Kind) {
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }

        let view = ToastView(icon: icon, appTitle: appTitle, number: key, keys: keys, kind: kind)
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = host
        panel.setContentSize(size)

        // Bottom centre of the screen with the mouse, above the Dock.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 80))
        }

        hideWork?.cancel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    if panel.alphaValue == 0 { panel.orderOut(nil) }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }
}

private struct ToastView: View {
    let icon: NSImage?
    let appTitle: String
    let number: String
    let keys: String
    let kind: BindToast.Kind

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .opacity(isUnbound ? 0.5 : 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(appTitle)
                    .font(.system(size: 14, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Text("\(number)")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isUnbound ? Color.secondary.opacity(0.2) : Color.accentColor)
                )
                .foregroundStyle(isUnbound ? Color.secondary : Color.white)
                .strikethrough(isUnbound)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)))
        .fixedSize()
    }

    private var isUnbound: Bool {
        if case .unbound = kind { return true }
        return false
    }

    private var detail: String {
        switch kind {
        case .bound(let replaced, let movedFrom):
            var text = "Now on \(keys) \(number)"
            if let movedFrom { text += " · moved from \(movedFrom)" }
            if let replaced { text += " · replaced \(replaced)" }
            return text
        case .unbound:
            return "Removed from \(number)"
        }
    }
}
