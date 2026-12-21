import AppKit
import OatnoteCore
import SwiftUI

struct LibraryView: View {
    @Bindable var appState: AppState
    @State private var searchQuery = ""

    private var filteredMeetings: [MeetingRecord] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pastMeetings = appState.savedMeetings.filter { $0.id != appState.activeRecordingID }
        guard !query.isEmpty else { return pastMeetings }
        return pastMeetings.filter { record in
            record.title.lowercased().contains(query)
                || record.notes.lowercased().contains(query)
                || record.segments.contains { $0.text.lowercased().contains(query) }
        }
    }

    private var isViewingLiveMeeting: Bool {
        guard appState.isRecording, let liveID = appState.activeRecordingID else { return false }
        return appState.selectedMeetingID == nil || appState.selectedMeetingID == liveID
    }

    private var selectedSavedMeeting: MeetingRecord? {
        guard let id = appState.selectedMeetingID else { return filteredMeetings.first }
        return appState.savedMeetings.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $appState.selectedMeetingID) {
                if appState.isRecording, let liveID = appState.activeRecordingID {
                    Section("Live") {
                        HStack(spacing: ZDS.Space.sm) {
                            Circle()
                                .fill(appState.isPaused ? ZDS.actionWarning : ZDS.actionDanger)
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appState.activeTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text("\(appState.isPaused ? "Paused" : "Recording") \(TranscriptSegment.formatDuration(appState.elapsedSeconds))")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(liveID)
                    }
                }

                Section("Transcripts") {
                    ForEach(filteredMeetings) { record in
                        SidebarMeetingRow(
                            record: record,
                            isSelected: appState.selectedMeetingID == record.id
                        )
                            .tag(record.id)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    appState.toggleUnread(record)
                                } label: {
                                    Image(systemName: record.isUnread ? "envelope.open" : "envelope.badge")
                                }
                                .tint(ZDS.actionPrimary)
                                .accessibilityLabel(record.isUnread ? "Mark as read" : "Mark as unread")
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    appState.deleteMeeting(record)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .accessibilityLabel("Delete")
                            }
                            .contextMenu {
                                Button {
                                    appState.toggleUnread(record)
                                } label: {
                                    Label(
                                        record.isUnread ? "Mark as read" : "Mark as unread",
                                        systemImage: record.isUnread ? "envelope.open" : "envelope.badge"
                                    )
                                }
                                if let fileURL = record.fileURL {
                                    Button {
                                        appState.revealInFinder(fileURL)
                                    } label: {
                                        Label("Reveal in Finder", systemImage: "folder")
                                    }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    appState.deleteMeeting(record)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
            .searchable(text: $searchQuery, prompt: "Search transcripts and notes")
            .navigationSplitViewColumnWidth(min: 236, ideal: 262)
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        if appState.isRecording {
                            appState.stopRecording()
                        } else {
                            appState.startRecording()
                        }
                    } label: {
                        Image(systemName: appState.isRecording ? "stop.fill" : "mic")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(appState.isRecording ? ZDS.actionDanger : ZDS.textPrimary)
                    }
                    .help(appState.isRecording ? "Stop recording" : "Start a new local recording")

                    Button {
                        appState.openTranscriptsFolder()
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .help("Open transcripts folder in Finder")
                }
            }
        } detail: {
            Group {
                if isViewingLiveMeeting {
                    LiveMeetingDetailView(appState: appState)
                } else if let meeting = selectedSavedMeeting {
                    MeetingDetailView(appState: appState, record: meeting)
                } else {
                    VStack(spacing: ZDS.Space.md) {
                        if let error = appState.errorMessage {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundStyle(ZDS.actionDangerText)
                                .padding(.horizontal, ZDS.Space.xxl)
                        }
                        ContentUnavailableView(
                            "No transcripts yet",
                            systemImage: "waveform",
                            description: Text("Start a recording here, from the menu bar, or from the meeting prompt. Every meeting saves locally as Markdown in \(appState.storageDirectory.path).")
                        )
                        ZDSButton("Start recording", systemImage: "mic.fill", variant: .success) {
                            appState.startRecording()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(ZDS.surfaceRaised)
        }
        .frame(minWidth: 740, minHeight: 500)
        .onAppear {
            appState.reloadSavedMeetings()
            if appState.isRecording, let liveID = appState.activeRecordingID {
                appState.selectedMeetingID = liveID
            } else if appState.selectedMeetingID == nil {
                appState.selectedMeetingID = appState.savedMeetings.first?.id
            }
        }
        .onChange(of: appState.selectedMeetingID) { _, newID in
            guard let newID, newID != appState.activeRecordingID else { return }
            if let meeting = appState.savedMeetings.first(where: { $0.id == newID }), meeting.isUnread {
                appState.markRead(meeting)
            }
        }
    }
}

private struct SidebarMeetingRow: View {
    let record: MeetingRecord
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: ZDS.Space.sm) {
            Circle()
                .fill(record.isUnread ? (isSelected ? Color.white : ZDS.actionPrimary) : Color.clear)
                .frame(width: 6, height: 6)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.title)
                        .font(.system(size: 13, weight: record.isUnread ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: ZDS.Space.xs)
                    Text(record.formattedDuration)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: ZDS.Space.sm) {
                    Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .lineLimit(1)
                    if record.wordCount > 0 {
                        Spacer(minLength: ZDS.Space.xxs)
                        Text(record.wordCount == 1 ? "1 word" : "\(record.wordCount) words")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Live Meeting Workspace

private struct LiveMeetingDetailView: View {
    @Bindable var appState: AppState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Header
                    HStack(alignment: .center, spacing: ZDS.Space.md) {
                        TextField(
                            "Meeting title",
                            text: Binding(
                                get: { appState.activeTitle },
                                set: { appState.updateActiveTitle($0) }
                            )
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.35)
                        .foregroundStyle(ZDS.textPrimary)

                        Spacer(minLength: ZDS.Space.md)

                        ZDSStatusBadge(
                            text: "\(appState.isPaused ? "Paused" : "Live") \(TranscriptSegment.formatDuration(appState.elapsedSeconds))",
                            showDot: true,
                            tone: appState.isPaused ? .warning : .danger
                        )

                        ZDSButton(
                            appState.isPaused ? "Resume" : "Pause",
                            systemImage: appState.isPaused ? "play.fill" : "pause.fill",
                            variant: appState.isPaused ? .success : .neutral,
                            opticalPlayNudge: appState.isPaused
                        ) {
                            appState.togglePauseRecording()
                        }

                        ZDSButton("Stop", systemImage: "stop.fill", variant: .danger) {
                            appState.stopRecording()
                        }
                    }

                    // Audio meters & file link
                    HStack(spacing: ZDS.Space.lg) {
                        AudioMeterPill(label: "Mic", level: appState.micLevel, tint: ZDS.actionPrimary)
                        AudioMeterPill(
                            label: appState.isSystemAudioActive ? "System" : "System (off)",
                            level: appState.systemLevel,
                            tint: appState.isSystemAudioActive ? ZDS.accentText : ZDS.textDisabled
                        )
                        Spacer()
                        if let fileURL = appState.activeFileURL {
                            ZDSButton(
                                "Markdown file",
                                systemImage: "doc.text",
                                variant: .ghost,
                                helpText: fileURL.lastPathComponent
                            ) {
                                appState.revealInFinder(fileURL)
                            }
                        }
                    }
                    .padding(.top, ZDS.Space.md)

                    if let error = appState.errorMessage {
                        statusBanner(text: error, tone: .danger, actionTitle: "Settings") {
                            appState.requestMicrophonePermission()
                        }
                        .padding(.top, ZDS.Space.md)
                    } else if let warning = appState.warningMessage {
                        statusBanner(text: warning, tone: .warning, actionTitle: "Open Settings") {
                            appState.openSystemAudioPrivacySettings()
                        }
                        .padding(.top, ZDS.Space.md)
                    } else if let status = appState.statusMessage {
                        statusBanner(text: status, tone: .info, actionTitle: nil, action: {})
                            .padding(.top, ZDS.Space.md)
                    }

                    Rectangle()
                        .fill(ZDS.borderDefault)
                        .frame(height: 1)
                        .padding(.vertical, ZDS.Space.xl)

                    // Seamless borderless Markdown notes canvas
                    MarkdownNotesView(
                        text: Binding(
                            get: { appState.activeNotes },
                            set: { appState.updateActiveNotes($0) }
                        ),
                        placeholder: "Write notes...",
                        minHeight: 140,
                        showModeToggle: true
                    )

                    Rectangle()
                        .fill(ZDS.borderDefault)
                        .frame(height: 1)
                        .padding(.top, ZDS.Space.xxl)
                        .padding(.bottom, ZDS.Space.xl)

                    // Live transcript
                    VStack(alignment: .leading, spacing: ZDS.Space.md) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Live transcript")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ZDS.textMuted)
                            Spacer()
                            Text(appState.liveSegments.count == 1 ? "1 line" : "\(appState.liveSegments.count) lines")
                                .font(.system(size: 11))
                                .foregroundStyle(ZDS.textDisabled)
                        }

                        if appState.liveSegments.isEmpty && appState.volatileYou.isEmpty && appState.volatileOthers.isEmpty {
                            Text("Listening on-device. Spoken words will appear here as you talk.")
                                .font(.system(size: 13.5))
                                .foregroundStyle(ZDS.textDisabled)
                                .padding(.top, ZDS.Space.xxs)
                        } else {
                            LazyVStack(alignment: .leading, spacing: ZDS.Space.md) {
                                let suggestions = liveSpeakerSuggestions
                                ForEach(appState.liveSegments) { segment in
                                    TranscriptRowView(
                                        segment: segment,
                                        suggestions: suggestions,
                                        canRememberVoice: appState.hasVoiceEmbedding(
                                            meetingID: appState.activeRecordingID,
                                            groupKey: segment.speakerGroupKey
                                        ),
                                        onRenameSpeaker: { key, newName, remember in
                                            appState.renameLiveSpeaker(groupKey: key, to: newName, rememberVoice: remember)
                                        }
                                    )
                                    .id(segment.id)
                                }
                                if !appState.volatileYou.isEmpty {
                                    VolatileTranscriptRowView(speaker: .you, text: appState.volatileYou)
                                        .id("live-volatile-you")
                                }
                                if !appState.volatileOthers.isEmpty {
                                    VolatileTranscriptRowView(speaker: .others, text: appState.volatileOthers)
                                        .id("live-volatile-others")
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, ZDS.Space.xxxl)
                .padding(.vertical, ZDS.Space.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: appState.liveSegments.count) { _, _ in
                if let lastID = appState.liveSegments.last?.id {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
            .onChange(of: appState.volatileYou) { _, text in
                if !text.isEmpty { proxy.scrollTo("live-volatile-you", anchor: .bottom) }
            }
            .onChange(of: appState.volatileOthers) { _, text in
                if !text.isEmpty { proxy.scrollTo("live-volatile-others", anchor: .bottom) }
            }
        }
    }

    private var liveSpeakerSuggestions: [String] {
        var names: [String] = ["You"]
        if let activeID = appState.activeRecordingID,
           let active = appState.savedMeetings.first(where: { $0.id == activeID }) {
            names.append(contentsOf: active.attendees)
        }
        names.append(contentsOf: appState.savedVoiceprints.map(\.name))
        return Array(NSOrderedSet(array: names).compactMap { $0 as? String })
    }

    private func statusBanner(text: String, tone: ZDSBadgeTone, actionTitle: String?, action: @escaping () -> Void) -> some View {
        let bg: Color
        let fg: Color
        let icon: String
        switch tone {
        case .danger:
            bg = ZDS.actionDangerSubtle
            fg = ZDS.actionDangerText
            icon = "exclamationmark.triangle"
        case .warning:
            bg = ZDS.actionWarningSubtle
            fg = ZDS.actionWarningText
            icon = "exclamationmark.circle"
        default:
            bg = ZDS.infoSubtle
            fg = ZDS.infoText
            icon = "info.circle"
        }

        return HStack(spacing: ZDS.Space.sm) {
            Image(systemName: icon)
                .foregroundStyle(fg)
                .font(.system(size: 13, weight: .medium))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(fg)
            Spacer()
            if let actionTitle {
                ZDSButton(actionTitle, variant: .neutral, action: action)
            }
        }
        .padding(.horizontal, ZDS.Space.md)
        .padding(.vertical, ZDS.Space.sm)
        .background(bg, in: RoundedRectangle(cornerRadius: ZDS.Radius.lg, style: .continuous))
    }
}

private struct AudioMeterPill: View {
    let label: String
    let level: Float
    let tint: Color

    var body: some View {
        HStack(spacing: ZDS.Space.xs) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ZDS.textMuted)
                .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(ZDS.surfaceMuted)
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * CGFloat(level)))
                        .animation(.linear(duration: 0.12), value: level)
                }
            }
            .frame(width: 56, height: 5)
        }
        .fixedSize()
    }
}

