# Pasted Images, Auto-End, and "Identifying…" Speakers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Paste images into meeting notes (shown inline, saved as PNG plus a Markdown link). Stop a recording automatically after the meeting app lets go of the mic. Show "Identifying…" for lines without a speaker, then give leftovers a Speaker N when the recording stops.

**Architecture:**
- Pure logic goes in `OatnoteCore` with Swift Testing tests: image-link parsing, attachment files, the meeting-end state machine and the leftover-speaker fill.
- AppKit and SwiftUI glue goes in the `Oatnote` target: editor attachments, Preview images, the floating countdown pill, labels and settings.

**Tech Stack:** Swift 6, SwiftUI with AppKit `NSTextView` (TextKit 1), Core Audio process list, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-29-images-autoend-identifying-design.md`

## Global Constraints

- Never use middle dots or bullet dots to separate inline UI text; use separate lines, commas or plain words.
- Images live at `<notes folder>/attachments/<meeting UUID>-<8 lowercase hex chars>.png`. The note line is `![](attachments/<file>.png)`.
- Inline editor images: width at most the editor width, height at most 360 pt, aspect ratio kept.
- Auto-end:
  - Polled every 1 s while recording. An app is armed after being seen on the mic for ≥ 2 s.
  - After 3 s with every armed app released, the countdown starts and runs for 15 s.
  - Setting key `oatnote.autoStopOnMeetingEnd`, default `true`. Settings title "Stop recording when the meeting ends".
- Pill copy: title "Meeting ended", subtitle "Stopping in Ns", buttons "Keep recording" and "Stop now".
- The live label for an unidentified "Others" line is `Identifying…` (with a real ellipsis character), in muted styling, only when speaker identification is on.
- Lines without a speaker at stop get `speakerID` `speaker-N` and `speakerName` `Speaker N`.
- Build and test: `swift test`. App: `./scripts/build-app.sh release`, then `codesign --verify --deep --strict dist/Oatnote.app`.
- Never kill or replace a running Oatnote that is recording. Check before installing.

## Review Focus

1. **Pasting text still pastes text.**
   - A copied Finder file provides both a file URL and an icon TIFF. Text copied from a browser carries rich types.
   - Only real image content becomes an attachment, and only image files become images. Test: `NotePasteboard` classification in Task 2.
2. **Images survive edits elsewhere in the notes.** Re-highlighting on every keystroke uses `setAttributes` over the full range and must not drop the attachment. Manual check in Task 2, step 6.
3. **The editor round trip doesn't change the saved text.** Loading notes that contain `![](attachments/x.png)` and saving without edits gives byte-identical Markdown, including when the image file is missing (it then shows as plain link text). Test: `noteImageLinksRoundTrip` in Task 1.
4. **A brief Teams mic blip doesn't end the recording.** Switching devices can release the mic for a second or two. Test: `meetingEndIgnoresShortRelease` in Task 3.
5. **Manual recordings never auto-stop.** Test: `meetingEndNeverArmsWithoutApp` in Task 3.

---

### Task 1: Core image links and attachment files

**Files:**
- Create: `Sources/OatnoteCore/Storage/NoteImages.swift`
- Modify: `Sources/OatnoteCore/Storage/TranscriptStore.swift` (new methods)
- Test: `Tests/OatnoteCoreTests/OatnoteCoreTests.swift`

**Interfaces:**
- Produces:
  - `public enum NoteImageLinks { public static func matches(in text: String) -> [NoteImageLink] }`
  - `public struct NoteImageLink: Equatable, Sendable { public let range: NSRange; public let markdown: String; public let path: String }`
  - Regex `!\[[^\]\n]*\]\(([^)\s]+)\)`; ranges are UTF-16 `NSRange`.
  - `TranscriptStore.attachmentsDirectory: URL`, which is `directory/attachments`.
  - `TranscriptStore.saveAttachment(pngData: Data, meetingID: UUID) throws -> String`
    - Creates the folder, writes the file atomically and returns the relative path `attachments/<id>-<hex8>.png`.
  - `TranscriptStore.deleteAttachments(for meetingID: UUID)` removes `attachments/<uuidString>-*.png`. It never throws.

- [ ] **Step 1: Write failing tests**

```swift
@Test func noteImageLinksFindsLinks() {
    let text = "Intro\n![](attachments/a.png)\nmid ![slide](attachments/b c.png) ![x](attachments/c.png)"
    let links = NoteImageLinks.matches(in: text)
    #expect(links.map(\.path) == ["attachments/a.png", "attachments/c.png"])  // space breaks a link
    #expect((text as NSString).substring(with: links[0].range) == "![](attachments/a.png)")
}

