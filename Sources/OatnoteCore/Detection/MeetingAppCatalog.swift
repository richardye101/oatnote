import Foundation

public struct KnownMeetingApp: Sendable, Equatable {
    public let bundleID: String
    public let displayName: String
    public let isBrowser: Bool

    public init(bundleID: String, displayName: String, isBrowser: Bool) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.isBrowser = isBrowser
    }
}

public enum MeetingAppCatalog {
    public static let dedicatedApps: [KnownMeetingApp] = [
        KnownMeetingApp(bundleID: "us.zoom.xos", displayName: "Zoom", isBrowser: false),
        KnownMeetingApp(bundleID: "us.zoom.videomeetings", displayName: "Zoom", isBrowser: false),
        KnownMeetingApp(bundleID: "com.microsoft.teams2", displayName: "Microsoft Teams", isBrowser: false),
        KnownMeetingApp(bundleID: "com.microsoft.teams", displayName: "Microsoft Teams", isBrowser: false),
        KnownMeetingApp(bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack", isBrowser: false),
        KnownMeetingApp(bundleID: "com.hnc.Discord", displayName: "Discord", isBrowser: false),
        KnownMeetingApp(bundleID: "com.apple.FaceTime", displayName: "FaceTime", isBrowser: false),
        KnownMeetingApp(bundleID: "com.cisco.webexmeetingsapp", displayName: "Webex", isBrowser: false),
        KnownMeetingApp(bundleID: "com.webex.meetingmanager", displayName: "Webex", isBrowser: false),
        KnownMeetingApp(bundleID: "Cisco-Systems.Spark", displayName: "Webex", isBrowser: false),
        KnownMeetingApp(bundleID: "app.tuple.app", displayName: "Tuple", isBrowser: false),
        KnownMeetingApp(bundleID: "com.loom.desktop", displayName: "Loom", isBrowser: false),
        KnownMeetingApp(bundleID: "co.around.Around", displayName: "Around", isBrowser: false),
        KnownMeetingApp(bundleID: "com.gather.GatherV2", displayName: "Gather", isBrowser: false),
        KnownMeetingApp(bundleID: "com.pop.pop.app", displayName: "Pop", isBrowser: false),
        KnownMeetingApp(bundleID: "com.ringcentral.glip", displayName: "RingCentral", isBrowser: false),
        KnownMeetingApp(bundleID: "com.amazon.Amazon-Chime", displayName: "Amazon Chime", isBrowser: false),
        KnownMeetingApp(bundleID: "net.whatsapp.WhatsApp", displayName: "WhatsApp", isBrowser: false),
        KnownMeetingApp(bundleID: "com.skype.skype", displayName: "Skype", isBrowser: false)
    ]

    public static let browsers: [KnownMeetingApp] = [
        KnownMeetingApp(bundleID: "com.google.Chrome", displayName: "Google Chrome", isBrowser: true),
        KnownMeetingApp(bundleID: "com.google.Chrome.canary", displayName: "Chrome Canary", isBrowser: true),
        KnownMeetingApp(bundleID: "company.thebrowser.Browser", displayName: "Arc", isBrowser: true),
        KnownMeetingApp(bundleID: "com.apple.Safari", displayName: "Safari", isBrowser: true),
        KnownMeetingApp(bundleID: "com.brave.Browser", displayName: "Brave", isBrowser: true),
        KnownMeetingApp(bundleID: "com.microsoft.edgemac", displayName: "Microsoft Edge", isBrowser: true),
        KnownMeetingApp(bundleID: "org.mozilla.firefox", displayName: "Firefox", isBrowser: true),
        KnownMeetingApp(bundleID: "app.zen-browser.zen", displayName: "Zen Browser", isBrowser: true),
        KnownMeetingApp(bundleID: "com.vivaldi.Vivaldi", displayName: "Vivaldi", isBrowser: true),
        KnownMeetingApp(bundleID: "com.operasoftware.Opera", displayName: "Opera", isBrowser: true),
        KnownMeetingApp(bundleID: "ai.perplexity.comet", displayName: "Comet", isBrowser: true),
        KnownMeetingApp(bundleID: "com.openai.atlas", displayName: "Atlas", isBrowser: true)
    ]

    public static let allApps: [KnownMeetingApp] = dedicatedApps + browsers

    private static let byBundleID: [String: KnownMeetingApp] = Dictionary(
        uniqueKeysWithValues: allApps.map { ($0.bundleID.lowercased(), $0) }
    )

    public static func match(bundleID: String) -> KnownMeetingApp? {
        let lower = bundleID.lowercased()
        if let exact = byBundleID[lower] {
            return exact
        }
        // Match helper sub-processes (e.g., com.google.Chrome.helper.renderer, com.microsoft.teams2.helper)
        for app in allApps {
            let prefix = app.bundleID.lowercased() + "."
            if lower.hasPrefix(prefix) {
                return app
            }
        }
        return nil
    }

    /// Extracts a video-meeting URL from calendar event fields (URL, location, notes).
    public static func extractMeetingURL(from texts: [String?]) -> String? {
        let patterns = [
            #"https?://([a-z0-9-]+\.)?zoom\.us/(j|my|w)/[^\s<>")\]]+"#,
            #"https?://meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}[^\s<>")\]]*"#,
            #"https?://teams\.microsoft\.com/l/meetup-join/[^\s<>")\]]+"#,
            #"https?://teams\.live\.com/meet/[^\s<>")\]]+"#,
            #"https?://([a-z0-9-]+\.)?webex\.com/(meet|join|wbxmjs)[^\s<>")\]]+"#,
            #"https?://whereby\.com/[^\s<>")\]]+"#,
            #"https?://([a-z0-9-]+\.)?gather\.town/app/[^\s<>")\]]+"#,
            #"https?://app\.slack\.com/huddle/[^\s<>")\]]+"#,
            #"https?://chime\.aws/[^\s<>")\]]+"#,
            #"https?://cal\.com/video/[^\s<>")\]]+"#,
            #"https?://meet\.jit\.si/[^\s<>")\]]+"#,
            #"https?://([a-z0-9-]+\.)?around\.co/[^\s<>")\]]+"#,
            #"https?://facetime\.apple\.com/join[^\s<>")\]]+"#
        ]

        for case let text? in texts where !text.isEmpty {
            let nsText = text as NSString
            let range = NSRange(location: 0, length: nsText.length)
            for pattern in patterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                   let match = regex.firstMatch(in: text, range: range) {
                    return nsText.substring(with: match.range)
                }
            }
        }
        return nil
    }

    /// Infers a meeting platform name from a calendar event URL when no desktop app has claimed the mic yet.
    public static func platformName(fromURL urlString: String?) -> String? {
        guard let lower = urlString?.lowercased(), !lower.isEmpty else { return nil }
        if lower.contains("zoom.us") { return "Zoom" }
        if lower.contains("meet.google.com") { return "Google Meet" }
        if lower.contains("teams.microsoft.com") || lower.contains("teams.live.com") { return "Microsoft Teams" }
        if lower.contains("webex.com") { return "Webex" }
        if lower.contains("slack.com/huddle") { return "Slack Huddle" }
        if lower.contains("whereby.com") { return "Whereby" }
        if lower.contains("gather.town") { return "Gather" }
        if lower.contains("chime.aws") { return "Amazon Chime" }
        if lower.contains("facetime.apple.com") { return "FaceTime" }
        return nil
    }
}
