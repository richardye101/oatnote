import AppKit
import OatnoteCore
import SwiftUI

struct LibraryView: View {
    @Bindable var appState: AppState
    @State private var searchQuery = ""
    /// Bumped when Return is pressed in the search field, to step to the next match.
    @State private var searchSubmitCount = 0

    private var activeQuery: String {
        TextSearch.normalizedQuery(searchQuery)
    }

    private var filteredMeetings: [MeetingRecord] {
        let query = activeQuery
        let pastMeetings = appState.savedMeetings.filter { $0.id != appState.activeRecordingID }
        guard !query.isEmpty else { return pastMeetings }
        return pastMeetings.filter { TextSearch.recordMatches($0, query: query) }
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
                                    Button {
                                        appState.copyPath(fileURL)
                                    } label: {
                                        Label("Copy File Path", systemImage: "link")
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
            .onSubmit(of: .search) { searchSubmitCount += 1 }
            .onChange(of: activeQuery) { _, query in
                // Keep the open meeting on a result: if it doesn't match, jump to the first one that does.
                guard !query.isEmpty, !isViewingLiveMeeting else { return }
                let results = filteredMeetings
                if !results.contains(where: { $0.id == appState.selectedMeetingID }), let first = results.first {
                    appState.selectedMeetingID = first.id
                }
            }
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
            VStack(spacing: 0) {
                if let release = appState.availableUpdate {
                    HStack(spacing: ZDS.Space.sm) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ZDS.infoText)
                        Text("Oatnote \(release.tagName) is available")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(ZDS.infoText)
                        Spacer()
                        ZDSButton("Release notes", variant: .ghost) {
                            appState.openReleasePage(release)
                        }
                        ZDSButton(
                            appState.isInstallingUpdate ? "Updating..." : "Update now",
                            variant: .primary,
                            isDisabled: appState.isInstallingUpdate || appState.isRecording
                        ) {
                            appState.installAvailableUpdate()
                        }
                        ZDSButton(systemImage: "xmark", variant: .ghost, helpText: "Dismiss") {
                            appState.dismissAvailableUpdate()
                        }
                    }
                    .padding(.horizontal, ZDS.Space.lg)
                    .padding(.vertical, ZDS.Space.sm)
                    .background(ZDS.infoSubtle)

                    Rectangle()
                        .fill(ZDS.borderDefault)
                        .frame(height: 1)
                }

                Group {
                    if isViewingLiveMeeting {
                        LiveMeetingDetailView(appState: appState)
                    } else if let meeting = selectedSavedMeeting {
                        MeetingDetailView(
                            appState: appState,
                            record: meeting,
                            searchQuery: activeQuery,
                            searchSubmitCount: searchSubmitCount
                        )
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

// MARK: - Sticky Notes Section Header Bar (pinned inside ScrollView via LazyVStack pinnedViews)

private struct StickyNotesHeaderBar: View {
    let notesText: String
    @Binding var isNotesCollapsed: Bool
    @Binding var isPreview: Bool
    let isScrolledPastNotes: Bool
    var saveIndicator: String? = nil
    var noteMatchCount: Int = 0
    let onTapWhenScrolled: () -> Void

    private var collapsedPreview: String? {
        NoteImageLinks.previewLine(of: notesText)
    }

    private var showCollapsedLook: Bool {
        isNotesCollapsed || isScrolledPastNotes
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: ZDS.Space.xs) {
                Button {
                    if isScrolledPastNotes {
                        isNotesCollapsed = false
                        onTapWhenScrolled()
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            isNotesCollapsed.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: ZDS.Space.xs) {
                        Image(systemName: showCollapsedLook ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ZDS.textMuted)
                            .frame(width: 12)
                        Text("Notes")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(ZDS.textSecondary)

                        if noteMatchCount > 0 {
                            Text(noteMatchCount == 1 ? "1 match" : "\(noteMatchCount) matches")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(ZDS.actionWarningText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(ZDS.searchMatch))
                        }

                        if showCollapsedLook {
                            if let preview = collapsedPreview {
                                Text(preview)
                                    .font(.system(size: 12))
                                    .foregroundStyle(ZDS.textMuted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.leading, 4)
                            } else {
                                Text(isScrolledPastNotes ? "Jump to notes" : "Click to expand")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ZDS.textDisabled)
                                    .padding(.leading, 4)
                            }
                        } else if let status = saveIndicator {
                            Text(status)
                                .font(.system(size: 11))
                                .foregroundStyle(ZDS.textDisabled)
                                .padding(.leading, 4)
                        }

                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !showCollapsedLook && !notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Picker("", selection: $isPreview) {
                        Text("Write").tag(false)
                        Text("Preview").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 120)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, ZDS.Space.xxxl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ZDS.surfaceRaised)

            Rectangle()
                .fill(isScrolledPastNotes ? ZDS.borderDefault : Color.clear)
                .frame(height: 1)
        }
    }
}

// MARK: - Live Meeting Workspace

private struct LiveMeetingDetailView: View {
    @Bindable var appState: AppState
    @State private var isNotesCollapsed = false
    @State private var isPreview = false
    @State private var scrollOffset: CGFloat = 0
    /// True while the transcript should follow new lines. Turns off when you scroll up and back
    /// on once you scroll to the bottom again.
    @State private var isFollowingLive = true

    /// Height of the notes block under the pinned bar, measured as it lays out.
    @State private var notesBlockHeight: CGFloat = 0

    /// True once the notes have scrolled up out of sight, not merely started to scroll.
    private var isScrolledPastNotes: Bool {
        scrollOffset > (isNotesCollapsed ? 72 : max(72, notesBlockHeight - 24))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pinned Header (always visible)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: ZDS.Space.md) {
                    TextField(
                        "Meeting title",
                        text: Binding(
                            get: { appState.activeTitle },
                            set: { appState.updateActiveTitle($0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 21, weight: .bold))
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

                    if let fileURL = appState.activeFileURL {
                        NoteFileMenu(appState: appState, fileURL: fileURL)
                    }
                }

                HStack(spacing: ZDS.Space.lg) {
                    AudioMeterPill(label: "Mic", level: appState.micLevel, tint: ZDS.actionPrimary)
                    AudioMeterPill(
                        label: appState.isSystemAudioActive ? "System" : "System (off)",
                        level: appState.systemLevel,
                        tint: appState.isSystemAudioActive ? ZDS.accentText : ZDS.textDisabled
                    )
                    Spacer()
                }
                .padding(.top, ZDS.Space.sm)

                if let error = appState.errorMessage {
                    statusBanner(text: error, tone: .danger, actionTitle: "Settings") {
                        appState.requestMicrophonePermission()
                    }
                    .padding(.top, ZDS.Space.sm)
                } else if let warning = appState.warningMessage {
                    statusBanner(text: warning, tone: .warning, actionTitle: "Open Settings") {
                        appState.openSystemAudioPrivacySettings()
                    }
                    .padding(.top, ZDS.Space.sm)
                } else if let status = appState.statusMessage {
                    statusBanner(text: status, tone: .info, actionTitle: nil, action: {})
                        .padding(.top, ZDS.Space.sm)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, ZDS.Space.xxxl)
            .padding(.top, ZDS.Space.xl)
            .padding(.bottom, ZDS.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ZDS.surfaceRaised)

            Rectangle()
                .fill(ZDS.borderDefault)
                .frame(height: 1)

            // Smooth unified ScrollView: Notes bar stays pinned while Notes body glides smoothly underneath
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            VStack(alignment: .leading, spacing: 0) {
                                if !isNotesCollapsed {
                                    MarkdownNotesView(
                                        text: Binding(
                                            get: { appState.activeNotes },
                                            set: { appState.updateActiveNotes($0) }
                                        ),
                                        placeholder: "Write notes...",
                                        minHeight: 110,
                                        showHeader: false,
                                        showModeToggle: false,
                                        externalPreviewBinding: $isPreview,
                                        imageBaseURL: appState.store.directory,
                                        onPasteImage: appState.activeRecordingID.map { id in
                                            { data in appState.saveNoteImage(data, meetingID: id) }
                                        }
                                    )
                                    .id("live-notes-top")
                                    .padding(.top, 2)
                                    .padding(.bottom, ZDS.Space.xl)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { notesBlockHeight = $0 }
                                }

                                Rectangle()
                                    .fill(ZDS.borderDefault)
                                    .frame(height: 1)
                                    .padding(.bottom, ZDS.Space.xl)

                                // Live transcript
                                HStack(alignment: .firstTextBaseline) {
                                    Text("Live transcript")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(ZDS.textMuted)
                                    Spacer()
                                    Text(appState.liveSegments.count == 1 ? "1 line" : "\(appState.liveSegments.count) lines")
                                        .font(.system(size: 11))
                                        .foregroundStyle(ZDS.textDisabled)
                                }
                                .padding(.bottom, ZDS.Space.md)

                                if appState.liveSegments.isEmpty && appState.volatileYou.isEmpty && appState.volatileOthers.isEmpty {
                                    Text("Listening on-device. Spoken words will appear here as you talk.")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(ZDS.textDisabled)
                                        .padding(.top, ZDS.Space.xxs)
                                } else {
                                    let suggestions = liveSpeakerSuggestions
                                    LazyVStack(alignment: .leading, spacing: ZDS.Space.md) {
                                        ForEach(appState.liveSegments) { segment in
                                            TranscriptRowView(
                                                segment: segment,
                                                suggestions: suggestions,
                                                canRememberVoice: appState.hasVoiceEmbedding(
                                                    meetingID: appState.activeRecordingID,
                                                    groupKey: segment.speakerGroupKey
                                                ),
                                                isIdentifying: appState.enableSpeakerDiarization && segment.isAwaitingSpeaker,
                                                onRenameSpeaker: { track, key, newName, remember in
                                                    appState.renameLiveSpeaker(track: track, groupKey: key, to: newName, rememberVoice: remember)
                                                }
                                            )
                                            .id(segment.id)
                                        }
                                        if !appState.volatileYou.isEmpty {
                                            VolatileTranscriptRowView(speaker: .you, text: appState.volatileYou)
                                                .id("live-volatile-you")
                                        }
                                        if !appState.volatileOthers.isEmpty {
                                            VolatileTranscriptRowView(speaker: .others, text: appState.volatileOthers, isIdentifying: appState.enableSpeakerDiarization)
                                                .id("live-volatile-others")
                                        }
                                    }
                                }

                                // Breathing room under the newest line. Following the live transcript
                                // scrolls to this, so the last line never sits on the window's edge.
                                Color.clear
                                    .frame(height: Self.liveBottomSpace)
                                    .id(Self.liveEndID)
                            }
                            .frame(maxWidth: 680, alignment: .leading)
                            .padding(.horizontal, ZDS.Space.xxxl)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } header: {
                            StickyNotesHeaderBar(
                                notesText: appState.activeNotes,
                                isNotesCollapsed: $isNotesCollapsed,
                                isPreview: $isPreview,
                                isScrolledPastNotes: isScrolledPastNotes,
                                onTapWhenScrolled: {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo("live-notes-top", anchor: .top)
                                    }
                                }
                            )
                        }
                    }
                }
                .onScrollGeometryChange(for: LiveScrollMetrics.self) { geo in
                    LiveScrollMetrics(
                        offset: geo.contentOffset.y + geo.contentInsets.top,
                        distanceFromBottom: geo.contentSize.height + geo.contentInsets.bottom - geo.visibleRect.maxY
                    )
                } action: { old, new in
                    scrollOffset = new.offset
                    // New lines only grow the content, so moving up can only be you scrolling.
                    if new.offset < old.offset - 2 && new.distanceFromBottom > 40 {
                        isFollowingLive = false
                    } else if new.distanceFromBottom <= 40 {
                        isFollowingLive = true
                    }
                }
                .onChange(of: appState.liveSegments.count) { _, _ in
                    guard isFollowingLive else { return }
                    withAnimation(.easeOut(duration: 0.2)) { scrollToLiveEnd(proxy) }
                }
                .onChange(of: appState.volatileYou) { _, _ in
                    if isFollowingLive { scrollToLiveEnd(proxy) }
                }
                .onChange(of: appState.volatileOthers) { _, _ in
                    if isFollowingLive { scrollToLiveEnd(proxy) }
                }
                .overlay(alignment: .bottom) {
                    if !isFollowingLive && !appState.liveSegments.isEmpty {
                        Button {
                            isFollowingLive = true
                            withAnimation(.easeOut(duration: 0.25)) { scrollToLiveEnd(proxy) }
                        } label: {
                            Label("Jump to latest", systemImage: "arrow.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ZDS.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(ZDS.surfaceRaised))
                                .overlay(Capsule().strokeBorder(ZDS.borderDefault, lineWidth: 0.75))
                                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, ZDS.Space.lg)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: isFollowingLive)
            }
        }
    }