@Test func noteImageLinksRoundTrip() throws {
    // Replacing each link with its own markdown is the identity; guards the editor serializer contract.
    let text = "a ![](attachments/x.png) b 🙂 ![](attachments/missing.png)"
    var rebuilt = text as NSString
    for link in NoteImageLinks.matches(in: text).reversed() {
        rebuilt = rebuilt.replacingCharacters(in: link.range, with: link.markdown) as NSString
    }
    #expect(rebuilt as String == text)
}

@Test func attachmentsSaveAndDeletePerMeeting() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = TranscriptStore(directory: dir)
    let a = UUID(), b = UUID()
    let pathA = try store.saveAttachment(pngData: Data([1, 2, 3]), meetingID: a)
    let pathB = try store.saveAttachment(pngData: Data([4]), meetingID: b)
    #expect(pathA.hasPrefix("attachments/\(a.uuidString)-") && pathA.hasSuffix(".png"))
    #expect(try Data(contentsOf: dir.appendingPathComponent(pathA)) == Data([1, 2, 3]))
    store.deleteAttachments(for: a)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(pathA).path))
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(pathB).path))
}
```

- [ ] **Step 2:** Run `swift test --filter "noteImage|attachments"`. Expected: the tests fail to compile, because the types are missing.
- [ ] **Step 3:** Implement the interfaces above.
- [ ] **Step 4:** Run `swift test --filter "noteImage|attachments"`. Expected: 3 pass.
- [ ] **Step 5:** Wire `deleteAttachments(for: record.id)` into `AppState.deleteMeeting` after `store.delete`. Add `AppState.saveNoteImage(_ png: Data, meetingID: UUID) -> String?`, which returns nil and sets `errorMessage` on failure. Run `swift build`. Commit with "feat: store pasted note images as attachments".

### Task 2: Inline images in the notes editor and Preview

**Files:**
- Modify: `Sources/Oatnote/Views/MarkdownNotesView.swift`
- Create: `Sources/Oatnote/Views/NotePasteboard.swift`, which holds the pasteboard classification and does no UI.
- Modify: `Sources/Oatnote/Views/LibraryView.swift:473` (live) and `:822` (saved) to pass the new parameters.
- Test: `Tests/OatnoteCoreTests/OatnoteCoreTests.swift` can't see the app target. Put the pure classification `NotePasteboard.classify(types:fileURLs:) -> NotePasteKind` in `OatnoteCore` (`Sources/OatnoteCore/Storage/NotePasteboard.swift`) instead, and keep the `NSPasteboard` reading in the app.

**Interfaces:**
- Consumes: `NoteImageLinks.matches`, `AppState.saveNoteImage`, `TranscriptStore.directory`.
- Produces:
  - `MarkdownNotesView` gains `var imageBaseURL: URL? = nil` and `var onPasteImage: ((Data) -> String?)? = nil`. With `onPasteImage == nil`, pasting behaves exactly as today.
  - `public enum NotePasteKind: Equatable { case imageData, imageFiles([URL]), text }`
  - `public static func classify(typeIdentifiers: [String], fileURLs: [URL]) -> NotePasteKind`
    - Returns `imageFiles` if any file URL's `UTType` conforms to `.image`. Returns `text` if there are file URLs but none is an image, or if a `public.utf8-plain-text` string type is present. Returns `imageData` if `public.png` or `public.tiff` is present. Otherwise `text`.

- [ ] **Step 1: Write failing test**

```swift
@Test func pasteClassification() {
    let png = URL(fileURLWithPath: "/tmp/shot.png"), pdf = URL(fileURLWithPath: "/tmp/a.pdf")
    #expect(NotePasteboard.classify(typeIdentifiers: ["public.png"], fileURLs: []) == .imageData)
    #expect(NotePasteboard.classify(typeIdentifiers: ["public.file-url", "public.tiff", "public.utf8-plain-text"], fileURLs: [png]) == .imageFiles([png]))
    #expect(NotePasteboard.classify(typeIdentifiers: ["public.file-url", "public.tiff", "public.utf8-plain-text"], fileURLs: [pdf]) == .text)
    #expect(NotePasteboard.classify(typeIdentifiers: ["public.html", "public.utf8-plain-text", "public.tiff"], fileURLs: []) == .text)
}
```

- [ ] **Step 2:** Run `swift test --filter pasteClassification`. Expected: compile failure.
- [ ] **Step 3:** Implement `NotePasteboard` in core. Then run `swift test --filter pasteClassification`. Expected: pass.
- [ ] **Step 4: Implement the editor in `MarkdownNotesView.swift`.**
  - `final class NoteImageAttachment: NSTextAttachment` stores `let markdown: String` and `let image: NSImage`.
  - `MarkdownTextView`:
    - `var imageBaseURL: URL?` and `var onPasteImage: ((Data) -> String?)?`.
    - `func loadMarkdown(_ text: String)` builds the attributed string. Each `NoteImageLink` whose file at `imageBaseURL/path` loads as an `NSImage` becomes one attachment character. Missing files stay as text.
    - `func markdownString() -> String` walks `textStorage` and replaces each `NoteImageAttachment` character with its `markdown`.
    - `override func paste(_:)` asks `NotePasteboard.classify`.
      - Images (PNG data via `NSBitmapImageRep`, or each image file's data converted to PNG) go through `onPasteImage`, which returns a relative path. Insert `NoteImageAttachment`s through `shouldChangeText`, `textStorage.replaceCharacters` and `didChangeText`, so undo works.
      - Put each pasted image on its own line: add `\n` before it unless at a line start, and after it unless the next character is a newline.
      - For `.text`, call `super.paste`.
    - `func resizeAttachments(toWidth:)` sets each attachment's `bounds` to fit the width and 360 pt height with the aspect kept, then invalidates layout. Call it from `MarkdownEditorContainerView.layout()` when the width changes.
  - `MarkdownHighlighter.highlight` collects `.attachment` attributes before `setAttributes` and re-applies them after.
  - `MarkdownEditorContainerView.setText` uses `loadMarkdown`, and `Coordinator.textDidChange` publishes `markdownString()`. `updateNSView` compares `markdownString() != text`, not `string`. The placeholder hides when the text storage isn't empty.
  - Keep `isRichText = false`. If attachments don't render under it, set `isRichText = true` and `importsGraphics = false`, and make the `.text` paste path call `pasteAsPlainText(_:)`, so rich formatting never enters the notes.
- [ ] **Step 5: Preview.** In `MarkdownRenderedPreview`, a line that is exactly one image link (trimmed) renders `Image(nsImage:)`, resizable and `.scaledToFit()`, with `maxHeight: 360` and leading alignment, loaded from `imageBaseURL`. A missing file renders the raw line as text. `MarkdownNotesView` passes `imageBaseURL` down.
- [ ] **Step 6: Wire it up and check by hand.**
  - Live: `imageBaseURL: appState.store.directory`, with `onPasteImage` calling `appState.saveNoteImage(data, meetingID: activeRecordingID)`, or nil when there's no active ID.
  - Saved: the same, with `record.id`.
  - Run `swift build`.
  - Build the app (`./scripts/build-app.sh release`). If Oatnote isn't recording, install it. Then in a saved meeting's notes:
    1. Paste a screenshot (⌃⇧⌘4). It appears inline.
    2. Type text above it and bold a word. The image stays.
    3. Undo removes it.
    4. Paste text copied from Safari. It comes in as plain text.
    5. Copy a PDF in Finder and paste. Its name comes in as text.
    6. Reopen the meeting. The image is still there.
    7. The `.md` file has `![](attachments/…png)`.
    8. Preview shows the image.
- [ ] **Step 7:** Run `swift test`. Expected: everything passes. Commit with "feat: paste images into meeting notes".

### Task 3: Meeting-end watcher (core)

**Files:**
- Create: `Sources/OatnoteCore/Detection/MeetingEndWatcher.swift`
- Modify: `Sources/OatnoteCore/Detection/MeetingDetector.swift`. Turn `readCoreAudioProcesses()` into `public nonisolated static func activeAudioProcesses() -> [ActiveAudioProcess]`, keep the instance call site using it, and add `public static func meetingAppsUsingMic(_ processes: [ActiveAudioProcess], ownPID: pid_t = getpid()) -> Set<String>`. That returns the bundle IDs of `MeetingAppCatalog.match` processes with `isRunningInput`, excluding `ownPID`.
- Test: `Tests/OatnoteCoreTests/OatnoteCoreTests.swift`

**Interfaces:**
- Produces:
  - `public struct MeetingEndWatcher: Sendable { public init(armAfter: TimeInterval = 2, releaseGrace: TimeInterval = 3, countdown: TimeInterval = 15) }`
  - `public enum Decision: Equatable { case keepGoing, countdown(secondsLeft: Int), stop }`
  - `public mutating func update(activeApps: Set<String>, now: Date) -> Decision`
  - `public mutating func keepRecording()`, which clears armed apps, first-seen times and the release time.
- Semantics (from the spec):
  - Arm an app once it has been in `activeApps` continuously for at least `armAfter`. Nothing armed means `keepGoing`.
  - Any armed app in `activeApps` resets release.
  - If no armed app is active, release starts at the first such `now`. Before `releaseGrace` the result is `keepGoing`. After that it's `countdown(secondsLeft: ceil(releaseStart + releaseGrace + countdown - now))`, and `stop` once that reaches 0 or below.
  - A newly active unarmed app doesn't cancel the countdown until it arms.

- [ ] **Step 1: Write failing tests**

```swift
@Test func meetingEndCountsDownAndStops() {
    var w = MeetingEndWatcher(); let t0 = Date()
    func at(_ s: Double, _ apps: Set<String>) -> MeetingEndWatcher.Decision { w.update(activeApps: apps, now: t0 + s) }
    #expect(at(0, ["com.microsoft.teams2"]) == .keepGoing)
    #expect(at(3, ["com.microsoft.teams2"]) == .keepGoing)        // armed
    #expect(at(4, []) == .keepGoing)                               // release starts
    #expect(at(7, []) == .countdown(secondsLeft: 15))
    #expect(at(21.5, []) == .countdown(secondsLeft: 1))
    #expect(at(22, []) == .stop)
}

