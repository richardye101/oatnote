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

    /// A one-line summary of notes for a collapsed header: the first line with text once image
    /// links are taken out, or "1 image" / "N images" when the notes hold only pictures.
    public static func previewLine(of notes: String) -> String? {
        var imageCount = 0
        for line in notes.components(separatedBy: .newlines) {
            let links = matches(in: line)
            imageCount += links.count
            var text = line as NSString
            for link in links.reversed() { text = text.replacingCharacters(in: link.range, with: "") as NSString }
            let words = (text as String).split(whereSeparator: \.isWhitespace)
            if !words.isEmpty { return words.joined(separator: " ") }
        }
        switch imageCount {
        case 0: return nil
        case 1: return "1 image"
        default: return "\(imageCount) images"
        }
    }
}