    private static let liveEndID = "live-transcript-end"
    private static let liveBottomSpace: CGFloat = 72

    private func scrollToLiveEnd(_ proxy: ScrollViewProxy) {
        proxy.scrollTo(Self.liveEndID, anchor: .bottom)
    }

    private var liveSpeakerSuggestions: [String] {
        let active = appState.activeRecordingID.flatMap { id in
            appState.savedMeetings.first(where: { $0.id == id })
        }
        return appState.knownSpeakerNames(prioritizing: active)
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
    var searchQuery: String = ""
    var searchSubmitCount: Int = 0

    /// Index into `matchingSegmentIDs` of the line the search is focused on.
    @State private var currentMatchIndex = 0
    /// Bumped whenever the view should scroll to the current search target.
    @State private var scrollRequest = 0
    @State private var flashedSegmentID: UUID?

    private var matchingSegmentIDs: [UUID] {
        TextSearch.matchingSegmentIDs(in: record, query: searchQuery)
    }

    private var noteMatchCount: Int {
        TextSearch.matchCount(of: searchQuery, in: editedNotes)
    }

    private var currentMatchID: UUID? {
        let ids = matchingSegmentIDs
        guard !ids.isEmpty else { return nil }
        return ids[min(max(currentMatchIndex, 0), ids.count - 1)]
    }

    @State private var loadedRecordID: UUID?
    @State private var editedTitle: String = ""
    @State private var editedNotes: String = ""
    @State private var isNotesCollapsed = false
    @State private var isPreview = false
    @State private var scrollOffset: CGFloat = 0
    @State private var copiedConfirmation = false
    @State private var saveIndicator: String?
    @State private var pendingSaveTask: Task<Void, Never>?

    /// Height of the notes block under the pinned bar, measured as it lays out.
    @State private var notesBlockHeight: CGFloat = 0

    /// True once the notes have scrolled up out of sight, not merely started to scroll.
    private var isScrolledPastNotes: Bool {
        scrollOffset > (isNotesCollapsed ? 72 : max(72, notesBlockHeight - 24))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pinned Header (always stays visible)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: ZDS.Space.md) {
                    VStack(alignment: .leading, spacing: ZDS.Space.xs) {
                        TextField("Meeting title", text: $editedTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.35)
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
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZDS.textMuted)
                        }

                        if !searchQuery.isEmpty {
                            searchMatchBar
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
                            let md = TranscriptStore.serializeMarkdown(updatedRecord, sourceMarkers: false)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(md, forType: .string)
                            copiedConfirmation = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                copiedConfirmation = false
                            }
                        }

