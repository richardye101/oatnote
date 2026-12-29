import Foundation

/// A Markdown image link found in note text, such as `![](attachments/<id>-<hex8>.png)`.
public struct NoteImageLink: Equatable, Sendable {
    /// UTF-16 range of the whole link within the scanned text.
    public let range: NSRange
    /// The exact link text, `![alt](path)`.
    public let markdown: String
    /// The relative path inside the parentheses.
    public let path: String
}

public enum NoteImageLinks {
    private static let regex = try! NSRegularExpression(pattern: #"!\[[^\]\n]*\]\(([^)\s]+)\)"#)

    public static func matches(in text: String) -> [NoteImageLink] {
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).map { match in
            NoteImageLink(
                range: match.range,
                markdown: nsText.substring(with: match.range),
                path: nsText.substring(with: match.range(at: 1))
            )
        }
    }
}
