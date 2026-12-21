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

            if !appState.isMainWindowVisible {
                Button(appState.isFloatingBubbleVisible ? "Hide Floating Bubble" : "Show Floating Bubble") {
                    appState.toggleFloatingBubbleHidden()
                }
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
