import OatnoteCore
import SwiftUI

struct FloatingWindowView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            switch appState.floatingMode {
            case .hidden:
                EmptyView()
            case .prompt(let meeting):
                MeetingPromptPillView(appState: appState, meeting: meeting)
            case .recordingBubble:
                RecordingBubbleView(appState: appState)
            case .meetingEnding:
                MeetingEndingPillView(appState: appState)
            }
        }
    }
}

// MARK: - Compact Meeting Detected Prompt Pill

private struct MeetingPromptPillView: View {
    let appState: AppState
    let meeting: DetectedMeeting
    @State private var isHoveringDismiss = false
    @State private var isHoveringRecord = false

    var body: some View {
        HStack(spacing: ZDS.Space.sm) {
            ZStack {
                Circle()
                    .fill(ZDS.actionSuccessSubtle)
                    .frame(width: 28, height: 28)
                Image(systemName: "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZDS.actionSuccess)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ZDS.textPrimary)
                    .lineLimit(1)
                Text(meeting.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(ZDS.textMuted)
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: ZDS.Space.sm)

            HStack(spacing: ZDS.Space.xs) {
                Button {
                    appState.startRecording(from: meeting)
                } label: {
                    Text("Record")
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            isHoveringRecord ? ZDS.actionSuccessHover : ZDS.actionSuccess,
                            in: Capsule()
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .fixedSize()
                .onHover { isHoveringRecord = $0 }

                Button {
                    appState.dismissDetectedMeeting()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ZDS.textMuted)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(isHoveringDismiss ? ZDS.surfaceActive : ZDS.surfaceMuted)
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .fixedSize()
                .onHover { isHoveringDismiss = $0 }
                .help("Dismiss for 15 minutes")
            }
            .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(ZDS.borderDefault, lineWidth: 0.75)
        )
        .clipShape(Capsule())
    }
}

// MARK: - Meeting Ending Countdown Pill

private struct MeetingEndingPillView: View {
    let appState: AppState
    @State private var isHoveringKeep = false
    @State private var isHoveringStop = false

    var body: some View {
        HStack(spacing: ZDS.Space.sm) {
            ZStack {
                Circle()
                    .fill(ZDS.actionDangerSubtle)
                    .frame(width: 28, height: 28)
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZDS.actionDanger)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("Meeting ended")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ZDS.textPrimary)
                    .lineLimit(1)
                Text("Stopping in \(appState.meetingEndSecondsLeft ?? 0)s")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ZDS.textMuted)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .layoutPriority(1)

            Spacer(minLength: ZDS.Space.xs)

            HStack(spacing: ZDS.Space.xs) {
                Button {
                    appState.keepRecordingAfterMeetingEnd()
                } label: {
                    Text("Keep recording")
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize()
                        .foregroundStyle(ZDS.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isHoveringKeep ? ZDS.surfaceActive : ZDS.surfaceMuted,
                            in: Capsule()
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .fixedSize()
                .onHover { isHoveringKeep = $0 }

                Button {
                    appState.stopAfterMeetingEnd()
                } label: {
                    Text("Stop now")
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isHoveringStop ? ZDS.actionDangerHover : ZDS.actionDanger,
                            in: Capsule()
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .fixedSize()
                .onHover { isHoveringStop = $0 }
            }
            .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(ZDS.borderDefault, lineWidth: 0.75)
        )
        .clipShape(Capsule())
    }
}

// MARK: - Compact Stacked Draggable Recording Bubble

private struct RecordingBubbleView: View {
    @Bindable var appState: AppState
    @State private var isHoveringOpen = false
    @State private var isHoveringPause = false
    @State private var isHoveringStop = false

    private var combinedLevel: Float {
        appState.isPaused ? 0 : max(appState.micLevel, appState.systemLevel)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        VStack(spacing: ZDS.Space.xs) {
            HStack(spacing: 5) {
                LiveMiniWaveform(
                    level: combinedLevel,
                    isPaused: appState.isPaused,
                    hasWarning: appState.warningMessage != nil
                )
                .frame(width: 16, height: 12)

                Text(TranscriptSegment.formatDuration(appState.elapsedSeconds))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(appState.isPaused ? ZDS.textMuted : ZDS.textPrimary)
                    .fixedSize()
            }

            HStack(spacing: ZDS.Space.xs) {
                Button {
                    appState.openMainWindow(selectLive: true)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ZDS.textSecondary)
                        .frame(width: 26, height: 22)
                        .background(
                            Capsule()
                                .fill(isHoveringOpen ? ZDS.surfaceActive : ZDS.surfaceMuted)
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .onHover { isHoveringOpen = $0 }
                .help("Open Oatnote")

                Button {
                    appState.togglePauseRecording()
                } label: {
                    Image(systemName: appState.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 9, weight: .bold))
                        .offset(x: appState.isPaused ? 1 : 0)
                        .foregroundStyle(appState.isPaused ? Color.white : ZDS.textSecondary)
                        .frame(width: 26, height: 22)
                        .background(
                            Capsule()
                                .fill(
                                    appState.isPaused
                                    ? (isHoveringPause ? ZDS.actionSuccessHover : ZDS.actionSuccess)
                                    : (isHoveringPause ? ZDS.surfaceActive : ZDS.surfaceMuted)
                                )
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .onHover { isHoveringPause = $0 }
                .help(appState.isPaused ? "Resume recording" : "Pause recording")

                Button {
                    appState.stopRecording()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 22)
                        .background(
                            Capsule()
                                .fill(isHoveringStop ? ZDS.actionDangerHover : ZDS.actionDanger)
                        )
                }
                .buttonStyle(ZDSPressStyle())
                .onHover { isHoveringStop = $0 }
                .help("Stop recording")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: shape)
        .overlay(
            shape
                .strokeBorder(ZDS.borderDefault, lineWidth: 0.75)
        )
        .clipShape(shape)
        .contextMenu {
            Button("Open Oatnote") {
                appState.openMainWindow(selectLive: true)
            }
            Button("Hide floating bubble") {
                appState.toggleFloatingBubbleHidden()
            }
            Divider()
            Button(appState.isPaused ? "Resume recording" : "Pause recording") {
                appState.togglePauseRecording()
            }
            Button("Stop recording", role: .destructive) {
                appState.stopRecording()
            }
        }
        .help("Drag to move, right-click to hide")
    }
}

private struct LiveMiniWaveform: View {
    let level: Float
    let isPaused: Bool
    let hasWarning: Bool

    private let weights: [CGFloat] = [0.45, 0.9, 1.0, 0.65]

    private var barColor: Color {
        if isPaused { return ZDS.textDisabled }
        return hasWarning ? ZDS.actionWarning : ZDS.actionSuccess
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<weights.count, id: \.self) { index in
                let activeHeight = max(3, 3 + CGFloat(level) * 9 * weights[index])
                Capsule()
                    .fill(barColor)
                    .frame(width: 2.2, height: activeHeight)
                    .animation(.easeOut(duration: 0.12), value: level)
            }
        }
    }
}

// MARK: - Shared Transcript Row Views (used inside Main Oatnote App Window)

struct TranscriptRowView: View {
    let segment: TranscriptSegment
    /// Search text to highlight inside this line (empty for none).
    var highlightQuery: String = ""
    /// The line a search just jumped to; gets a soft row tint.
    var isCurrentMatch: Bool = false
    var suggestions: [String] = []
    var canRememberVoice: Bool = false
    /// Shows a muted "Identifying…" label while the speaker is still unknown.
    var isIdentifying: Bool = false
    /// Called with the line's track, its group key, the new name, and whether to remember the voice.
    var onRenameSpeaker: ((TranscriptTrack, String, String, Bool) -> Void)? = nil

    @State private var showingRenamePopover = false
    @State private var draftName = ""
    @State private var rememberVoice = true
    @State private var isHoveringSpeaker = false

    private var theme: ZDS.SpeakerTheme {
        ZDS.speakerTheme(for: segment.displaySpeakerName)
    }

    var body: some View {
        HStack(alignment: .top, spacing: ZDS.Space.md) {
            Text(segment.formattedOffset)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(ZDS.textDisabled)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 4) {
                if isIdentifying {
                    IdentifyingCapsule()
                } else if onRenameSpeaker != nil {
                    Button {
                        draftName = ""
                        rememberVoice = canRememberVoice
                        showingRenamePopover = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(segment.displaySpeakerName)
                                .font(.system(size: 11, weight: .semibold))
                            if isHoveringSpeaker {
                                Image(systemName: "pencil")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                        }
                        .foregroundStyle(theme.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.background))
                    }
                    .buttonStyle(ZDSPressStyle())
                    .onHover { isHoveringSpeaker = $0 }
                    .help("Click to rename speaker")
                    .popover(isPresented: $showingRenamePopover, arrowEdge: .trailing) {
                        SpeakerRenamePopoverView(
                            currentLabel: segment.displaySpeakerName,
                            draftName: $draftName,
                            rememberVoice: $rememberVoice,
                            canRememberVoice: canRememberVoice,
                            suggestions: suggestions,
                            onSave: { newName, shouldRemember in
                                onRenameSpeaker?(segment.speaker, segment.speakerGroupKey, newName, shouldRemember)
                                showingRenamePopover = false
                            }
                        )
                    }
                } else {
                    Text(segment.displaySpeakerName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.background))
                }

                Text(highlightQuery.isEmpty
                     ? AttributedString(segment.text)
                     : .highlighting(segment.text, query: highlightQuery))
                    .font(.system(size: 13.5))
                    .foregroundStyle(ZDS.textPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, isCurrentMatch ? 6 : 0)
        .padding(.horizontal, isCurrentMatch ? 8 : 0)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrentMatch ? ZDS.searchCurrentRow : Color.clear)
        )
        .padding(.vertical, isCurrentMatch ? -6 : 0)
        .padding(.horizontal, isCurrentMatch ? -8 : 0)
        .animation(.easeOut(duration: 0.2), value: isCurrentMatch)
    }
}

private struct SpeakerRenamePopoverView: View {
    let currentLabel: String
    @Binding var draftName: String
    @Binding var rememberVoice: Bool
    let canRememberVoice: Bool
    let suggestions: [String]
    let onSave: (String, Bool) -> Void

