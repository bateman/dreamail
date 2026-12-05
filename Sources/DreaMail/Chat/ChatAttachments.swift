import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A file in a message, as Google Chat web shows it (DEC-144): uploaded
/// images as thumbnails, other uploads as a card that downloads and opens
/// the file, Drive files as a card that opens Drive in the browser, GIFs
/// from their hosting URL. Never logged, never given to AI, MCP or search
/// (DEC-121).
struct ChatAttachment: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// `image/*` uploaded content: a thumbnail, Quick Look on click.
        case image
        /// Other uploaded content: a card; a click downloads and opens it.
        case file
        /// `DRIVE_FILE`: a card that opens Drive in the browser (no Drive
        /// scope).
        case drive
        /// `attachedGifs`: an image from its hosting URL.
        case gif
    }

    let kind: Kind
    /// Display-safe file name.
    let name: String
    /// The MIME type Google gives (empty for a GIF).
    let contentType: String
    /// The media resource name (image, file), the Drive file id (drive) or
    /// the https URL (gif).
    let ref: String

    var isImage: Bool { kind == .image || kind == .gif }
}

enum ChatAttachments {
    /// Google Chat takes 20 images or videos per message; a few more for
    /// files and GIFs.
    static let maxPerMessage = 30
    /// What is downloaded for a thumbnail, and for a file or a full image
    /// opened (Google Chat's own upload limit is 200 MB).
    static let maxImageBytes = 25 * 1_024 * 1_024
    static let maxFileBytes = 200 * 1_024 * 1_024
    /// Longest side of a stored thumbnail, in pixels (two per point of the
    /// largest thumbnail shown).
    static let thumbnailSide = 640

    /// The message's attachments the panel can show, and the names of those
    /// it cannot (they stay in the "Attachment: …" placeholder).
    static func extract(_ message: GChatMessage) -> (attachments: [ChatAttachment], others: [String]) {
        var out: [ChatAttachment] = []
        var others: [String] = []
        for attachment in message.attachment ?? [] {
            let name = ChatText.line(attachment.contentName ?? "")
            let type = (attachment.contentType ?? "").lowercased()
            let item: ChatAttachment?
            switch attachment.source {
            case "UPLOADED_CONTENT":
                item = attachment.attachmentDataRef?.resourceName
                    .flatMap { (try? ChatClient.mediaRequest(resourceName: $0, maxBytes: 1)) != nil ? $0 : nil }
                    // A risky name stays a file: its card warns before opening.
                    .map { ChatAttachment(kind: isImageType(type) && !MessageParser.isRiskyAttachmentFilename(name)
                                            ? .image : .file,
                                          name: name.isEmpty ? "Attachment" : name, contentType: type, ref: $0) }
            case "DRIVE_FILE":
                item = attachment.driveDataRef?.driveFileId
                    .flatMap { driveURL(fileId: $0) != nil ? $0 : nil }
                    .map { ChatAttachment(kind: .drive, name: name.isEmpty ? "Drive file" : name,
                                          contentType: type, ref: $0) }
            default:
                item = nil
            }
            // The same file twice shows once (the views key on it).
            if let item, out.contains(item) { continue }
            if let item, out.count < maxPerMessage {
                out.append(item)
            } else {
                others.append(name)
            }
        }
        for gif in message.attachedGifs ?? [] {
            guard out.count < maxPerMessage, let uri = gif.uri, let url = URL(string: uri),
                  RemoteImageFetchPolicy.isAllowedRequestURL(url),
                  !out.contains(where: { $0.ref == url.absoluteString }) else { continue }
            out.append(ChatAttachment(kind: .gif, name: "GIF", contentType: "image/gif", ref: url.absoluteString))
        }
        return (out, others)
    }

    /// Raster images only: SVG is a script grammar and stays a file card.
    static func isImageType(_ type: String) -> Bool {
        type.hasPrefix("image/") && !type.contains("svg")
    }

    /// Drive's page for a file, built from its id (letters, digits, `-`
    /// and `_` only), never taken from the server.
    static func driveURL(fileId: String) -> URL? {
        guard (1...200).contains(fileId.count),
              fileId.unicodeScalars.allSatisfy({ $0.isASCII
                  && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }) else { return nil }
        return URL(string: "https://drive.google.com/open?id=" + fileId)
    }