@Test func meetingEndIgnoresShortRelease() {
    var w = MeetingEndWatcher(); let t0 = Date()
    _ = w.update(activeApps: ["us.zoom.xos"], now: t0)
    _ = w.update(activeApps: ["us.zoom.xos"], now: t0 + 3)
    #expect(w.update(activeApps: [], now: t0 + 4) == .keepGoing)
    #expect(w.update(activeApps: ["us.zoom.xos"], now: t0 + 6) == .keepGoing)
    #expect(w.update(activeApps: [], now: t0 + 8) == .keepGoing)   // grace restarts
    #expect(w.update(activeApps: [], now: t0 + 10.5) == .keepGoing)
    #expect(w.update(activeApps: [], now: t0 + 11) == .countdown(secondsLeft: 15))
}

@Test func meetingEndNeverArmsWithoutApp() {
    var w = MeetingEndWatcher(); let t0 = Date()
    for s in stride(from: 0.0, to: 120, by: 1) { #expect(w.update(activeApps: [], now: t0 + s) == .keepGoing) }
    _ = w.update(activeApps: ["us.zoom.xos"], now: t0 + 120)
    #expect(w.update(activeApps: [], now: t0 + 121) == .keepGoing) // seen < 2 s, never armed
    #expect(w.update(activeApps: [], now: t0 + 200) == .keepGoing)
}

@Test func meetingEndKeepRecordingDisarms() {
    var w = MeetingEndWatcher(); let t0 = Date()
    _ = w.update(activeApps: ["us.zoom.xos"], now: t0); _ = w.update(activeApps: ["us.zoom.xos"], now: t0 + 3)
    _ = w.update(activeApps: [], now: t0 + 4)
    #expect(w.update(activeApps: [], now: t0 + 8) == .countdown(secondsLeft: 14))
    w.keepRecording()
    #expect(w.update(activeApps: [], now: t0 + 60) == .keepGoing)
}

@Test func meetingAppsUsingMicFiltersOwnAndNonMeeting() {
    let procs = [
        ActiveAudioProcess(pid: 10, bundleID: "com.microsoft.teams2", isRunningInput: true, isRunningOutput: true),
        ActiveAudioProcess(pid: 11, bundleID: "com.apple.VoiceMemos", isRunningInput: true, isRunningOutput: false),
        ActiveAudioProcess(pid: 12, bundleID: "us.zoom.xos", isRunningInput: false, isRunningOutput: true),
        ActiveAudioProcess(pid: 99, bundleID: "us.zoom.xos", isRunningInput: true, isRunningOutput: true),
    ]
    #expect(MeetingDetector.meetingAppsUsingMic(procs, ownPID: 99) == ["com.microsoft.teams2"])
}
```

(Check that the bundle IDs used exist in `MeetingAppCatalog`. Swap in catalog IDs if they don't.)

- [ ] **Step 2:** Run `swift test --filter meetingEnd`. Expected: compile failure.
- [ ] **Step 3:** Implement it.
- [ ] **Step 4:** Run `swift test --filter "meetingEnd|meetingApps"`. Expected: 5 pass.
- [ ] **Step 5:** Commit with "feat: watch for the meeting app releasing the mic".

### Task 4: Auto-end wiring, countdown pill and setting

**Files:**
- Modify: `Sources/Oatnote/AppState.swift`. Add the `FloatingWindowMode.meetingEnding` case. Add the setting, a `Keys.autoStopOnMeetingEnd` entry, a 1 s timer, and `keepRecordingAfterMeetingEnd()` and `stopAfterMeetingEnd()`.
- Modify: `Sources/Oatnote/FloatingPanel/FloatingWindowView.swift` (new `MeetingEndingPillView`) and `Sources/Oatnote/FloatingPanel/FloatingPanelController.swift` (size `NSSize(width: 330, height: 44)`, positioned like `.prompt`).
- Modify: `Sources/Oatnote/Views/SettingsView.swift`. Add a row in "Meeting detection" after "Detect active call apps", with detail "When Teams, Zoom or a browser call lets go of your mic, wait 15 seconds, then stop and save".

**Interfaces:**
- Consumes: `MeetingEndWatcher`, `MeetingDetector.activeAudioProcesses()`, `MeetingDetector.meetingAppsUsingMic(_:)`.
- Produces:
  - `public var autoStopOnMeetingEnd: Bool` (persisted, default `true`).
  - `public var meetingEndSecondsLeft: Int?`
  - `FloatingWindowMode.meetingEnding`

- [ ] **Step 1: Implement the timer.**
  - Start it when a session becomes active in `beginSession`, with a fresh `MeetingEndWatcher`. Invalidate it in `finishAndTeardown`.
  - On each tick, if `autoStopOnMeetingEnd` is on, read the processes off the main actor (`Task.detached`) and feed `update`.
    - `.countdown(n)`: set `meetingEndSecondsLeft = n` and `setFloatingMode(.meetingEnding)`. This shows even if the bubble is hidden.
    - `.keepGoing`: if `meetingEndSecondsLeft != nil`, clear it and call `updateFloatingBubbleVisibility()`.
    - `.stop`: clear it and call `stopRecording()`.
  - Turning the setting off mid-countdown clears it the same way.
  - `keepRecordingAfterMeetingEnd()` calls `watcher.keepRecording()`, clears the countdown and restores the bubble. `stopAfterMeetingEnd()` calls `stopRecording()`.
  - `updateFloatingBubbleVisibility()` must not replace `.meetingEnding` while `meetingEndSecondsLeft != nil`.
- [ ] **Step 2: Build the pill.** Follow `MeetingPromptPillView`'s style:
  - An icon circle using `phone.down.fill` on `actionDangerSubtle`.
  - Title "Meeting ended", and subtitle "Stopping in \(n)s" on its own line.
  - A secondary capsule button "Keep recording" and a red capsule button "Stop now".
- [ ] **Step 3:** Add the setting row, then run `swift build`.
- [ ] **Step 4: Manual check.**
  - Build. If Oatnote isn't recording, install it.
  - Start a recording while FaceTime or a test call holds the mic, or use `say` with the scratchpad EchoTest app, which shows as an input user but isn't in the catalog. Use a catalog app such as FaceTime or Teams.
  - Close the call. The pill appears about 3 s later and counts down from 15. Tests:
    1. **Keep recording** keeps the recording going.
    2. On a second run, the countdown stops and saves.
    3. A recording started by hand with no call app never shows the pill.
- [ ] **Step 5:** Run `swift test`, then commit with "feat: stop the recording when you leave the meeting".

### Task 5: "Identifying…" live label and Speaker N at stop

**Files:**
- Create: `Sources/OatnoteCore/Transcription/SpeakerFill.swift`
- Modify: `Sources/OatnoteCore/Models/MeetingTranscript.swift` (add `isAwaitingSpeaker`)
- Modify: `Sources/OatnoteCore/Transcription/RecordingSession.swift`. In `stop()`, after `stopCapturePipelineAndFlush` and before `record.endedAt`, when `shouldDiarize(.others)` is true, set `record.segments = SpeakerFill.fillingUnidentified(record.segments)`.
- Modify: `Sources/Oatnote/FloatingPanel/FloatingWindowView.swift`. Give `TranscriptRowView` `var isIdentifying: Bool = false`, and give `VolatileTranscriptRowView` `var isIdentifying: Bool = false`.
- Modify: `Sources/Oatnote/Views/LibraryView.swift` (live list, around line 515)
- Test: `Tests/OatnoteCoreTests/OatnoteCoreTests.swift`

**Interfaces:**
- Produces:
  - `TranscriptSegment.isAwaitingSpeaker: Bool`. It's true when `speaker == .others`, `speakerID` is nil or empty, and `speakerName` is nil or blank.
  - `public enum SpeakerFill { public static func fillingUnidentified(_ segments: [TranscriptSegment]) -> [TranscriptSegment] }`. It keeps order and changes only awaiting segments:
    - Each one takes the `speakerID` and `speakerName` of the identified `.others` segment whose `startOffset` is nearest. Ties go to the earlier one.
    - If no `.others` segment is identified, all of them get `speaker-(maxN+1)` and `Speaker (maxN+1)`. `maxN` is the largest N among the segments' `speakerID`s matching `speaker-N`, on either track, and 0 if there are none.

- [ ] **Step 1: Write failing tests**

```swift
@Test func speakerFillUsesNearestIdentified() {
    func seg(_ t: Double, _ id: String? = nil, _ name: String? = nil, _ track: TranscriptTrack = .others) -> TranscriptSegment {
        TranscriptSegment(speaker: track, speakerID: id, speakerName: name, text: "x", startOffset: t, endOffset: t + 1)
    }
    let filled = SpeakerFill.fillingUnidentified([
        seg(0, "speaker-2", "Speaker 2"), seg(5), seg(10, "voice-ab", "Taim Swid"), seg(7.5), seg(3, nil, nil, .you),
    ])
    #expect(filled[1].speakerName == "Speaker 2")      // 5 is 5 away from both 0 and 10: tie goes to the earlier line
    #expect(filled[3].speakerName == "Taim Swid")      // 7.5 nearer 10
    #expect(filled[4].speakerName == nil)              // You lines untouched
    #expect(filled.allSatisfy { !$0.isAwaitingSpeaker })
}

@Test func speakerFillCreatesNextNumberWhenNoneIdentified() {
    let segs = [
        TranscriptSegment(speaker: .you, speakerID: "speaker-3", speakerName: "Speaker 3", text: "a", startOffset: 0, endOffset: 1),
        TranscriptSegment(speaker: .others, text: "b", startOffset: 2, endOffset: 3),
        TranscriptSegment(speaker: .others, text: "c", startOffset: 4, endOffset: 5),
    ]
    let filled = SpeakerFill.fillingUnidentified(segs)
    #expect(filled[1].speakerID == "speaker-4" && filled[1].speakerName == "Speaker 4")
    #expect(filled[2].speakerID == "speaker-4")
}
```

- [ ] **Step 2:** Run `swift test --filter speakerFill`. Expected: compile failure.
- [ ] **Step 3:** Implement `isAwaitingSpeaker` and `SpeakerFill`, and wire them into `RecordingSession.stop()`. Not into `pause()`: a paused file may still say "Others" until stop.
- [ ] **Step 4:** Run `swift test --filter speakerFill`. Expected: 2 pass.
- [ ] **Step 5: Live labels.**
  - `TranscriptRowView` with `isIdentifying`:
    - The capsule shows `Identifying…` in `ZDS.textMuted` on `ZDS.surfaceMuted`.
    - There's no rename button and no popover; a plain capsule.
  - `VolatileTranscriptRowView(speaker: .others, …, isIdentifying:)` shows the same label.
  - In LibraryView's live list, pass `isIdentifying: appState.enableSpeakerDiarization && segment.isAwaitingSpeaker`, and the same for the volatile Others row.
  - Saved-meeting rows don't change.
  - Run `swift build`.
- [ ] **Step 6:** Run `swift test`. Expected: everything passes. Commit with "feat: show Identifying for unknown speakers and number leftovers at stop".

### Task 6: Ship locally

- [ ] **Step 1:** Run `swift test`, then `./scripts/build-app.sh release && codesign --verify --deep --strict dist/Oatnote.app`. Expected: all tests pass and the signature is valid.
- [ ] **Step 2:** Check whether Oatnote is recording, with the scratchpad `state` tool (`com.oatnote.app in: true` means it is). If it's idle, run `pkill -x Oatnote; ditto dist/Oatnote.app ~/Applications/Oatnote.app; rm -rf dist; open ~/Applications/Oatnote.app`. If it's recording, wait.
- [ ] **Step 3:** Run `git push origin main`. Don't release until the user asks.