                        NoteFileMenu(appState: appState, fileURL: record.fileURL) {
                            appState.deleteMeeting(record)
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, ZDS.Space.xxxl)
            .padding(.top, ZDS.Space.xl)
            .padding(.bottom, ZDS.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ZDS.surfaceRaised)

            Rectangle()
                .fill(ZDS.borderDefault)
                .frame(height: 1)

            // Smooth unified ScrollView: Notes bar stays pinned while Notes body glides smoothly underneath
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            VStack(alignment: .leading, spacing: 0) {
                                if !isNotesCollapsed {
                                    MarkdownNotesView(
                                        text: $editedNotes,
                                        placeholder: "Write notes...",
                                        minHeight: 100,
                                        showHeader: false,
                                        showModeToggle: false,
                                        externalPreviewBinding: $isPreview,
                                        highlightQuery: searchQuery,
                                        imageBaseURL: appState.store.directory,
                                        onPasteImage: { data in appState.saveNoteImage(data, meetingID: record.id) }
                                    )
                                    .id("saved-notes-top")
                                    .onChange(of: editedNotes) { _, _ in scheduleAutoSave() }
                                    .padding(.top, 2)
                                    .padding(.bottom, ZDS.Space.xl)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { notesBlockHeight = $0 }
                                }

                                Rectangle()
                                    .fill(ZDS.borderDefault)
                                    .frame(height: 1)
                                    .padding(.bottom, ZDS.Space.xl)

                                // Transcript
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
                                .padding(.bottom, ZDS.Space.md)

                                if record.chronologicalSegments.isEmpty {
                                    Text("No transcript segments recorded for this meeting.")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(ZDS.textDisabled)
                                } else {
                                    let suggestions = appState.knownSpeakerNames(prioritizing: record)
                                    LazyVStack(alignment: .leading, spacing: ZDS.Space.md) {
                                        ForEach(record.chronologicalSegments) { segment in
                                            TranscriptRowView(
                                                segment: segment,
                                                highlightQuery: searchQuery,
                                                isCurrentMatch: segment.id == flashedSegmentID,
                                                suggestions: suggestions,
                                                canRememberVoice: appState.hasVoiceEmbedding(
                                                    meetingID: record.id,
                                                    groupKey: segment.speakerGroupKey
                                                ),
                                                onRenameSpeaker: { track, key, newName, remember in
                                                    flushPendingSave()
                                                    appState.renameSpeaker(
                                                        inMeetingID: record.id,
                                                        track: track,
                                                        groupKey: key,
                                                        to: newName,
                                                        rememberVoice: remember
                                                    )
                                                }
                                            )
                                            .id(segment.id)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: 680, alignment: .leading)
                            .padding(.horizontal, ZDS.Space.xxxl)
                            .padding(.bottom, ZDS.Space.xxxl)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } header: {
                            StickyNotesHeaderBar(
                                notesText: editedNotes,
                                isNotesCollapsed: $isNotesCollapsed,
                                isPreview: $isPreview,
                                isScrolledPastNotes: isScrolledPastNotes,
                                saveIndicator: saveIndicator,
                                noteMatchCount: noteMatchCount,
                                onTapWhenScrolled: {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo("saved-notes-top", anchor: .top)
                                    }
                                }
                            )
                        }
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.y + geo.contentInsets.top
                } action: { _, offset in
                    scrollOffset = offset
                }
                .onChange(of: scrollRequest) { _, _ in
                    scrollToCurrentTarget(proxy)
                }
            }
        }
        .onAppear {
            syncFields(from: record)
            startSearchNavigation()
        }
        .onChange(of: record.id) { _, _ in
            flushPendingSave()
            syncFields(from: record)
            startSearchNavigation()
        }
        .onChange(of: searchQuery) { _, _ in startSearchNavigation() }
        .onChange(of: searchSubmitCount) { _, _ in stepMatch(by: 1) }
        .onDisappear { flushPendingSave() }
    }

    // MARK: - Search navigation

    private var searchMatchBar: some View {
        let total = matchingSegmentIDs.count
        return HStack(spacing: ZDS.Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(ZDS.actionWarningText)
            Group {
                if total > 0 {
                    Text("\(min(currentMatchIndex, total - 1) + 1) of \(total) in transcript")
                } else if noteMatchCount > 0 {
                    Text(noteMatchCount == 1 ? "1 match in notes" : "\(noteMatchCount) matches in notes")
                } else {
                    Text("Matches the title only")
                }
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(ZDS.actionWarningText)

            if total > 0 && noteMatchCount > 0 {
                Text(noteMatchCount == 1 ? "and 1 in notes" : "and \(noteMatchCount) in notes")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZDS.textMuted)
            }

            if total > 1 {
                Button { stepMatch(by: -1) } label: {
                    Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .help("Previous match (Shift-Command-G)")

                Button { stepMatch(by: 1) } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("g", modifiers: .command)
                .help("Next match (Command-G or Return)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(ZDS.actionWarningSubtle))
        .padding(.top, 2)
    }

    /// Called when a meeting opens or the query changes: focus the first matching line,
    /// expand the notes if they contain matches, and scroll there.
    private func startSearchNavigation() {
        currentMatchIndex = 0
        guard !searchQuery.isEmpty else {
            flashedSegmentID = nil
            return
        }
        if noteMatchCount > 0 {
            isNotesCollapsed = false
        }
        scrollRequest += 1
    }

    private func stepMatch(by delta: Int) {
        let total = matchingSegmentIDs.count
        guard total > 0 else {
            scrollRequest += 1
            return
        }
        currentMatchIndex = ((currentMatchIndex + delta) % total + total) % total
        scrollRequest += 1
    }

    private func scrollToCurrentTarget(_ proxy: ScrollViewProxy) {
        guard !searchQuery.isEmpty else { return }
        let target: AnyHashable?
        if let id = currentMatchID {
            target = id
        } else if noteMatchCount > 0 {
            target = "saved-notes-top"
        } else {
            target = nil
        }
        guard let target else { return }

        flashedSegmentID = currentMatchID
        // Lazy rows far down may not exist yet on the first pass; a second pass lands precisely.
        withAnimation(.easeOut(duration: 0.25)) {
            proxy.scrollTo(target, anchor: .center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            proxy.scrollTo(target, anchor: .center)
        }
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
        isNotesCollapsed = false
        scrollOffset = 0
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

/// Where the live transcript is scrolled, used to decide whether it should follow new lines.
private struct LiveScrollMetrics: Equatable {
    var offset: CGFloat
    var distanceFromBottom: CGFloat
}

// MARK: - Note File Menu

/// A note's file actions behind one "More" button, so the header holds only the main controls.
/// After Copy File Path the button shows a checkmark for a moment.
struct NoteFileMenu: View {
    let appState: AppState
    let fileURL: URL?
    var onDelete: (() -> Void)? = nil

    @State private var isHovering = false
    @State private var pathCopied = false

    var body: some View {
        Menu {
            if let fileURL {
                Button {
                    appState.revealInFinder(fileURL)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                Button {
                    appState.copyPath(fileURL)
                    pathCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        pathCopied = false
                    }
                } label: {
                    Label("Copy File Path", systemImage: "doc.on.doc")
                }
            }
            if let onDelete {
                if fileURL != nil { Divider() }
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: pathCopied ? "checkmark" : "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovering || pathCopied ? ZDS.textPrimary : ZDS.textMuted)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                        .fill(isHovering ? ZDS.surfaceHover : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .help(pathCopied ? "Path copied" : "More")
        .accessibilityLabel("More")
    }
}
