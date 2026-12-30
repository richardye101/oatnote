import AVFoundation
import CoreAudio
import Foundation
import OatnoteCore
import Testing

@Suite("OatnoteCore Tests")
struct OatnoteCoreTests {

    @Test("Markdown serialization and parsing round-trips cleanly")
    func markdownRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_766_070_000)
        let end = start.addingTimeInterval(185)
        let original = MeetingRecord(
            title: "Q4 Roadmap: \"Launch\" Plan",
            startedAt: start,
            endedAt: end,
            durationSeconds: 185,
            notes: "- Ship local transcripts\n\n## Action items\n- [ ] Test subheadings inside notes\n\n### Follow-ups\n- Keep everything on disk",
            segments: [
                TranscriptSegment(speaker: .others, text: "Sounds good, let's test the tap.", startOffset: 24, endOffset: 27),
                TranscriptSegment(speaker: .you, text: "Welcome everyone to the sync.", startOffset: 5, endOffset: 8)
            ],
            detectedApp: "Zoom",
            calendarEventTitle: "Q4 Roadmap: \"Launch\" Plan",
            attendees: ["Alex Chen", "Jordan Patel"],
            meetingURL: "https://zoom.us/j/123456789",
            isUnread: true
        )

        let markdown = TranscriptStore.serializeMarkdown(original)
        #expect(markdown.contains("- **[00:05] You:** Welcome everyone to the sync."))
        #expect(markdown.contains("- **[00:24] Others:** Sounds good, let's test the tap."))

        let parsed = try #require(TranscriptStore.parseMarkdown(markdown))
        #expect(parsed.id == original.id)
        #expect(parsed.title == original.title)
        #expect(parsed.notes == original.notes)
        #expect(parsed.detectedApp == "Zoom")
        #expect(parsed.attendees == ["Alex Chen", "Jordan Patel"])
        #expect(parsed.meetingURL == "https://zoom.us/j/123456789")
        #expect(parsed.isUnread == true)
        #expect(parsed.segments.count == 2)
        // Chronological order preserved
        #expect(parsed.segments[0].speaker == .you)
        #expect(parsed.segments[0].startOffset == 5)
        #expect(parsed.segments[1].speaker == .others)
        #expect(parsed.segments[1].startOffset == 24)
    }

    @Test("TranscriptStore saves, reloads, and avoids filename collisions")
    func storePersistenceAndCollisions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oatnote-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = TranscriptStore(directory: tempDir)
        let now = Date(timeIntervalSince1970: 1_766_070_000)

        let first = MeetingRecord(title: "Weekly Standup", startedAt: now, notes: "First run")
        let second = MeetingRecord(title: "Weekly Standup", startedAt: now, notes: "Second run")

        let url1 = try store.save(first)
        let url2 = try store.save(second)

        #expect(url1 != url2)
        #expect(url1.lastPathComponent.hasSuffix(" Weekly Standup.md"))
        #expect(url2.lastPathComponent.hasSuffix(" Weekly Standup (2).md"))

        // Re-saving the same meeting keeps its file instead of picking a new suffix.
        var firstSaved = first
        firstSaved.fileURL = url1
        #expect(try store.save(firstSaved) == url1)

        let loaded = try store.loadAll()
        #expect(loaded.count == 2)
        #expect(Set(loaded.map(\.notes)) == ["First run", "Second run"])
    }

    @Test("TranscriptStore renames files to match edited titles and migrates old names")
    func storeRenamesFilesWithTitle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oatnote-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = TranscriptStore(directory: tempDir)
        let now = Date(timeIntervalSince1970: 1_766_070_000)

        var record = MeetingRecord(title: "Meeting (Dec 19, 4:12 AM)", startedAt: now, notes: "n")
        record.fileURL = try store.save(record)
        #expect(record.fileURL!.lastPathComponent.hasSuffix(" Meeting (Dec 19, 4-12 AM).md"))

        // Editing the title renames the file and removes the old one.
        let oldURL = record.fileURL!
        record.title = "AIOS Standup / Planning"
        let renamed = try store.save(record)
        #expect(renamed.lastPathComponent.hasSuffix(" AIOS Standup - Planning.md"))
        #expect(!FileManager.default.fileExists(atPath: oldURL.path))
        #expect(FileManager.default.fileExists(atPath: renamed.path))

        // A stale copy that still points at the old path lands on the renamed file, not a duplicate.
        var stale = record
        stale.fileURL = oldURL
        #expect(try store.save(stale) == renamed)

        // Files saved under an older naming scheme are renamed when the library loads.
        let legacy = tempDir.appendingPathComponent("2026-12-19_04-12_meeting-dec-19-4-12-am.md")
        var legacyRecord = MeetingRecord(title: "Aslan KT", startedAt: now.addingTimeInterval(3600), notes: "kt")
        try TranscriptStore.serializeMarkdown(legacyRecord).write(to: legacy, atomically: true, encoding: .utf8)

        let loaded = try store.loadAll()
        #expect(loaded.count == 2)
        let migrated = try #require(loaded.first { $0.id == legacyRecord.id })
        #expect(migrated.fileURL!.lastPathComponent.hasSuffix(" Aslan KT.md"))
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        legacyRecord.fileURL = migrated.fileURL
        #expect(try store.save(legacyRecord) == migrated.fileURL)
    }

    @Test("SystemAudioTapCapture labels buffers with the device's real sample rate, not the tap's")
    func tapFormatUsesDeviceRate() throws {
        // Tap reports 48 kHz mono float, but a Bluetooth headset in call (HFP) mode runs the device at 16 kHz.
        var tap = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        let hfp = try #require(SystemAudioTapCapture.makeDeliveryFormat(tapFormat: tap, deviceSampleRate: 16_000))
        #expect(hfp.sampleRate == 16_000)
        #expect(hfp.channelCount == 1)
        #expect(hfp.commonFormat == .pcmFormatFloat32)

        let unknownRate = try #require(SystemAudioTapCapture.makeDeliveryFormat(tapFormat: tap, deviceSampleRate: nil))
        #expect(unknownRate.sampleRate == 48_000)
        tap.mSampleRate = 44_100
        #expect(SystemAudioTapCapture.makeDeliveryFormat(tapFormat: tap, deviceSampleRate: 0)?.sampleRate == 44_100)
    }

    @Test("SystemAudioTapCapture reads the tap's samples when the output device adds its own input stream first")
    func tapReadsTapStreamNotSubDeviceStream() throws {
        // With voice processing running, the built-in speakers expose a 6-channel input stream, and the
        // aggregate device lists it ahead of the tap: [speakers 6 ch, tap 1 ch].
        let frames = 512
        let speakerSamples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 6)
        let tapSamples = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { speakerSamples.deallocate(); tapSamples.deallocate() }
        speakerSamples.initialize(repeating: 0.9, count: frames * 6)
        tapSamples.initialize(repeating: 0.25, count: frames)

        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 6, mDataByteSize: UInt32(frames * 6 * 4), mData: speakerSamples)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: tapSamples)

        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(SystemAudioTapCapture.copyAudioBufferList(list.unsafePointer, format: format, bytesPerFrame: 4))
        #expect(buffer.frameLength == AVAudioFrameCount(frames))
        let samples = try #require(buffer.floatChannelData?[0])
        #expect(samples[0] == 0.25)
        #expect(samples[frames - 1] == 0.25)

        // The usual layout, tap only, still works.
        let tapOnly = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(tapOnly.unsafeMutablePointer) }
        tapOnly[0] = list[1]
        let plain = try #require(SystemAudioTapCapture.copyAudioBufferList(tapOnly.unsafePointer, format: format, bytesPerFrame: 4))
        #expect(plain.frameLength == AVAudioFrameCount(frames))
        #expect(plain.floatChannelData?[0][0] == 0.25)
    }

    @Test("Remembered voices keep several samples, load old files, and drop samples a rename corrects")
    func voiceprintSamplesAndCorrections() throws {
        func unit(_ i: Int, _ j: Int? = nil, mix: Float = 0) -> [Float] {
            var v = [Float](repeating: 0, count: 256)
            v[i] = 1
            if let j { v[j] = mix }
            return VoiceprintStore.l2Normalize(v)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oatnote-vp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // A file from before samples existed loads with its embedding as the one sample.
        let legacy = #"[{"id":"p1","name":"Parker","embedding":[\#((0..<256).map { $0 == 0 ? "1" : "0" }.joined(separator: ","))],"sampleDurationSeconds":3,"updatedAt":0}]"#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("voiceprints.json"))
        let store = VoiceprintStore(directory: dir)
        let parker = try #require(store.loadAll().first)
        #expect(parker.samples.count == 1)
        #expect(parker.distance(to: unit(0)) < 0.001)

        // Each new sample is kept, up to the limit, oldest dropped first.
        for i in 1...10 { try store.upsert(name: "Taim", embedding: unit(10, 10 + i, mix: 0.3)) }
        let taim = try #require(store.loadAll().first { $0.name == "Taim" })
        #expect(taim.samples.count == VoiceprintStore.maxSamples)
        #expect(taim.distance(to: unit(10, 20, mix: 0.3)) < 0.001)
        #expect(taim.distance(to: unit(10, 11, mix: 0.3)) > 0.001)

        // Parker's only sample is exactly what this speaker taught: renaming to Taim moves it, and Parker goes.
        try store.learn(name: "Taim", embedding: unit(0), correcting: "p1")
        #expect(store.loadAll().map(\.name) == ["Taim"])

        // A correction takes back only the sample this speaker taught, never similar ones.
        try store.upsert(name: "Mark", embedding: unit(30))
        try store.upsert(name: "Mark", embedding: unit(40, 41, mix: 0.05))
        try store.upsert(name: "Mark", embedding: unit(40, 41, mix: 0.1))
        let mark = try #require(store.loadAll().first { $0.name == "Mark" })
        try store.learn(name: "Jordan", embedding: unit(40, 41, mix: 0.1), correcting: mark.id)
        let corrected = try #require(store.loadAll().first { $0.name == "Mark" })
        #expect(corrected.samples.count == 2)
        #expect(corrected.distance(to: unit(40, 41, mix: 0.05)) < 0.001)
        // Renaming to the matched voice's own name corrects nothing.
        try store.learn(name: "Mark", embedding: unit(30, 31, mix: 0.1), correcting: corrected.id)
        #expect(store.loadAll().first { $0.name == "Mark" }?.samples.count == 3)
    }

    @Test("Speaker matching uses a saved voice's closest sample and tracks what the speaker sounded like")
    func clusterMatchesClosestSampleAndObserves() throws {
        func unit(_ i: Int, _ j: Int? = nil, mix: Float = 0) -> [Float] {
            var v = [Float](repeating: 0, count: 256)
            v[i] = 1
            if let j { v[j] = mix }
            return VoiceprintStore.l2Normalize(v)
        }
        let samples = [unit(0), unit(1)]
        var engine = SpeakerClusterEngine()
        engine.clusters = [
            SpeakerClusterEngine.Cluster(
                id: "vp-taim", name: "Taim", embedding: VoiceprintStore.mean(of: samples),
                isPermanent: true, sampleCount: 5, samples: samples
            )
        ]
        // Far from the average of the two samples, but right on the second one.
        let heard = unit(1, 2, mix: 0.2)
        #expect(engine.assign(embedding: heard, duration: 2.5)?.name == "Taim")
        let cluster = try #require(engine.clusters.first)
        #expect(cluster.observedCount == 1)
        #expect(VoiceprintStore.cosineDistance(try #require(cluster.observed), heard) < 0.001)
        #expect(cluster.embedding == VoiceprintStore.mean(of: samples))
    }

    @Test("MeetingVoiceStore saves, merges and deletes a meeting's speaker voices")
    func meetingVoiceStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oatnote-mv-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MeetingVoiceStore(directory: dir)
        let meeting = UUID()
        #expect(store.load(meeting).isEmpty)
        try store.merge(["speaker-1": MeetingVoice(embedding: [1, 0], sampleCount: 3)], into: meeting)
        try store.merge(["Taim": MeetingVoice(embedding: [0, 1], matchedVoiceprintID: "vp-1")], into: meeting)
        let voices = store.load(meeting)
        #expect(voices.count == 2)
        #expect(voices["speaker-1"]?.sampleCount == 3)
        #expect(voices["Taim"]?.matchedVoiceprintID == "vp-1")
        store.delete(meeting)
        #expect(store.load(meeting).isEmpty)
    }

    @Test("Echo cancellation runs for speakers and stays off for headphones")
    func echoCancellationFollowsOutput() {
        func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
        // MacBook speakers, and the built-in device when it can't say which jack is in use.
        #expect(MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: code("ispk")))
        #expect(MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: nil))
        // Headphones in the jack share the built-in device.
        #expect(!MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeBuiltIn, dataSource: code("hdpn")))
        // Display and AirPlay speakers.
        #expect(MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeHDMI, dataSource: nil))
        #expect(MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeDisplayPort, dataSource: nil))
        #expect(MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeAirPlay, dataSource: nil))
        // Bluetooth headphones and USB headsets.
        #expect(!MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeBluetooth, dataSource: nil))
        #expect(!MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeBluetoothLE, dataSource: nil))
        #expect(!MicrophoneCapture.outputCanEcho(transportType: kAudioDeviceTransportTypeUSB, dataSource: nil))
    }

    @Test("LocalTranscriber drops results that are only punctuation")
    func transcriberDropsPunctuationOnlyText() {
        #expect(LocalTranscriber.spokenText(".") == "")
        #expect(LocalTranscriber.spokenText("  ... ") == "")
        #expect(LocalTranscriber.spokenText("?!") == "")
        #expect(LocalTranscriber.spokenText("") == "")
        #expect(LocalTranscriber.spokenText(" Yeah. ") == "Yeah.")
        #expect(LocalTranscriber.spokenText("5.") == "5.")
    }

    @Test("TextSearch finds case and accent insensitive matches in transcript lines and notes")
    func textSearchMatches() {
        #expect(TextSearch.ranges(of: "debbie", in: "Debbie said hi to debbie").count == 2)
        #expect(TextSearch.ranges(of: "cafe", in: "Meet at the Café").count == 1)
        #expect(TextSearch.ranges(of: "  ", in: "anything").isEmpty)
        #expect(TextSearch.ranges(of: "aa", in: "aaaa").count == 2) // non-overlapping

        let start = Date(timeIntervalSince1970: 1_766_070_000)
        func seg(_ text: String, _ offset: TimeInterval) -> TranscriptSegment {
            TranscriptSegment(speaker: .others, text: text, startOffset: offset, endOffset: offset + 2,
                              timestamp: start.addingTimeInterval(offset))
        }
        let late = seg("Ping Debbie about the sprint", 90)
        let early = seg("Debbie joined late", 10)
        let other = seg("Nothing here", 30)
        let record = MeetingRecord(
            title: "Standup", startedAt: start,
            notes: "Follow up with debbie\n- debbie owns rollout", segments: [late, other, early]
        )

        #expect(TextSearch.matchingSegmentIDs(in: record, query: " debbie ") == [early.id, late.id])
        #expect(TextSearch.matchCount(of: "debbie", in: record.notes) == 2)
        #expect(TextSearch.matchingSegmentIDs(in: record, query: "").isEmpty)
    }

    @Test("EchoFilter drops mic lines that are speaker echoes of call audio and keeps real speech")
    func echoFilterDropsSpeakerEcho() throws {
        func seg(_ track: TranscriptTrack, _ text: String, _ start: Double, _ end: Double) -> TranscriptSegment {
            TranscriptSegment(speaker: track, text: text, startOffset: start, endOffset: end)
        }
        let system = [
            seg(.others, "Um, what I would like to do is more so focus on what you think you're doing well on, where you think you can improve.", 107, 114),
            seg(.others, "Because there's always a bunch of priorities that happen on client delivery.", 136, 140),
            seg(.others, "But it's like the more that I can understand like what the type of work you want to be doing, then I can try and position you for that, right?", 140, 146),
            seg(.others, "Yeah.", 69, 69.5),
        ]

        // Same words, slightly different recognition, a second apart: an echo.
        let echo = seg(.you, "Um, what I would like to do is Marshall focus on what you think you're doing well on, where you think you can improve.", 108, 115)
        #expect(EchoFilter.isEcho(echo, of: system))

        // One mic line covering two system lines is still an echo.
        let merged = seg(.you, "Because there's always a bunch of priorities that happen on client delivery, but it's like the more that I can understand like what the type of work you want to be doing, then I can try and position you for that.", 136, 146)
        #expect(EchoFilter.isEcho(merged, of: system))

        // Short echo right on top of the system line.
        #expect(EchoFilter.isEcho(seg(.you, "Yeah.", 70, 70.4), of: system))

        // The user's own speech, and the same words said much later, are kept.
        #expect(!EchoFilter.isEcho(seg(.you, "Yeah, Matt's great. I miss him.", 67, 69), of: system))
        #expect(!EchoFilter.isEcho(seg(.you, "Yeah.", 75, 75.4), of: system))
        #expect(!EchoFilter.isEcho(seg(.you, "Because there's always a bunch of priorities that happen on client delivery.", 200, 204), of: system))

        // System lines are never removed, and a whole record is cleaned in one pass.
        let cleaned = EchoFilter.removingEchoes(from: system + [echo, merged, seg(.you, "I miss him.", 69, 70)])
        #expect(cleaned.filter { $0.speaker == .others }.count == system.count)
        #expect(cleaned.filter { $0.speaker == .you }.map(\.text) == ["I miss him."])

        // Live preview text: the mic preview repeating the call preview is hidden.
        let othersLive = "So yeah, it's mainly just that, but um and I was talking to Parker and like basically we just need to show that all these machines that are available"
        #expect(EchoFilter.isEcho(text: othersLive, of: [othersLive]))
        #expect(EchoFilter.isEcho(text: "So yeah, it's mainly just that, but um", of: ["I actually know you don't have contact in that.", othersLive]))
        #expect(!EchoFilter.isEcho(text: "Sure, I can share the dashboard link after this.", of: [othersLive]))
        #expect(!EchoFilter.isEcho(text: othersLive, of: []))
    }

    @Test("MeetingAppCatalog matches dedicated apps, helper subprocesses, and video URLs")
    func catalogMatching() {
        #expect(MeetingAppCatalog.match(bundleID: "us.zoom.xos")?.displayName == "Zoom")
        #expect(MeetingAppCatalog.match(bundleID: "us.zoom.xos")?.isBrowser == false)
        #expect(MeetingAppCatalog.match(bundleID: "com.google.Chrome.helper.renderer")?.displayName == "Google Chrome")
        #expect(MeetingAppCatalog.match(bundleID: "com.google.Chrome.helper.renderer")?.isBrowser == true)
        #expect(MeetingAppCatalog.match(bundleID: "com.apple.Terminal") == nil)

        let meetURL = MeetingAppCatalog.extractMeetingURL(from: [
            nil,
            "Join here: https://meet.google.com/abc-defg-hij?authuser=0"
        ])
        #expect(meetURL == "https://meet.google.com/abc-defg-hij?authuser=0")

        let zoomURL = MeetingAppCatalog.extractMeetingURL(from: [
            "https://acme.zoom.us/j/9988776655"
        ])
        #expect(zoomURL == "https://acme.zoom.us/j/9988776655")
    }

    @Test("MeetingDetectionEvaluator debounces mic, avoids browser false positives, combines calendar, and honors snooze")
    func detectionHeuristics() throws {
        var evaluator = MeetingDetectionEvaluator()
        let config = MeetingDetectionConfig(
            detectCalendarEvents: true,
            detectMicrophoneApps: true,
            detectBrowserMicWithoutOutput: false,
            calendarLeadTimeSeconds: 120,
            micDebounceSeconds: 2,
            snoozeDurationSeconds: 900
        )
        let t0 = Date(timeIntervalSince1970: 1_766_070_000)

        // Browser mic WITHOUT output and WITHOUT calendar should NOT trigger
        let browserOnlyMic = [
            ActiveAudioProcess(pid: 500, bundleID: "com.google.Chrome", isRunningInput: true, isRunningOutput: false)
        ]
        #expect(evaluator.evaluate(processes: browserOnlyMic, calendarMeetings: [], config: config, ownPID: 1, now: t0) == nil)
        #expect(evaluator.evaluate(processes: browserOnlyMic, calendarMeetings: [], config: config, ownPID: 1, now: t0.addingTimeInterval(5)) == nil)

        // Dedicated app (Zoom) debounces for 2 seconds, then triggers
        let zoomMic = [
            ActiveAudioProcess(pid: 501, bundleID: "us.zoom.xos", isRunningInput: true, isRunningOutput: false)
        ]
        #expect(evaluator.evaluate(processes: zoomMic, calendarMeetings: [], config: config, ownPID: 1, now: t0) == nil)
        let zoomResult = evaluator.evaluate(processes: zoomMic, calendarMeetings: [], config: config, ownPID: 1, now: t0.addingTimeInterval(2.5))
        let zoomDetected = try #require(zoomResult)
        #expect(zoomDetected.reason == .meetingAppMic)
        #expect(zoomDetected.appName == "Zoom")

        // Combining active calendar event + Zoom mic merges into calendarAndMic with calendar title
        let calendarEvent = CalendarMeetingCandidate(
            eventID: "evt-1",
            title: "Design Review",
            startDate: t0.addingTimeInterval(60),
            endDate: t0.addingTimeInterval(1860),
            attendees: ["Sam"],
            meetingURL: "https://zoom.us/j/111222333"
        )
        let combinedResult = evaluator.evaluate(
            processes: zoomMic,
            calendarMeetings: [calendarEvent],
            config: config,
            ownPID: 1,
            now: t0.addingTimeInterval(3)
        )
        let combined = try #require(combinedResult)
        #expect(combined.reason == .calendarAndMic)
        #expect(combined.title == "Design Review")
        #expect(combined.attendees == ["Sam"])

        // Snoozing suppresses re-detection until snooze expires
        evaluator.snooze(combined, now: t0.addingTimeInterval(3), duration: 900)
        #expect(
            evaluator.evaluate(
                processes: zoomMic,
                calendarMeetings: [calendarEvent],
                config: config,
                ownPID: 1,
                now: t0.addingTimeInterval(100)
            ) == nil
        )
        // Own PID is always ignored
        let ownProcess = [
            ActiveAudioProcess(pid: 999, bundleID: "us.zoom.xos", isRunningInput: true, isRunningOutput: true)
        ]
        #expect(evaluator.evaluate(processes: ownProcess, calendarMeetings: [], config: config, ownPID: 999, now: t0.addingTimeInterval(1000)) == nil)
    }

    @Test("AudioLevelMeter and PCMBufferConverter process PCM buffers accurately")
    func audioMeterAndConverter() throws {
        let srcFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let dstFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))

        let silentBuffer = try #require(AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: 4800))
        silentBuffer.frameLength = 4800
        #expect(AudioLevelMeter.normalizedLevel(from: silentBuffer) == 0)

        let toneBuffer = try #require(AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: 4800))
        toneBuffer.frameLength = 4800
        let channels = try #require(toneBuffer.floatChannelData)
        for i in 0..<4800 {
            let sample = sin(2.0 * Float.pi * 440.0 * Float(i) / 48_000.0) * 0.25
            channels[0][i] = sample
            channels[1][i] = sample
        }
        let level = AudioLevelMeter.normalizedLevel(from: toneBuffer)
        #expect(level > 0.3 && level <= 1.0)

        let converter = PCMBufferConverter(targetFormat: dstFormat)
        let converted1 = try converter.convert(toneBuffer)
        let converted2 = try converter.convert(toneBuffer)
        #expect(converted1.format == dstFormat)
        #expect(converted2.format == dstFormat)
        // 4800 frames @ 48kHz = 0.1s -> 1600 frames @ 16kHz per buffer (first chunk has resampler priming latency)
        #expect(converted1.frameLength > 1000)
        #expect(converted2.frameLength >= 1500 && converted2.frameLength <= 1700)
        #expect(AudioLevelMeter.normalizedLevel(from: converted2) > 0.3)
    }

    @Test("Multi-speaker Markdown, SpeakerAlignment, and VoiceprintStore work end-to-end")
    func speakerDiarizationSupport() throws {
        // 1. Multi-speaker Markdown round-trip
        let start = Date(timeIntervalSince1970: 1_766_070_000)
        let record = MeetingRecord(
            title: "Architecture Chat",
            startedAt: start,
            segments: [
                TranscriptSegment(speaker: .you, text: "Let's walk through the rollout.", startOffset: 2, endOffset: 5),
                TranscriptSegment(speaker: .others, speakerID: "1", speakerName: "Alex Chen", text: "I can own the CoreML integration.", startOffset: 6, endOffset: 10),
                TranscriptSegment(speaker: .others, speakerID: "2", speakerName: "Speaker 2", text: "Sounds good to me.", startOffset: 11, endOffset: 13)
            ]
        )
        let md = TranscriptStore.serializeMarkdown(record)
        #expect(md.contains("- **[00:06] Alex Chen:** I can own the CoreML integration."))
        #expect(md.contains("- **[00:11] Speaker 2:** Sounds good to me."))

        let parsed = try #require(TranscriptStore.parseMarkdown(md))
        #expect(parsed.segments.count == 3)
        #expect(parsed.segments[0].speaker == .you)
        #expect(parsed.segments[1].displaySpeakerName == "Alex Chen")
        #expect(parsed.segments[2].displaySpeakerName == "Speaker 2")

        // 2. SpeakerAlignment overlap & nearest fallback
        let spans = [
            DiarizedSpan(speakerID: "spk-1", displayName: "Alex Chen", startOffset: 5.0, endOffset: 9.5),
            DiarizedSpan(speakerID: "spk-2", displayName: "Speaker 2", startOffset: 10.5, endOffset: 14.0)
        ]
        let overlapMatch = try #require(SpeakerAlignment.match(startOffset: 6.0, endOffset: 8.5, spans: spans))
        #expect(overlapMatch.displayName == "Alex Chen")
        let nearMatch = try #require(SpeakerAlignment.match(startOffset: 9.8, endOffset: 10.2, spans: spans))
        #expect(nearMatch.displayName == "Alex Chen" || nearMatch.displayName == "Speaker 2")

        // 3. VoiceprintStore save, blend, load, delete
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oatnote-vp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vpStore = VoiceprintStore(directory: tempDir)
        var embA = [Float](repeating: 0, count: 256)
        embA[0] = 1.0
        try vpStore.upsert(name: "Alex Chen", embedding: embA, duration: 4.0)
        #expect(vpStore.loadAll().count == 1)
        #expect(vpStore.loadAll().first?.name == "Alex Chen")

        var embB = [Float](repeating: 0, count: 256)
        embB[0] = 0.9
        embB[1] = 0.1
        let blended = try vpStore.upsert(name: "Alex Chen", embedding: embB, duration: 3.0)
        #expect(vpStore.loadAll().count == 1)
        #expect(blended.sampleDurationSeconds == 7.0)

        try vpStore.delete(id: blended.id)
        #expect(vpStore.loadAll().isEmpty)
    }

    @Test("SherpaNeuralDiarizer loads Reverb v1 and WeSpeaker ResNet152-LM and extracts 256D neural embeddings")
    func sherpaNeuralDiarizerLoadsAndExtracts() throws {
        #expect(SherpaNeuralDiarizer.isInstalled)
        let neural = try #require(SherpaNeuralDiarizer())
        #expect(neural.embeddingDimension == 256)

        // Generate 1.5s synthetic speech-like harmonic waveform at 16 kHz and verify neural embedding output
        let sampleCount = 24_000
        let samples: [Float] = (0..<sampleCount).map { i in
            let t = Float(i) / 16_000.0
            return 0.25 * sin(2 * .pi * 140 * t) + 0.15 * sin(2 * .pi * 280 * t) + 0.10 * sin(2 * .pi * 700 * t)
        }
        let embedding = try #require(neural.extractEmbedding(from: samples))
        #expect(embedding.count == 256)
        let norm = sqrt(embedding.reduce(0) { $0 + $1 * $1 })
        #expect(norm > 0.99 && norm < 1.01)
    }

    @Test("SpeakerClusterEngine avoids creating phantom speakers on short clips and consolidates drifted clusters")
    func speakerClusterAntiOverSegmentation() {
        var engine = SpeakerClusterEngine()

        func unitVec(_ index: Int, dim: Int = 256) -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            v[index] = 1.0
            return v
        }

        // First long clip creates Speaker 1
        let spk1 = engine.assign(embedding: unitVec(0), duration: 2.5)
        #expect(spk1?.name == "Speaker 1")
        #expect(engine.clusters.count == 1)

        // A short 0.8s clip with an orthogonal noisy embedding must NOT spawn Speaker 2
        let shortResult = engine.assign(embedding: unitVec(1), duration: 0.8, fallbackSpeaker: spk1)
        #expect(shortResult?.name == "Speaker 1")
        #expect(engine.clusters.count == 1)

        // A genuine second speaker speaking for >= 1.6s creates Speaker 2
        let spk2 = engine.assign(embedding: unitVec(1), duration: 2.4, fallbackSpeaker: spk1)
        #expect(spk2?.name == "Speaker 2")
        #expect(engine.clusters.count == 2)

        // Consolidating two drifted clusters merges the smaller one into the larger one
        var drifted = [Float](repeating: 0, count: 256)
        drifted[0] = 0.85
        drifted[2] = 0.5267
        engine.clusters.append(
            SpeakerClusterEngine.Cluster(
                id: "speaker-3",
                name: "Speaker 3",
                embedding: VoiceprintStore.l2Normalize(drifted),
                isPermanent: false,
                sampleCount: 1
            )
        )
        let remapped = engine.consolidateSimilarClusters()
        #expect(remapped["speaker-3"]?.id == "speaker-1")
        #expect(engine.clusters.count == 2)
    }

    @Test("SemanticVersion and UpdateChecker parse GitHub release metadata accurately")
    func updateCheckerParsing() throws {
        let v013 = try #require(SemanticVersion(parsing: "0.1.3"))
        let v014 = try #require(SemanticVersion(parsing: "v0.1.4"))
        let v020 = try #require(SemanticVersion(parsing: "v0.2.0-beta.1"))
        #expect(v013 < v014)
        #expect(v014 < v020)

        let json = """
        {
          "tag_name": "v0.1.4",
          "name": "Oatnote v0.1.4",
          "body": "Auto-update checker and sticky Notes bar.",
          "html_url": "https://github.com/richardye101/oatnote/releases/tag/v0.1.4",
          "published_at": "2026-12-21T17:00:00Z",
          "assets": [
            {
              "name": "Oatnote-v0.1.4-macOS-arm64.zip",
              "url": "https://api.github.com/repos/richardye101/oatnote/releases/assets/12345",
              "browser_download_url": "https://github.com/richardye101/oatnote/releases/download/v0.1.4/Oatnote-v0.1.4-macOS-arm64.zip"
            }
          ]
        }
        """.data(using: .utf8)!

        let release = try #require(UpdateChecker.parseReleaseJSON(json))
        #expect(release.version == v014)
        #expect(release.zipAssetURL?.lastPathComponent == "Oatnote-v0.1.4-macOS-arm64.zip")
        #expect(release.zipAssetAPIURL?.absoluteString.contains("/releases/assets/12345") == true)
    }

    /// Speech-like test signal: a voice with a pitch and harmonics, in syllables that switch on and
    /// off, over a little breath noise. Different pitches stand in for different talkers.
    private static func syllables(seconds: Double, seed: UInt64, pitch: Double = 140, activeFrom: [ClosedRange<Double>]) -> [Float] {
        var state = seed
        func random() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state >> 11) % 2000) / 1000 - 1
        }
        let rate = EchoSuppressor.sampleRate
        var phase = 0.0
        return (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            guard activeFrom.contains(where: { $0.contains(t) }) else { return 0 }
            // Pitch wanders a little, as in speech.
            phase += 2 * Double.pi * pitch * (1 + 0.05 * sin(2 * Double.pi * 1.3 * t + Double(seed))) / rate
            var voice = 0.0
            for h in 1...20 { voice += sin(Double(h) * phase) / Double(h) }
            let envelope = 0.5 + 0.5 * sin(2 * Double.pi * 4 * t + Double(seed))
            return Float(0.08 * voice * envelope) + 0.01 * random()
        }
    }

    private static func rms(_ x: ArraySlice<Float>) -> Float {
        sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1)))
    }

    /// Runs mic and reference through the suppressor in the chunk sizes and delivery lags of the
    /// real captures: the mic in 100 ms buffers arriving 50 ms late, the call audio in 10 ms buffers.
    private static func runSuppressor(mic: [Float], reference: [Float]) -> (EchoSuppressor, [Float]) {
        let suppressor = EchoSuppressor()
        let rate = EchoSuppressor.sampleRate
        let micChunk = 1600, refChunk = 160
        var output: [Float] = []
        var refPosition = 0
        var micPosition = 0
        while micPosition < mic.count {
            let micEnd = min(mic.count, micPosition + micChunk)
            let micArrival = Double(micEnd) / rate + 0.05
            while refPosition < reference.count, Double(refPosition + refChunk) / rate + 0.005 <= micArrival {
                let end = min(reference.count, refPosition + refChunk)
                suppressor.pushReference(Array(reference[refPosition..<end]), arrival: Double(end) / rate + 0.005 + 10)
                refPosition = end
            }
            output += suppressor.pushMicrophone(Array(mic[micPosition..<micEnd]), arrival: micArrival + 10)
            micPosition = micEnd
        }
        output += suppressor.flush()
        return (suppressor, output)
    }

    @Test("Echo suppressor passes the mic through untouched when no call audio plays")
    func echoSuppressorPassesThrough() {
        let mic = Self.syllables(seconds: 3, seed: 7, activeFrom: [0...3])
        let (_, output) = Self.runSuppressor(mic: mic, reference: [Float](repeating: 0, count: mic.count))
        #expect(output.count >= mic.count - 512)
        let hop = 256
        var maxError: Float = 0
        for i in hop..<(output.count - hop) { maxError = max(maxError, abs(output[i] - mic[i])) }
        #expect(maxError < 1e-4)
    }

    @Test("Echo suppressor removes the call's echo and keeps the user's voice")
    func echoSuppressorRemovesEcho() throws {
        let rate = EchoSuppressor.sampleRate
        let seconds = 20.0
        // The call talks most of the time; the user talks alone at 12-14 s and over the call at 16-18 s.
        let call = Self.syllables(seconds: seconds, seed: 1, pitch: 210, activeFrom: [0.5...11, 14.5...19.5])
        let user = Self.syllables(seconds: seconds, seed: 99, pitch: 115, activeFrom: [12...14, 16...18])
        let echoDelay = Int(0.08 * rate)
        var mic = [Float](repeating: 0, count: call.count)
        var noise: UInt64 = 5
        for i in 0..<mic.count {
            noise = noise &* 6364136223846793005 &+ 1442695040888963407
            let hiss = Float(Int64(bitPattern: noise >> 11) % 2000) / 1000 - 1
            let echo = i >= echoDelay ? 0.3 * call[i - echoDelay] : 0
            mic[i] = echo + user[i] + 0.001 * hiss
        }
        let (suppressor, output) = Self.runSuppressor(mic: mic, reference: call)
        let delay = try #require(suppressor.delaySeconds)
        #expect(abs(delay - 0.08 - 0.045) < 0.04)

        func segment(_ range: ClosedRange<Double>) -> (ArraySlice<Float>, ArraySlice<Float>) {
            let r = Int(range.lowerBound * rate)..<Int(range.upperBound * rate)
            return (mic[r], output[r])
        }
        // Echo alone, once the model has settled: at least 20 dB quieter.
        let (echoIn, echoOut) = segment(6...10)
        #expect(Self.rms(echoOut) < Self.rms(echoIn) * 0.1)
        // The user alone: nearly untouched.
        let (userIn, userOut) = segment(12.2...13.8)
        #expect(Self.rms(userOut) > Self.rms(userIn) * 0.8)
        // The user over the call: still clearly there.
        let (_, bothOut) = segment(16.2...17.8)
        let userOnly = user[Int(16.2 * rate)..<Int(17.8 * rate)]
        #expect(Self.rms(bothOut) > Self.rms(userOnly) * 0.4)
        print("delay", delay, "echo", Self.rms(echoIn), Self.rms(echoOut), "user", Self.rms(userIn), Self.rms(userOut), "both", Self.rms(userOnly), Self.rms(bothOut))
    }
}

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

