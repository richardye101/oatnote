import Foundation

/// A remembered person's voice. Keeps several samples, so the same voice on a different mic or
/// connection is still recognized; matching uses the closest sample. `embedding` is their average.
public struct SavedVoiceprint: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var embedding: [Float]
    public var samples: [[Float]]
    public var sampleDurationSeconds: Float
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        embedding: [Float],
        samples: [[Float]]? = nil,
        sampleDurationSeconds: Float = 3.0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.samples = samples ?? [embedding]
        self.sampleDurationSeconds = sampleDurationSeconds
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, embedding, samples, sampleDurationSeconds, updatedAt
    }

    /// Voiceprints saved before samples existed have only `embedding`, which becomes their one sample.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let embedding = try container.decode([Float].self, forKey: .embedding)
        self.embedding = embedding
        let decoded = try container.decodeIfPresent([[Float]].self, forKey: .samples) ?? []
        let valid = decoded.filter { $0.count == embedding.count && !$0.isEmpty }
        samples = valid.isEmpty && !embedding.isEmpty ? [embedding] : valid
        sampleDurationSeconds = try container.decodeIfPresent(Float.self, forKey: .sampleDurationSeconds) ?? 3.0
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// Distance to the closest sample.
    public func distance(to vector: [Float]) -> Float {
        samples.map { VoiceprintStore.cosineDistance($0, vector) }.min() ?? 2.0
    }
}

/// Persists locally learned on-device speaker voiceprints inside the user's Oatnote folder
/// so future meetings can automatically recognize returning teammates with zero cloud calls.
public final class VoiceprintStore: @unchecked Sendable {
    private let lock = NSLock()
    private var _directory: URL

    public var fileURL: URL {
        lock.withLock { _directory.appendingPathComponent("voiceprints.json") }
    }

    private var legacyFileURL: URL {
        lock.withLock { _directory.appendingPathComponent(".voiceprints.json") }
    }

    public init(directory: URL = TranscriptStore.defaultDirectory) {
        self._directory = directory
    }

    public func setDirectory(_ url: URL) {
        lock.withLock { _directory = url }
    }

    public func loadAll(matchingDimension dimension: Int? = nil) -> [SavedVoiceprint] {
        let url = fileURL
        let legacyURL = legacyFileURL
        // Automatically migrate legacy hidden .voiceprints.json if present
        if !FileManager.default.fileExists(atPath: url.path),
           FileManager.default.fileExists(atPath: legacyURL.path) {
            try? FileManager.default.moveItem(at: legacyURL, to: url)
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([SavedVoiceprint].self, from: data) else {
            return []
        }
        return decoded
            .filter { vp in
                guard !vp.embedding.isEmpty else { return false }
                if let dimension { return vp.embedding.count == dimension }
                return true
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func saveAll(_ voiceprints: [SavedVoiceprint]) throws {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(voiceprints)
        try data.write(to: url, options: .atomic)
    }

    /// The most samples kept per person. The oldest is dropped when a new one arrives.
    public static let maxSamples = 8
    /// A correction takes back only a sample this close to the speaker's voice: in practice, the very
    /// sample an earlier rename of the same speaker taught. Similar samples are left alone.
    public static let correctionRadius: Float = 0.0005

    @discardableResult
    public func upsert(name: String, embedding: [Float], duration: Float = 3.0) throws -> SavedVoiceprint {
        try learn(name: name, embedding: embedding, duration: duration, correcting: nil)
    }

    /// Remembers `embedding` as one more sample of `name`'s voice.
    ///
    /// When the speaker had been matched to a different saved voice (`correcting`), only the sample
    /// that is this speaker's own voice (taught by an earlier rename) is taken back, so a mistaken
    /// rename can be undone without disturbing that person's other samples. A voice left with no
    /// samples is forgotten.
    @discardableResult
    public func learn(
        name: String,
        embedding: [Float],
        duration: Float = 3.0,
        correcting wrongVoiceprintID: String?
    ) throws -> SavedVoiceprint {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !embedding.isEmpty else {
            throw NSError(
                domain: "OatnoteVoiceprint",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid speaker name or voiceprint embedding."]
            )
        }

        let normalized = Self.l2Normalize(embedding)
        var all = loadAll()

        if let wrongVoiceprintID,
           let wrongIndex = all.firstIndex(where: { $0.id == wrongVoiceprintID }),
           all[wrongIndex].name.caseInsensitiveCompare(trimmed) != .orderedSame,
           all[wrongIndex].embedding.count == normalized.count {
            var wrong = all[wrongIndex]
            wrong.samples.removeAll { Self.cosineDistance($0, normalized) < Self.correctionRadius }
            if wrong.samples.isEmpty {
                all.remove(at: wrongIndex)
            } else {
                wrong.embedding = Self.mean(of: wrong.samples)
                wrong.updatedAt = Date()
                all[wrongIndex] = wrong
            }
        }

        let learned: SavedVoiceprint
        if let index = all.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                && $0.embedding.count == normalized.count
        }) {
            var existing = all[index]
            existing.samples.append(normalized)
            if existing.samples.count > Self.maxSamples {
                existing.samples.removeFirst(existing.samples.count - Self.maxSamples)
            }
            existing.name = trimmed
            existing.embedding = Self.mean(of: existing.samples)
            existing.sampleDurationSeconds += max(1.0, duration)
            existing.updatedAt = Date()
            all[index] = existing
            learned = existing
        } else {
            // Remove any stale lower-dimension voiceprint with the same name when upgrading to neural embeddings.
            all.removeAll { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
            learned = SavedVoiceprint(
                name: trimmed,
                embedding: normalized,
                sampleDurationSeconds: max(1.0, duration)
            )
            all.append(learned)
        }
        try saveAll(all)
        return learned
    }

    /// The normalized average of `vectors`.
    public static func mean(of vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        var sum = [Float](repeating: 0, count: first.count)
        for vector in vectors where vector.count == first.count {
            for i in 0..<first.count { sum[i] += vector[i] }
        }
        return l2Normalize(sum)
    }

    public func delete(id: String) throws {
        var all = loadAll()
        all.removeAll { $0.id == id }
        try saveAll(all)
    }

    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 1e-6 else { return vector }
        return vector.map { $0 / norm }
    }

    public static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 2.0 }
        var dot: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
        }
        return max(0, 1.0 - dot)
    }
}
