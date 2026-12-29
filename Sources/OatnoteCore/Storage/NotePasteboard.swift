import Foundation
import UniformTypeIdentifiers

public enum NotePasteKind: Equatable {
    case imageData
    case imageFiles([URL])
    case text
}

public enum NotePasteboard {
    /// Decides how a paste into the notes editor should be handled, from the pasteboard's
    /// type identifiers, any file URLs on it, and its plain text. Browsers put image data plus
    /// the image URL as plain text on "Copy Image", so a lone URL does not make it text.
    public static func classify(typeIdentifiers: [String], fileURLs: [URL], plainText: String?) -> NotePasteKind {
        let imageFiles = fileURLs.filter { url in
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
        }
        if !imageFiles.isEmpty { return .imageFiles(imageFiles) }
        if !fileURLs.isEmpty { return .text }
        guard typeIdentifiers.contains("public.png") || typeIdentifiers.contains("public.tiff") else { return .text }
        let trimmed = plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return .imageData }
        let lower = trimmed.lowercased()
        let isURL = (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
            && trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        return isURL ? .imageData : .text
    }
}