// MARK: - Saved Meeting Document View

private struct MeetingDetailView: View {
    let appState: AppState
    let record: MeetingRecord

    @State private var loadedRecordID: UUID?
    @State private var editedTitle: String = ""
    @State private var editedNotes: String = ""
    @State private var copiedConfirmation = false
    @State private var saveIndicator: String?
    @State private var pendingSaveTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(alignment: .top, spacing: ZDS.Space.md) {
                    VStack(alignment: .leading, spacing: ZDS.Space.sm) {
                        TextField("Meeting title", text: $editedTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 24, weight: .bold))
                            .tracking(-0.4)
                            .foregroundStyle(ZDS.textPrimary)
                            .onChange(of: editedTitle) { _, _ in scheduleAutoSave() }

                        HStack(spacing: ZDS.Space.lg) {
                            metadataLabel(
                                record.startedAt.formatted(date: .abbreviated, time: .shortened),
                                systemImage: "calendar"
                            )
                            metadataLabel(record.formattedDuration, systemImage: "clock")
                            if let app = record.detectedApp {
                                metadataLabel(app, systemImage: "video")
                            }
                        }

                        if !record.attendees.isEmpty {
                            Text("Attendees: \(record.attendees.joined(separator: ", "))")
                                .font(.system(size: 12))
                                .foregroundStyle(ZDS.textMuted)
                        }
                    }