    /// The card's second line: "PDF document", "Google Docs".
    static func typeLabel(_ attachment: ChatAttachment) -> String {
        if attachment.kind == .drive {
            switch attachment.contentType {
            case "application/vnd.google-apps.document": return "Google Docs"
            case "application/vnd.google-apps.spreadsheet": return "Google Sheets"
            case "application/vnd.google-apps.presentation": return "Google Slides"
            case "application/vnd.google-apps.form": return "Google Forms"
            default: return "Google Drive"
            }
        }
        if let type = UTType(mimeType: attachment.contentType), let description = type.localizedDescription {
            return description
        }
        let ext = (attachment.name as NSString).pathExtension
        return ext.isEmpty ? "File" : ext.uppercased() + " file"
    }

    /// Pixels a thumbnail is made from at most (a full decode of a larger
    /// image would take hundreds of MB).
    static let maxPixels = 25_000_000
    /// PNG, GIF and WebP are decoded whole before the downscale (JPEG and
    /// HEIC are subsampled): about 48 MB at this size.
    static let maxFullDecodePixels = 12_000_000

    /// The name of an image's copy: `image.` and the extension of the
    /// type its bytes declare; nil for bytes no rule names. Never the
    /// sender's name, so Quick Look reads it as the image it was checked to
    /// be.
    static func imageFileName(_ data: Data) -> String? {
        magicType(data).flatMap { UTType($0)?.preferredFilenameExtension }.map { "image." + $0 }
    }

    /// The copy name of an image attachment, from its declared type
    /// ("image.png"); the bytes must then match it (`checkedImage`).
    static func imageCopyName(_ attachment: ChatAttachment) -> String? {
        UTType(mimeType: attachment.contentType)?.preferredFilenameExtension.map { "image." + $0 }
    }

    /// Downloaded image bytes whose signature is the declared type's.
    static func checkedImage(_ data: Data, for attachment: ChatAttachment) throws -> Data {
        guard let name = imageCopyName(attachment), imageFileName(data) == name else { throw ChatError.badResponse }
        return data
    }

    /// JPEG, PNG, GIF and WebP by their signature (the remote-image rule),
    /// and HEIC/HEIF, which iPhones send, by its `ftyp` brand.
    static func magicType(_ data: Data) -> String? {
        if let type = RemoteImageFetchPolicy.magicType(data) { return type }
        let b = [UInt8](data.prefix(12))
        guard b.count == 12, b[4..<8].elementsEqual(Array("ftyp".utf8)) else { return nil }
        let brand = String(decoding: b[8..<12], as: UTF8.self)
        return ["heic", "heix", "heim", "heis", "mif1", "msf1"].contains(brand) ? UTType.heic.identifier : nil
    }

    /// The bytes a thumbnail is made of, checked and re-encoded: ImageIO must
    /// read them as an image of sane size (`RemoteImageFetchPolicy`'s
    /// limits, read from the header before any decode), downscaled to
    /// `side` pixels. JPEG, or PNG where there is transparency. Nil for
    /// anything else. Call off the main actor.
    static func thumbnail(_ data: Data, side: Int = thumbnailSide) -> (data: Data, mimeType: String)? {
        // Only the formats the leading bytes declare reach ImageIO, and
        // ImageIO must agree: a sender's file never picks another decoder.
        guard let declared = magicType(data) else { return nil }
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceTypeIdentifierHint: declared] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let typeId = CGImageSourceGetType(source) as String?,
              typeId == declared || (declared == UTType.heic.identifier && typeId == UTType.heif.identifier),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              max(width, height) <= RemoteImageFetchPolicy.maxDimension,
              width * height <= ([UTType.jpeg.identifier, UTType.heic.identifier].contains(declared)
                                 ? maxPixels : maxFullDecodePixels) else { return nil }
        let thumbOptions = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true,
                            kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions) else { return nil }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let out = NSMutableData()
        let outType = opaque ? UTType.jpeg : UTType.png
        guard let dest = CGImageDestinationCreateWithData(out, outType.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, opaque ? [kCGImageDestinationLossyCompressionQuality: 0.8]
                                                          as CFDictionary : nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (out as Data, opaque ? "image/jpeg" : "image/png")
    }
}
