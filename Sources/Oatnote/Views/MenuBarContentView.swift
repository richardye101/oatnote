import AppKit
import OatnoteCore
import SwiftUI

struct MenuBarContentView: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.isRecording {
            Text("\(appState.isPaused ? "Paused" : "Recording"): \(appState.activeTitle) (\(TranscriptSegment.formatDuration(appState.elapsedSeconds)))")

            Button(appState.isPaused ? "Resume Recording" : "Pause Recording") {
                appState.togglePauseRecording()
            }

            Button("Stop Recording") {
                appState.stopRecording()
            }

            Divider()

            Button("Open Live Notes") {
                appState.openMainWindow(selectLive: true)
            }
        } else {
            Button("Open Oatnote") {
                appState.openMainWindow()
            }

            Button("New Recording") {
                appState.startRecording()
            }

            Button("Test Meeting Prompt") {
                appState.simulateMeetingDetection()
            }
        }

        Divider()

        // Always available, recording or not. Same settings as Settings > Meeting detection.
        FloatingBubbleMenu(appState: appState)

        Button("Open Transcripts Folder") {
            appState.openTranscriptsFolder()
        }

        if let release = appState.availableUpdate {
            Button("Update to \(release.tagName)...") {
                appState.installAvailableUpdate()
            }
        } else {
            Button("Check for Updates...") {
                Task { await appState.checkForUpdates(userInitiated: true) }
            }
        }

        SettingsLink {
            Text("Settings...")
        }
        .keyboardShortcut(",", modifiers: .command)

        Divider()

        Button("Quit Oatnote") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

/// "Floating Bubble" submenu shared by the menu bar icon and the app's View menu.
struct FloatingBubbleMenu: View {
    @Bindable var appState: AppState

    var body: some View {
        Menu("Floating Bubble") {
            Toggle("Show While Recording", isOn: $appState.showFloatingBubbleWhileRecording)
            Toggle("Hide While Oatnote Is Open", isOn: $appState.hideBubbleWhileWindowOpen)
                .disabled(!appState.showFloatingBubbleWhileRecording)
        }
    }
}