    @State private var hoveredOption: String?
    @State private var isHoveringCreate = false

    private var trimmedQuery: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPeople: [String] {
        guard !trimmedQuery.isEmpty else { return suggestions }
        return suggestions.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var hasExactMatch: Bool {
        guard !trimmedQuery.isEmpty else { return true }
        return suggestions.contains { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ZDS.Space.sm) {
            Text("Assign \(currentLabel)")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(ZDS.textPrimary)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ZDS.textMuted)
                TextField("Search or create person...", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit { submitPrimary() }
                if !draftName.isEmpty {
                    Button {
                        draftName = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(ZDS.textDisabled)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                    .fill(ZDS.surfaceBase)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                    .strokeBorder(ZDS.borderDefault, lineWidth: 0.75)
            )

            // Vertical filterable dropdown list of existing people + create option
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredPeople, id: \.self) { person in
                        let theme = ZDS.speakerTheme(for: person)
                        Button {
                            onSave(person, canRememberVoice && rememberVoice)
                        } label: {
                            HStack(spacing: ZDS.Space.sm) {
                                Circle()
                                    .fill(theme.foreground)
                                    .frame(width: 7, height: 7)
                                Text(person)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(ZDS.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if person.caseInsensitiveCompare(currentLabel) == .orderedSame {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(ZDS.actionPrimary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                                    .fill(hoveredOption == person ? ZDS.surfaceHover : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isOver in
                            hoveredOption = isOver ? person : (hoveredOption == person ? nil : hoveredOption)
                        }
                    }

                    if !trimmedQuery.isEmpty && !hasExactMatch {
                        Button {
                            onSave(trimmedQuery, canRememberVoice && rememberVoice)
                        } label: {
                            HStack(spacing: ZDS.Space.sm) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(ZDS.actionPrimary)
                                Text("Create \"\(trimmedQuery)\"")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(ZDS.actionPrimaryText)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                                    .fill(isHoveringCreate ? ZDS.actionPrimarySubtle : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isHoveringCreate = $0 }
                    }
                }
            }
            .frame(maxHeight: 168)

            if canRememberVoice {
                Rectangle()
                    .fill(ZDS.borderSubtle)
                    .frame(height: 1)
                Toggle("Remember voice for future meetings", isOn: $rememberVoice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZDS.textSecondary)
                    .toggleStyle(.checkbox)
            }
        }
        .padding(ZDS.Space.md)
        .frame(width: 248)
    }

    private func submitPrimary() {
        guard !trimmedQuery.isEmpty else { return }
        // If there is a single matching existing person (e.g. typing "Ha" -> "Hadi Atwi"), select them on Enter.
        if let exact = suggestions.first(where: { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }) {
            onSave(exact, canRememberVoice && rememberVoice)
        } else if filteredPeople.count == 1, let onlyMatch = filteredPeople.first {
            onSave(onlyMatch, canRememberVoice && rememberVoice)
        } else {
            onSave(trimmedQuery, canRememberVoice && rememberVoice)
        }
    }
}

struct IdentifyingCapsule: View {
    var body: some View {
        Text("Identifying…")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(ZDS.textMuted)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(ZDS.surfaceMuted))
    }
}

struct VolatileTranscriptRowView: View {
    let speaker: TranscriptTrack
    let text: String
    var isIdentifying: Bool = false

    private var theme: ZDS.SpeakerTheme {
        ZDS.speakerTheme(for: speaker.displayName)
    }

    var body: some View {
        HStack(alignment: .top, spacing: ZDS.Space.md) {
            Text("...")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(ZDS.textDisabled)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 4) {
                if isIdentifying {
                    IdentifyingCapsule()
                } else {
                    Text(speaker.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.foreground.opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.background.opacity(0.75)))
                }

                Text(text)
                    .font(.system(size: 13.5))
                    .italic()
                    .foregroundStyle(ZDS.textMuted)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
