import Foundation
import UniformTypeIdentifiers

public enum NotePasteKind: Equatable {
    case imageData
    case imageFiles([URL])
    case text
}

public enum NotePasteboard {
    /// Decides how a paste into the notes editor should be handled, from the pasteboard's
    /// type identifiers and any file URLs on it.
    public static func classify(typeIdentifiers: [String], fileURLs: [URL]) -> NotePasteKind {
        let imageFiles = fileURLs.filter { url in
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
        }
        if !imageFiles.isEmpty { return .imageFiles(imageFiles) }
        if !fileURLs.isEmpty { return .text }
        if typeIdentifiers.contains("public.utf8-plain-text") { return .text }
        if typeIdentifiers.contains("public.png") || typeIdentifiers.contains("public.tiff") { return .imageData }
        return .text
    }
}
