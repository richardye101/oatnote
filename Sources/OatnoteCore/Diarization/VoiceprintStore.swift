import Foundation

public struct SavedVoiceprint: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var embedding: [Float]
    public var sampleDurationSeconds: Float
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        embedding: [Float],
        sampleDurationSeconds: Float = 3.0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.sampleDurationSeconds = sampleDurationSeconds
        self.updatedAt = updatedAt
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

    @discardableResult
    public func upsert(name: String, embedding: [Float], duration: Float = 3.0) throws -> SavedVoiceprint {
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

        if let index = all.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                && $0.embedding.count == normalized.count
        }) {
            var existing = all[index]
            var blended = [Float](repeating: 0, count: normalized.count)
            for i in 0..<normalized.count {
                blended[i] = 0.75 * existing.embedding[i] + 0.25 * normalized[i]
            }
            existing.name = trimmed
            existing.embedding = Self.l2Normalize(blended)
            existing.sampleDurationSeconds += max(1.0, duration)
            existing.updatedAt = Date()
            all[index] = existing
            try saveAll(all)
            return existing
        } else {
            // Remove any stale lower-dimension voiceprint with the same name when upgrading to neural embeddings.
            all.removeAll { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
            let created = SavedVoiceprint(
                name: trimmed,
                embedding: normalized,
                sampleDurationSeconds: max(1.0, duration)
            )
            all.append(created)
            try saveAll(all)
            return created
        }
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
