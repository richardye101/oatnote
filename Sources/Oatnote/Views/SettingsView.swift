import OatnoteCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ZDS.Space.xl) {
                settingsSection("General") {
                    settingsToggleRow(
                        title: "Launch at login",
                        detail: "Start Oatnote automatically in your menu bar when you sign in to your Mac",
                        isOn: Binding(
                            get: { appState.launchAtLogin },
                            set: { appState.setLaunchAtLogin($0) }
                        )
                    )
                    settingsDivider
                    HStack(spacing: ZDS.Space.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Oatnote v\(appState.currentVersionString)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZDS.textPrimary)
                            Text(appState.updateStatusMessage ?? "Checks github.com/richardye101/oatnote for new releases.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                                .lineLimit(2)
                        }
                        Spacer()
                        if let release = appState.availableUpdate {
                            ZDSButton(
                                appState.isInstallingUpdate ? "Updating..." : "Update to \(release.tagName)",
                                variant: .primary,
                                isDisabled: appState.isInstallingUpdate
                            ) {
                                appState.installAvailableUpdate()
                            }
                        } else {
                            ZDSButton(
                                appState.isCheckingForUpdates ? "Checking..." : "Check now",
                                variant: .neutral,
                                isDisabled: appState.isCheckingForUpdates
                            ) {
                                Task { await appState.checkForUpdates(userInitiated: true) }
                            }
                        }
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)
                }

                settingsSection("Meeting detection") {
                    settingsToggleRow(
                        title: "Detect active call apps",
                        detail: "Watch Zoom, Teams, Slack, Meet and FaceTime when your mic turns on",
                        isOn: $appState.detectMicrophoneApps
                    )
                    settingsDivider
                    settingsToggleRow(
                        title: "Stop recording when the meeting ends",
                        detail: "When Teams, Zoom or a browser call lets go of your mic, count down 15 seconds, then stop and save",
                        isOn: $appState.autoStopOnMeetingEnd
                    )
                    settingsDivider
                    settingsToggleRow(
                        title: "Detect browser mic without speaker audio",
                        detail: "Show the prompt even when no remote audio is playing in the browser",
                        isOn: $appState.detectBrowserMicWithoutOutput
                    )
                    settingsDivider
                    settingsToggleRow(
                        title: "Show floating bubble while recording",
                        detail: "Hides automatically while Oatnote is the app in front",
                        isOn: $appState.showFloatingBubbleWhileRecording
                    )
                    settingsDivider
                    settingsToggleRow(
                        title: "Hide bubble while Oatnote is open",
                        detail: "Keep it hidden even when you switch to your call app, until you close or minimize the Oatnote window",
                        isOn: $appState.hideBubbleWhileWindowOpen
                    )
                    .disabled(!appState.showFloatingBubbleWhileRecording)
                    settingsDivider
                    settingsToggleRow(
                        title: "Open main window when recording starts",
                        detail: "Jump straight into live notes and transcript automatically",
                        isOn: $appState.openAppWindowOnRecord
                    )
                }

                settingsSection("Audio") {
                    settingsToggleRow(
                        title: "Cancel speaker echo",
                        detail: "Keeps call audio from your speakers out of your own lines, so nothing is transcribed twice. What Teams or Zoom hears from your mic is never changed. Applies to the next recording.",
                        isOn: $appState.cancelSpeakerEcho
                    )
                }

                settingsSection("Speaker recognition") {
                    settingsToggleRow(
                        title: "Identify speakers on-device",
                        detail: "Cluster voices into Speaker 1, Speaker 2 and match remembered voices locally",
                        isOn: $appState.enableSpeakerDiarization
                    )
                    settingsDivider
                    settingsToggleRow(
                        title: "Separate voices on microphone",
                        detail: "Useful for in-person meetings where multiple people share one Mac mic",
                        isOn: $appState.diarizeMicrophone,
                        disabled: !appState.enableSpeakerDiarization
                    )
                    settingsDivider
                    HStack(spacing: ZDS.Space.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Speaker separation sensitivity")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(appState.enableSpeakerDiarization ? ZDS.textPrimary : ZDS.textDisabled)
                            Text("Stricter separates similar voices more aggressively; Relaxed merges more.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                        }
                        Spacer()
                        Picker("", selection: $appState.diarizationSensitivity) {
                            ForEach(DiarizationSensitivity.allCases, id: \.self) { level in
                                Text(level.rawValue).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 210)
                        .disabled(!appState.enableSpeakerDiarization)
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)
                    settingsDivider
                    HStack(spacing: ZDS.Space.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalSpeakerDiarizer.activeEngineName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZDS.textPrimary)
                            Text("Runs locally on your Mac with no cloud uploads.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                        }
                        Spacer()
                        ZDSStatusBadge(text: "Ready", systemImage: "checkmark.circle.fill", tone: .success)
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)

                    if !appState.savedVoiceprints.isEmpty {
                        settingsDivider
                        VStack(alignment: .leading, spacing: ZDS.Space.sm) {
                            HStack {
                                Text("Remembered voices")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(ZDS.textMuted)
                                Spacer()
                                ZDSButton(
                                    "Reveal file",
                                    systemImage: "folder",
                                    variant: .ghost,
                                    helpText: "Show voiceprints.json in Finder"
                                ) {
                                    appState.revealInFinder(appState.voiceprintStore.fileURL)
                                }
                            }

                            ForEach(appState.savedVoiceprints) { vp in
                                HStack(spacing: ZDS.Space.sm) {
                                    Image(systemName: "person.circle")
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(ZDS.textMuted)
                                    Text(vp.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(ZDS.textPrimary)
                                    Spacer()
                                    Text(vp.samples.count == 1 ? "1 sample" : "\(vp.samples.count) samples")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(ZDS.textMuted)
                                        .help("Each time you rename this person with Remember voice on, another sample is kept, up to \(VoiceprintStore.maxSamples).")
                                    ZDSButton(
                                        systemImage: "trash",
                                        variant: .ghost,
                                        helpText: "Forget saved voice"
                                    ) {
                                        appState.deleteVoiceprint(id: vp.id)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(.horizontal, ZDS.Space.lg)
                        .padding(.vertical, ZDS.Space.md)
                    }
                }

                settingsSection("Local storage") {
                    HStack(spacing: ZDS.Space.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Transcripts folder")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZDS.textPrimary)
                            Text(appState.storageDirectory.path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(ZDS.textMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        HStack(spacing: ZDS.Space.xs) {
                            ZDSButton("Choose...", variant: .neutral) {
                                appState.chooseStorageFolder()
                            }
                            ZDSButton("Open", systemImage: "folder", variant: .neutral) {
                                appState.openTranscriptsFolder()
                            }
                        }
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)
                }

                settingsSection("macOS permissions") {
                    HStack(spacing: ZDS.Space.md) {
                        Image(systemName: "mic")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ZDS.textMuted)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Microphone")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZDS.textPrimary)
                            Text("Captures voices picked up by your Mac's microphone locally.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                        }
                        Spacer()
                        if appState.hasMicrophonePermission {
                            ZDSStatusBadge(text: "Granted", systemImage: "checkmark.circle.fill", tone: .success)
                        } else {
                            ZDSButton("Allow", variant: .primary) {
                                appState.requestMicrophonePermission()
                            }
                        }
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)

                    settingsDivider

                    HStack(spacing: ZDS.Space.md) {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ZDS.textMuted)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("System audio recording")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZDS.textPrimary)
                            Text("Captures remote meeting participants via Core Audio process taps.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                        }
                        Spacer()
                        ZDSButton("Open Settings", variant: .neutral) {
                            appState.openSystemAudioPrivacySettings()
                        }
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.md)
                }
            }
            .padding(ZDS.Space.xl)
        }
        .background(ZDS.surfaceBase)
        .frame(width: 560, height: 620)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            appState.refreshPermissions()
            appState.reloadVoiceprints()
        }
    }

    private var settingsDivider: some View {
        Rectangle()
            .fill(ZDS.borderSubtle)
            .frame(height: 1)
            .padding(.leading, ZDS.Space.lg)
    }

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: ZDS.Space.sm) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ZDS.textMuted)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: ZDS.Radius.xl, style: .continuous)
                    .fill(ZDS.surfaceRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ZDS.Radius.xl, style: .continuous)
                    .strokeBorder(ZDS.borderDefault, lineWidth: 0.75)
            )
        }
    }

    private func settingsToggleRow(
        title: String,
        detail: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(spacing: ZDS.Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(disabled ? ZDS.textDisabled : ZDS.textPrimary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZDS.textMuted)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.horizontal, ZDS.Space.lg)
        .padding(.vertical, ZDS.Space.md)
    }
}
