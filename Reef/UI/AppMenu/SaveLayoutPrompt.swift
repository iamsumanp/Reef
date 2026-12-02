//
//  SaveLayoutPrompt.swift
//  Reef
//
//  "Save Blender + Claude to… press a letter": shown by ⌥⌘. (the save keys + period), it takes the
//  next key (a letter or a number) as where the layout goes. It needs the keyboard for
//  that one key, so Reef comes forward while it's up and hands focus back afterwards.
//  Esc, a click elsewhere or six seconds without a key cancel it.
//

import AppKit
import SwiftUI

@MainActor
enum SaveLayoutPrompt {
    private static var panel: KeyPanel?
    private static var monitor: Any?
    private static var timeout: DispatchWorkItem?
    private static var previousApp: NSRunningApplication?
    private static var completion: ((String?) -> Void)?

    /// Shows the prompt; `done` gets the key pressed ("s", "6"), or nil when cancelled.
    static func show(layoutName: String, done: @escaping (String?) -> Void) {
        finish(with: nil)
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        completion = done

        let host = NSHostingView(rootView: PromptView(layoutName: layoutName))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let panel = KeyPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 80))
        }
        self.panel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown, event.window !== panel {
                    finish(with: nil)
                    return event
                }
                if event.keyCode == 53 { // Esc
                    finish(with: nil)
                    return nil
                }
                // The key itself, not what ⌥ or ⇧ would make of it.
                guard let character = event.charactersIgnoringModifiers?.lowercased().first,
                      character.isASCII, character.isLetter || character.isNumber else {
                    NSSound.beep()
                    return nil
                }
                finish(with: String(character))
                return nil
            }
        }

        let work = DispatchWorkItem { finish(with: nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private static func finish(with key: String?) {
        guard let done = completion else { return }
        completion = nil
        timeout?.cancel()
        timeout = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        panel = nil
        // Back to the app you were in, so the layout is saved and you carry on there. Reef
        // must really give up being active: while it is in front, ⌘ ` combinations go to
        // its own window cycling and the prompt's shortcut stops arriving.
        if let previous = previousApp, previous.processIdentifier != getpid() {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        } else {
            NSApp.hide(nil)
        }
        previousApp = nil
        done(key)
    }

    /// A borderless panel that can take the keyboard.
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private struct PromptView: View {
        let layoutName: String

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save \(layoutName) to…")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Press a letter or number · Esc cancels")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)))
            .fixedSize()
        }
    }
}
