import AppKit
import OatnoteCore
import SwiftUI

final class FloatingNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Manages Oatnote's tiny always-on-top floating controls:
/// 1. Compact meeting-detected prompt pill ("Product Sync", Record button)
/// 2. Compact stacked recording bubble (waveform + timer on top, buttons below)
@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private var panel: FloatingNSPanel?
    private var hostingController: NSHostingController<FloatingWindowView>?
    private var lastMode: FloatingWindowMode = .hidden
    private var savedBubbleOrigin: NSPoint?

    private static let promptHeight: CGFloat = 46
    private static let promptMinWidth: CGFloat = 236
    private static let promptMaxWidth: CGFloat = 324
    private static let meetingEndingSize = NSSize(width: 360, height: 44)
    private static let bubbleSize = NSSize(width: 108, height: 60)

    init(appState: AppState) {
        self.appState = appState
        super.init()
        self.appState.onFloatingModeChanged = { [weak self] mode in
            self?.applyMode(mode)
        }
    }

    func applyMode(_ mode: FloatingWindowMode) {
        switch mode {
        case .hidden:
            panel?.orderOut(nil)
            lastMode = .hidden

        case .prompt(let meeting):
            let panel = ensurePanel()
            let size = measuredPromptSize(for: meeting)
            panel.minSize = size
            panel.maxSize = size
            // Set before positioning so windowDidMove does not save this origin as the bubble's.
            let animate = lastMode != .hidden
            lastMode = mode
            positionPanel(panel, size: size, useSavedBubbleOrigin: false, animate: animate)
            panel.orderFrontRegardless()
            panel.invalidateShadow()

        case .meetingEnding:
            let panel = ensurePanel()
            let size = Self.meetingEndingSize
            panel.minSize = size
            panel.maxSize = size
            // Set before positioning so windowDidMove does not save this origin as the bubble's.
            let animate = lastMode != .hidden
            lastMode = mode
            positionPanel(panel, size: size, useSavedBubbleOrigin: false, animate: animate)
            panel.orderFrontRegardless()
            panel.invalidateShadow()

        case .recordingBubble:
            let panel = ensurePanel()
            panel.minSize = Self.bubbleSize
            panel.maxSize = Self.bubbleSize
            positionPanel(panel, size: Self.bubbleSize, useSavedBubbleOrigin: true, animate: lastMode != .hidden)
            panel.orderFrontRegardless()
            panel.invalidateShadow()
            lastMode = mode
        }
    }

    private func measuredPromptSize(for meeting: DetectedMeeting) -> NSSize {
        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let subtitleFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let titleWidth = ceil((meeting.title as NSString).size(withAttributes: [.font: titleFont]).width)
        let subtitleWidth = ceil((meeting.subtitle as NSString).size(withAttributes: [.font: subtitleFont]).width)
        let textWidth = min(max(titleWidth, subtitleWidth), 156)
        // leading(9) + icon(26) + gap(8) + text + gap(12) + Record(64) + gap(6) + X(22) + trailing(8) + 13 breathing room = 168
        let width = min(max(168 + textWidth, Self.promptMinWidth), Self.promptMaxWidth)
        return NSSize(width: width, height: Self.promptHeight)
    }

    func windowDidMove(_ notification: Notification) {
        guard case .recordingBubble = lastMode, let panel else { return }
        savedBubbleOrigin = panel.frame.origin
    }

    private func ensurePanel() -> FloatingNSPanel {
        if let existing = panel {
            return existing
        }

        let initialFrame = topRightFrame(for: NSSize(width: 224, height: Self.promptHeight))
        let panel = FloatingNSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.delegate = self

        let hosting = NSHostingController(rootView: FloatingWindowView(appState: appState))
        hosting.sizingOptions = []
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hosting
        self.hostingController = hosting

        self.panel = panel
        return panel
    }

    private func positionPanel(_ panel: NSPanel, size: NSSize, useSavedBubbleOrigin: Bool, animate: Bool) {
        let newFrame: NSRect
        if useSavedBubbleOrigin, let saved = savedBubbleOrigin {
            newFrame = clampedFrame(NSRect(origin: saved, size: size), on: panel.screen ?? NSScreen.main)
        } else if case .hidden = lastMode {
            newFrame = topRightFrame(for: size)
        } else {
            // Keep top-right edge anchored smoothly when shrinking from prompt -> tiny bubble.
            let current = panel.frame
            let origin = NSPoint(x: current.maxX - size.width, y: current.maxY - size.height)
            newFrame = clampedFrame(NSRect(origin: origin, size: size), on: panel.screen ?? NSScreen.main)
        }
        panel.setFrame(newFrame, display: true, animate: animate)
    }

    private func clampedFrame(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        guard let visible = (screen ?? NSScreen.screens.first)?.visibleFrame else { return frame }
        var origin = frame.origin
        origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - frame.width - 12)
        origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - frame.height - 12)
        return NSRect(origin: origin, size: frame.size)
    }

    private func topRightFrame(for size: NSSize) -> NSRect {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 18
        let x = visible.maxX - size.width - margin
        let y = visible.maxY - size.height - margin
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
