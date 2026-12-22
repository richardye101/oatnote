import OatnoteCore
import SwiftUI

extension AttributedString {
    /// Paints a background behind every search match. Display only: the underlying text is unchanged.
    mutating func highlightSearchMatches(of query: String, color: Color = ZDS.searchMatch) {
        let plain = String(characters)
        for match in TextSearch.ranges(of: query, in: plain) {
            let lowerOffset = plain.distance(from: plain.startIndex, to: match.lowerBound)
            let length = plain.distance(from: match.lowerBound, to: match.upperBound)
            let lower = characters.index(startIndex, offsetBy: lowerOffset)
            let upper = characters.index(lower, offsetBy: length)
            self[lower..<upper].backgroundColor = color
        }
    }

    static func highlighting(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.highlightSearchMatches(of: query)
        return attributed
    }
}