                    Spacer(minLength: ZDS.Space.md)

                    HStack(spacing: ZDS.Space.xxs) {
                        if !appState.isRecording {
                            ZDSButton(
                                "Resume",
                                systemImage: "mic",
                                variant: .neutral,
                                helpText: "Resume recording and append to this note"
                            ) {
                                flushPendingSave()
                                appState.resumeSavedMeeting(updatedRecord)
                            }
                        }

                        ZDSButton(
                            copiedConfirmation ? "Copied" : "Copy",
                            systemImage: copiedConfirmation ? "checkmark" : "square.on.square",
                            variant: .ghost,
                            helpText: "Copy full note and transcript as Markdown"
                        ) {
                            let md = TranscriptStore.serializeMarkdown(updatedRecord)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(md, forType: .string)
                            copiedConfirmation = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                copiedConfirmation = false
                            }
                        }

                        if let fileURL = record.fileURL {
                            ZDSButton(
                                systemImage: "folder",
                                variant: .ghost,
                                helpText: "Reveal Markdown file in Finder"
                            ) {
                                appState.revealInFinder(fileURL)
                            }
                        }

                        ZDSButton(
                            systemImage: "trash",
                            variant: .ghost,
                            helpText: "Delete transcript"
                        ) {
                            appState.deleteMeeting(record)
                        }
                    }
                }

                Rectangle()
                    .fill(ZDS.borderDefault)
                    .frame(height: 1)
                    .padding(.vertical, ZDS.Space.xl)

                // Borderless auto-growing Markdown notes canvas
                MarkdownNotesView(
                    text: $editedNotes,
                    placeholder: "Write notes...",
                    minHeight: 110,
                    showModeToggle: true,
                    isSavingIndicator: saveIndicator
                )
                .onChange(of: editedNotes) { _, _ in scheduleAutoSave() }

                Rectangle()
                    .fill(ZDS.borderDefault)
                    .frame(height: 1)
                    .padding(.top, ZDS.Space.xxl)
                    .padding(.bottom, ZDS.Space.xl)

                // Transcript
                VStack(alignment: .leading, spacing: ZDS.Space.md) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Transcript")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ZDS.textMuted)
                        Spacer()
                        let count = record.chronologicalSegments.count
                        Text(count == 1 ? "1 line" : "\(count) lines")
                            .font(.system(size: 11))
                            .foregroundStyle(ZDS.textDisabled)
                    }

                    if record.chronologicalSegments.isEmpty {
                        Text("No transcript segments recorded for this meeting.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(ZDS.textDisabled)
                    } else {
                        let suggestions = speakerSuggestions
                        LazyVStack(alignment: .leading, spacing: ZDS.Space.md) {
                            ForEach(record.chronologicalSegments) { segment in
                                TranscriptRowView(
                                    segment: segment,
                                    suggestions: suggestions,
                                    canRememberVoice: appState.hasVoiceEmbedding(
                                        meetingID: record.id,
                                        groupKey: segment.speakerGroupKey
                                    ),
                                    onRenameSpeaker: { key, newName, remember in
                                        flushPendingSave()
                                        appState.renameSpeaker(
                                            inMeetingID: record.id,
                                            groupKey: key,
                                            to: newName,
                                            rememberVoice: remember
                                        )
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, ZDS.Space.xxxl)
            .padding(.vertical, ZDS.Space.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { syncFields(from: record) }
        .onChange(of: record.id) { _, _ in
            flushPendingSave()
            syncFields(from: record)
        }
        .onDisappear { flushPendingSave() }
    }

    private func metadataLabel(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(ZDS.textMuted)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(ZDS.textMuted)
        }
    }

    private var speakerSuggestions: [String] {
        var names = ["You"] + record.attendees
        names.append(contentsOf: appState.savedVoiceprints.map(\.name))
        return Array(NSOrderedSet(array: names).compactMap { $0 as? String })
    }

    private var updatedRecord: MeetingRecord {
        var copy = record
        copy.title = editedTitle
        copy.notes = editedNotes
        return copy
    }

    private func syncFields(from target: MeetingRecord) {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveIndicator = nil
        loadedRecordID = target.id
        editedTitle = target.title
        editedNotes = target.notes
    }

    private func scheduleAutoSave() {
        guard loadedRecordID == record.id else { return }
        guard editedTitle != record.title || editedNotes != record.notes else { return }
        pendingSaveTask?.cancel()
        saveIndicator = "Saving..."
        let targetID = record.id
        let titleToSave = editedTitle
        let notesToSave = editedNotes
        pendingSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            appState.updateTitleAndNotes(forMeetingID: targetID, title: titleToSave, notes: notesToSave)
            saveIndicator = "Saved"
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled && saveIndicator == "Saved" {
                saveIndicator = nil
            }
        }
    }

    private func flushPendingSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        guard let targetID = loadedRecordID else { return }
        appState.updateTitleAndNotes(forMeetingID: targetID, title: editedTitle, notes: editedNotes)
    }
}
