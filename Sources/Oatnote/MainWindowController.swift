import AppKit
import SwiftUI

/// Hosts Oatnote's normal, non-floating macOS app window (live notepad + transcript library).
/// Uses standard window level so it behaves like a regular app you can Cmd-Tab to or put behind calls.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private var window: NSWindow?

    init(appState: AppState) {
        self.appState = appState
        super.init()
        self.appState.onOpenMainWindow = { [weak self] in
            self?.show()
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.appState.isMainWindowVisible = false
                self?.appState.isMainWindowOpen = false
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if let win = self?.window, win.isVisible && !win.isMiniaturized {
                    self?.appState.isMainWindowVisible = true
                    self?.appState.isMainWindowOpen = true
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Show the floating bubble whenever you switch away to another app,
                // even if the main Oatnote window is still open in the background.
                self?.appState.isMainWindowVisible = false
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if let win = self?.window, win.isVisible && !win.isMiniaturized {
                    self?.appState.isMainWindowVisible = true
                }
            }
        }
    }

    func show() {
        let win = ensureWindow()
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        appState.isMainWindowVisible = true
        appState.isMainWindowOpen = true
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentView = LibraryView(appState: appState)
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Oatnote"
        win.minSize = NSSize(width: 720, height: 480)
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.delegate = self
        win.center()
        win.setFrameAutosaveName("OatnoteMainWindow")

        self.window = win
        return win
    }

    func windowDidBecomeKey(_ notification: Notification) {
        appState.isMainWindowVisible = true
        appState.isMainWindowOpen = true
        appState.reloadSavedMeetings()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        appState.isMainWindowVisible = false
        appState.isMainWindowOpen = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        appState.isMainWindowVisible = true
        appState.isMainWindowOpen = true
    }

    func windowWillClose(_ notification: Notification) {
        appState.isMainWindowVisible = false
        appState.isMainWindowOpen = false
        // Return to menu-bar-only mode once the normal app window is closed.
        DispatchQueue.main.async {
            let hasOtherVisibleWindows = NSApp.windows.contains { win in
                win.isVisible && win.level == .normal && win !== self.window
            }
            if !hasOtherVisibleWindows {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