@Test func deleteAttachmentsKeepsImagesOtherMeetingsReference() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = TranscriptStore(directory: dir)
    let a = UUID(), b = UUID()
    let shared = try store.saveAttachment(pngData: Data([1]), meetingID: a)
    let unshared = try store.saveAttachment(pngData: Data([2]), meetingID: a)
    let other = MeetingRecord(id: b, title: "B", startedAt: Date(), notes: "pasted ![](\(shared))")
    store.deleteAttachments(for: a, keeping: [other])
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(shared).path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(unshared).path))
}

@Test func pruneRemovesOnlyUnlinkedOldImages() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = TranscriptStore(directory: dir)
    let a = UUID()
    let linked = try store.saveAttachment(pngData: Data([1]), meetingID: a)
    let unlinked = try store.saveAttachment(pngData: Data([2]), meetingID: a)
    let fresh = try store.saveAttachment(pngData: Data([3]), meetingID: a)
    let mine = store.attachmentsDirectory.appendingPathComponent("diagram.png")
    try Data([4]).write(to: mine)
    // A note file links the first image; the parser never sees it, so links are read from raw text.
    try "not even frontmatter\n![](\(linked))\n".write(to: dir.appendingPathComponent("hand-written.md"), atomically: true, encoding: .utf8)
    let old = Date().addingTimeInterval(-3600)
    for path in [linked, unlinked] {
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: dir.appendingPathComponent(path).path)
    }
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: mine.path)

    let removed = store.pruneUnlinkedAttachments(olderThan: Date().addingTimeInterval(-600))

    #expect(removed == 1)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(linked).path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(unlinked).path))
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(fresh).path))
    #expect(FileManager.default.fileExists(atPath: mine.path))
}

