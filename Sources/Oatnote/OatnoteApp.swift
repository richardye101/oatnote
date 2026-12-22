import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    var floatingPanelController: FloatingPanelController?
    var mainWindowController: MainWindowController?
    private var isFinishingTermination = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Oatnote has a single main window, so drop the tab items from the View menu.
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.accessory)
        floatingPanelController = FloatingPanelController(appState: appState)
        mainWindowController = MainWindowController(appState: appState)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            mainWindowController?.show()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appState.isRecording, !isFinishingTermination else {
            return .terminateNow
        }
        isFinishingTermination = true
        Task { @MainActor in
            await appState.stopRecordingAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct OatnoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(appState: delegate.appState)
        } label: {
            if delegate.appState.isRecording {
                Label("Oatnote Recording", systemImage: "record.circle.fill")
            } else {
                Image(nsImage: OatMenuBarIcon.image)
                    .accessibilityLabel("Oatnote")
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(appState: delegate.appState)
        }
        .commands {
            // View menu in the app's main menu bar (shown while the Oatnote window is in front).
            CommandGroup(after: .toolbar) {
                FloatingBubbleMenu(appState: delegate.appState)
            }
        }
    }
}

@MainActor
private enum OatMenuBarIcon {
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            NSGraphicsContext.saveGraphicsState()
            let center = NSAffineTransform()
            center.translateX(by: 9.0, yBy: 8.6)
            center.rotate(byDegrees: -24)
            center.concat()

            let stem = NSBezierPath()
            stem.move(to: NSPoint(x: 0, y: -6.2))
            stem.line(to: NSPoint(x: 0, y: 4.4))
            stem.lineWidth = 1.4
            stem.lineCapStyle = .round
            stem.stroke()

            func drawGrain(ax: CGFloat, ay: CGFloat, deg: CGFloat, w: CGFloat, len: CGFloat) {
                NSGraphicsContext.saveGraphicsState()
                let t = NSAffineTransform()
                t.translateX(by: ax, yBy: ay)
                t.rotate(byDegrees: deg)
                t.concat()
                let a = w * 0.5
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 0, y: 0))
                p.curve(to: NSPoint(x: 0, y: len), controlPoint1: NSPoint(x: a * 1.18, y: len * 0.30), controlPoint2: NSPoint(x: a * 1.02, y: len * 0.76))
                p.curve(to: NSPoint(x: 0, y: 0), controlPoint1: NSPoint(x: -a * 1.02, y: len * 0.76), controlPoint2: NSPoint(x: -a * 1.18, y: len * 0.30))
                p.close()
                p.fill()
                NSGraphicsContext.restoreGraphicsState()
            }

            let gap: CGFloat = 0.85
            drawGrain(ax: -gap, ay: -3.1, deg: 40, w: 2.6, len: 4.4)
            drawGrain(ax:  gap, ay: -3.1, deg: -40, w: 2.6, len: 4.4)
            drawGrain(ax: -gap, ay:  0.4, deg: 38, w: 2.5, len: 4.2)
            drawGrain(ax:  gap, ay:  0.4, deg: -38, w: 2.5, len: 4.2)
            drawGrain(ax: 0, ay: 3.1, deg: 0, w: 2.4, len: 3.9)

            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        img.isTemplate = true
        return img
    }()
}
