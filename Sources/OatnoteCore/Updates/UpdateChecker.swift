import Foundation
import OSLog

public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(parsing raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
            .split(separator: "-", maxSplits: 1)
            .first
            .map(String.init) ?? ""
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct AppRelease: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let zipAssetURL: URL?
    public let zipAssetAPIURL: URL?
    public let publishedAt: Date?

    public init(
        tagName: String,
        version: SemanticVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        zipAssetURL: URL?,
        zipAssetAPIURL: URL?,
        publishedAt: Date?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.zipAssetURL = zipAssetURL
        self.zipAssetAPIURL = zipAssetAPIURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckOutcome: Equatable, Sendable {
    case upToDate(current: SemanticVersion)
    case updateAvailable(AppRelease)
    case failed(String)
}

/// Checks GitHub Releases for `richardye101/oatnote` and supports one-click in-place `.app` updates.
/// Works unauthenticated for public repos, and automatically falls back to local `gh` CLI auth
/// when checking a private repository.
public actor UpdateChecker {
    public static let defaultRepoOwner = "richardye101"
    public static let defaultRepoName = "oatnote"

    private let logger = Logger(subsystem: "com.oatnote.app", category: "UpdateChecker")
    private let owner: String
    private let repo: String

    public init(owner: String = defaultRepoOwner, repo: String = defaultRepoName) {
        self.owner = owner
        self.repo = repo
    }

    public static var currentAppVersion: SemanticVersion {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        return SemanticVersion(parsing: short) ?? SemanticVersion(parsing: "0.1.0")!
    }

    public func checkForUpdate(currentVersion: SemanticVersion = UpdateChecker.currentAppVersion) async -> UpdateCheckOutcome {
        let endpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!

        do {
            // 1. Try unauthenticated GitHub Releases API (works for public repos)
            var (data, statusCode) = try await fetchJSON(url: endpoint, token: nil)

            // 2. If repo is private (404/401), try local `gh` CLI auth token
            if statusCode == 404 || statusCode == 401 {
                if let token = resolveLocalGitHubToken() {
                    (data, statusCode) = try await fetchJSON(url: endpoint, token: token)
                }
            }

            guard statusCode == 200 else {
                if statusCode == 404 {
                    return .failed("Release feed unavailable (if \(owner)/\(repo) is private, sign in with gh or make the repo public).")
                }
                return .failed("GitHub returned HTTP \(statusCode).")
            }

            guard let release = Self.parseReleaseJSON(data) else {
                return .failed("Could not parse latest GitHub release metadata.")
            }

            if release.version > currentVersion {
                logger.info("Update available: \(release.version.description, privacy: .public) (current \(currentVersion.description, privacy: .public))")
                return .updateAvailable(release)
            } else {
                return .upToDate(current: currentVersion)
            }
        } catch {
            logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            return .failed(error.localizedDescription)
        }
    }

    /// Downloads the release `.zip`, unpacks `Oatnote.app`, replaces the currently running `.app` bundle
    /// via a short detached shell helper, and relaunches the updated app.
    public func downloadAndInstall(release: AppRelease) async throws {
        let targetAppURL = Bundle.main.bundleURL
        guard targetAppURL.pathExtension == "app" else {
            throw NSError(
                domain: "OatnoteUpdate",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "In-place updates only work when running from Oatnote.app."]
            )
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw NSError(
                domain: "OatnoteUpdate",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Cannot write to \(parentDir.path). Download the update from GitHub instead."]
            )
        }

        let token = resolveLocalGitHubToken()
        let zipData: Data
        if let apiURL = release.zipAssetAPIURL, let token {
            zipData = try await downloadAsset(url: apiURL, token: token, acceptOctetStream: true)
        } else if let directURL = release.zipAssetURL {
            zipData = try await downloadAsset(url: directURL, token: nil, acceptOctetStream: false)
        } else {
            throw NSError(
                domain: "OatnoteUpdate",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "No macOS .zip asset was found on release \(release.tagName)."]
            )
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oatnote-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let zipFile = stagingDir.appendingPathComponent("Oatnote.zip")
        try zipData.write(to: zipFile, options: .atomic)

        let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        // Extract preserving macOS bundle metadata and signature
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipFile.path, unpackDir.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw NSError(
                domain: "OatnoteUpdate",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Could not extract the downloaded Oatnote update archive."]
            )
        }

        let unpackedApp = unpackDir.appendingPathComponent("Oatnote.app")
        guard FileManager.default.fileExists(atPath: unpackedApp.path) else {
            throw NSError(
                domain: "OatnoteUpdate",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Downloaded archive did not contain Oatnote.app."]
            )
        }

        // Launch a detached shell helper that waits for this PID to exit, swaps Oatnote.app atomically,
        // strips quarantine, cleans up staging, and reopens the updated Oatnote.app.
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(targetAppURL.path)"
        /usr/bin/ditto "\(unpackedApp.path)" "\(targetAppURL.path)"
        /usr/bin/xattr -dr com.apple.quarantine "\(targetAppURL.path)" 2>/dev/null || true
        /usr/bin/open "\(targetAppURL.path)"
        rm -rf "\(stagingDir.path)"
        """

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script]
        try helper.run()
    }

    public static func parseReleaseJSON(_ data: Data) -> AppRelease? {
        struct RawAsset: Decodable {
            let name: String
            let url: String
            let browser_download_url: String
        }
        struct RawRelease: Decodable {
            let tag_name: String
            let name: String?
            let body: String?
            let html_url: String
            let published_at: String?
            let assets: [RawAsset]?
        }

        guard let raw = try? JSONDecoder().decode(RawRelease.self, from: data),
              let version = SemanticVersion(parsing: raw.tag_name),
              let htmlURL = URL(string: raw.html_url) else {
            return nil
        }

        let zipAsset = (raw.assets ?? []).first { $0.name.lowercased().hasSuffix(".zip") }
        let iso = ISO8601DateFormatter()
        let published = raw.published_at.flatMap { iso.date(from: $0) }

        return AppRelease(
            tagName: raw.tag_name,
            version: version,
            title: (raw.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? raw.name!
                : "Oatnote \(raw.tag_name)",
            notes: raw.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            htmlURL: htmlURL,
            zipAssetURL: zipAsset.flatMap { URL(string: $0.browser_download_url) },
            zipAssetAPIURL: zipAsset.flatMap { URL(string: $0.url) },
            publishedAt: published
        )
    }

    private func fetchJSON(url: URL, token: String?) async throws -> (Data, Int) {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Oatnote/\(Self.currentAppVersion.description)", forHTTPHeaderField: "User-Agent")
        if let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }

    private func downloadAsset(url: URL, token: String?, acceptOctetStream: Bool) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.setValue("Oatnote/\(Self.currentAppVersion.description)", forHTTPHeaderField: "User-Agent")
        if acceptOctetStream {
            req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        }
        if let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "OatnoteUpdate",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."]
            )
        }
        return data
    }

    private func resolveLocalGitHubToken() -> String? {
        let ghPaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        guard let gh = ghPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return nil
        }
        for args in [["auth", "token", "--user", owner], ["auth", "token"]] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: gh)
            proc.arguments = args
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    if let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !token.isEmpty {
                        return token
                    }
                }
            } catch {
                continue
            }
        }
        return nil
    }
}