@Test func notesPreviewSkipsImageLinks() {
    #expect(NoteImageLinks.previewLine(of: "![](attachments/a.png)\nneed to make this less busy\n") == "need to make this less busy")
    #expect(NoteImageLinks.previewLine(of: "\n  See ![](attachments/a.png) here  \nnext") == "See here")
    #expect(NoteImageLinks.previewLine(of: "![](attachments/a.png)\n\n![x](attachments/b.png)") == "2 images")
    #expect(NoteImageLinks.previewLine(of: "![](attachments/a.png)") == "1 image")
    #expect(NoteImageLinks.previewLine(of: "  \n ") == nil)
}

@Test func transcriptKeepsTrackAndVoiceThroughSaving() throws {
    let record = MeetingRecord(
        title: "Sync",
        startedAt: Date(timeIntervalSince1970: 1_766_070_000),
        segments: [
            // Your mic, matched to someone else's saved voice.
            TranscriptSegment(speaker: .you, speakerID: "vp-pahul", speakerName: "Pahul Hallan", text: "Mine.", startOffset: 1, endOffset: 2),
            // The call, renamed to You by mistake.
            TranscriptSegment(speaker: .others, speakerID: "vp-pahul", speakerName: "You", text: "Hers.", startOffset: 3, endOffset: 4),
            TranscriptSegment(speaker: .you, text: "Plain mic.", startOffset: 5, endOffset: 6),
            TranscriptSegment(speaker: .others, speakerID: "speaker-3", speakerName: "Speaker 3", text: "Someone.", startOffset: 7, endOffset: 8)
        ]
    )
    let md = TranscriptStore.serializeMarkdown(record)
    #expect(md.contains("- **[00:01] Pahul Hallan:** Mine."))
    #expect(md.contains("- **[00:05] You:** Plain mic.\n"))
    let parsed = try #require(TranscriptStore.parseMarkdown(md)).segments
    #expect(parsed.map(\.speaker) == [.you, .others, .you, .others])
    #expect(parsed.map(\.speakerID) == ["vp-pahul", "vp-pahul", nil, "speaker-3"])
    #expect(parsed.map(\.displaySpeakerName) == ["Pahul Hallan", "You", "You", "Speaker 3"])
    #expect(parsed.map(\.text) == ["Mine.", "Hers.", "Plain mic.", "Someone."])
    #expect(!TranscriptStore.serializeMarkdown(record, sourceMarkers: false).contains("<!--"))

    // Files written before the marker still read as they did.
    let legacy = TranscriptStore.parseMarkdown(md.replacingOccurrences(of: #" <!-- [^>]* -->"#, with: "", options: .regularExpression))
    #expect(legacy?.segments.map(\.speaker) == [.others, .you, .you, .others])
}

@Test func renameChangesOnlySameVoiceOnSameTrack() {
    let segments = [
        TranscriptSegment(speaker: .you, speakerID: "vp-pahul", speakerName: "Pahul Hallan", text: "a", startOffset: 1, endOffset: 2),
        TranscriptSegment(speaker: .others, speakerID: "vp-pahul", speakerName: "Pahul Hallan", text: "b", startOffset: 3, endOffset: 4),
        TranscriptSegment(speaker: .others, speakerID: "speaker-3", speakerName: "Pahul Hallan", text: "c", startOffset: 5, endOffset: 6),
        TranscriptSegment(speaker: .you, speakerID: "vp-pahul", speakerName: "Pahul Hallan", text: "d", startOffset: 7, endOffset: 8)
    ]
    let renamed = SpeakerRename.renaming(segments, track: .you, groupKey: "vp-pahul", to: "You")
    #expect(renamed.map(\.displaySpeakerName) == ["You", "Pahul Hallan", "Pahul Hallan", "You"])
    // Grouping stays as it was: renaming back finds the same lines.
    #expect(renamed.map(\.speakerID) == segments.map(\.speakerID))
    let back = SpeakerRename.renaming(renamed, track: .you, groupKey: "vp-pahul", to: "Pahul Hallan")
    #expect(back.map(\.displaySpeakerName) == segments.map(\.displaySpeakerName))
}

@Test func pasteClassification() {
    let png = URL(fileURLWithPath: "/tmp/shot.png"), pdf = URL(fileURLWithPath: "/tmp/a.pdf")
    func kind(_ t: [String], _ f: [URL] = [], _ text: String? = nil) -> NotePasteKind {
        NotePasteboard.classify(typeIdentifiers: t, fileURLs: f, plainText: text)
    }
    #expect(kind(["public.png"]) == .imageData)
    #expect(kind(["public.file-url", "public.tiff", "public.utf8-plain-text"], [png], "shot.png") == .imageFiles([png]))
    #expect(kind(["public.file-url", "public.tiff", "public.utf8-plain-text"], [pdf], "a.pdf") == .text)
    #expect(kind(["public.html", "public.utf8-plain-text", "public.tiff"], [], "A normal sentence here.") == .text)
    #expect(kind(["public.png", "public.utf8-plain-text"], [], "https://example.com/a.png") == .imageData)
    #expect(kind(["public.tiff", "public.utf8-plain-text"], [], "hello world") == .text)
    #expect(kind(["public.png"], [], nil) == .imageData)
}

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

@Test func speakerFillUsesNearestIdentified() {
    func seg(_ t: Double, _ id: String? = nil, _ name: String? = nil, _ track: TranscriptTrack = .others) -> TranscriptSegment {
        TranscriptSegment(speaker: track, speakerID: id, speakerName: name, text: "x", startOffset: t, endOffset: t + 1)
    }
    let filled = SpeakerFill.fillingUnidentified([
        seg(0, "speaker-2", "Speaker 2"), seg(5), seg(10, "voice-ab", "Taim Swid"), seg(7.5), seg(3, nil, nil, .you),
    ])
    #expect(filled[1].speakerName == "Speaker 2")
    #expect(filled[3].speakerName == "Taim Swid")
    #expect(filled[4].speakerName == nil)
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
