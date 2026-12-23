import Foundation

/// Turns gallery-dl's `--dump-json` messages into media items.
enum GalleryMessageParser {
    static func items(
        _ messages: [Any], site: GallerySite, collectionName: String,
        browser: BrowserCookieSource?, mediaTypes: MediaTypeSelection
    ) throws -> [CollectionItem] {
        var items: [CollectionItem] = []
        var seen = Set<String>()
        for case let message as [Any] in messages {
            switch LooseJSON.int(message.first) {
            case -1:
                throw failure(message.count > 1 ? message[1] as? [String: Any] : nil, site: site, browser: browser)
            case 3:
                guard message.count >= 3,
                      let url = message[1] as? String,
                      let metadata = message[2] as? [String: Any],
                      let type = mediaType(metadata: metadata, directURL: url),
                      mediaTypes.contains(type),
                      let item = item(metadata, url: url, type: type, site: site,
                                      collectionName: collectionName, position: items.count + 1),
                      seen.insert(item.mediaID).inserted else { continue }
                items.append(item)
            default:
                continue
            }
        }
        return items
    }

    private static func failure(
        _ metadata: [String: Any]?, site: GallerySite, browser: BrowserCookieSource?
    ) -> GalleryDlError {
        let text = [metadata?["error"], metadata?["message"]].compactMap(LooseJSON.string).joined(separator: " ")
        if let error = site.classify(text, browser: browser) { return error }
        return .scanFailed("\(site.displayName) returned an extraction error. Check for a gallery-dl update and retry. Raw server responses are omitted for privacy.")
    }

    private static func item(
        _ metadata: [String: Any], url: String, type: MediaAssetType, site: GallerySite,
        collectionName: String, position: Int
    ) -> CollectionItem? {
        let postID: String, mediaID: String, postURL: String
        let creator: String?, creatorID: String?, title: String?
        switch site {
        case .x:
            guard let id = LooseJSON.string(metadata["tweet_id"]), !id.isEmpty else { return nil }
            let author = metadata["author"] as? [String: Any]
            postID = id
            creator = LooseJSON.string(author?["name"])
            creatorID = LooseJSON.string(author?["id"])
            title = LooseJSON.string(metadata["content"])
            postURL = creator.flatMap { $0.isEmpty ? nil : "https://x.com/\($0)/status/\(id)" }
                ?? "https://x.com/i/web/status/\(id)"
            mediaID = self.mediaID(fromDirectURL: url, metadata: metadata, mediaType: type)
                ?? "\(id)-\(type.rawValue)-\(LooseJSON.int(metadata["num"]) ?? 1)"
        case .instagram:
            let shortcode = LooseJSON.string(metadata["post_shortcode"]) ?? LooseJSON.string(metadata["shortcode"])
            postID = LooseJSON.string(metadata["post_id"]) ?? shortcode ?? "instagram-post"
            creator = LooseJSON.string(metadata["username"])
            creatorID = LooseJSON.string(metadata["owner_id"])
            title = LooseJSON.string(metadata["description"])
            postURL = LooseJSON.string(metadata["post_url"])
                ?? shortcode.map { "https://www.instagram.com/p/\($0)/" } ?? "https://www.instagram.com/"
            let number = LooseJSON.int(metadata["num"]) ?? LooseJSON.int(metadata["index"]) ?? position
            mediaID = LooseJSON.string(metadata["media_id"]) ?? LooseJSON.string(metadata["id"])
                ?? "\(postID)-\(type.rawValue)-\(number)"
        }
        guard !mediaID.isEmpty else { return nil }
        var item = CollectionItem(
            site: site.rawValue, collectionName: collectionName,
            mediaID: mediaID, sourceID: postID, sourceURL: postURL,
            title: title, creator: creator, creatorID: creatorID,
            publishedAt: LooseJSON.string(metadata["date"]) ?? LooseJSON.string(metadata["post_date"]),
            thumbnailURL: ["clipbox_thumbnail", "display_url", "thumbnail"].lazy
                .compactMap { LooseJSON.string(metadata[$0]) }.first ?? (type == .photo ? url : nil),
            mediaType: type, directMediaURL: url,
            extensionName: detectedExtension(metadata: metadata, directURL: url),
            width: LooseJSON.int(metadata["width"]), height: LooseJSON.int(metadata["height"]),
            bitrate: LooseJSON.double(metadata["bitrate"])
        )
        item.bookmarkedAt = LooseJSON.string(metadata["date_bookmarked"])
        return item
    }

    /// gallery-dl writes one JSON array per input URL. Frame arrays without splitting quoted content.
    static func jsonFrames(_ output: String) throws -> [Data] {
        let bytes = Array(output.utf8)
        var start: Int?, depth = 0, quoted = false, escaped = false
        var frames: [Data] = []
        for (index, byte) in bytes.enumerated() {
            if start == nil {
                if [9, 10, 13, 32].contains(byte) { continue }
                guard byte == 91 else { throw GalleryDlError.malformedOutput("unexpected non-JSON output") }
                start = index
            }
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true }
            else if byte == 91 { depth += 1 }
            else if byte == 93 {
                depth -= 1
                if depth == 0, let first = start {
                    frames.append(Data(bytes[first...index]))
                    start = nil
                }
            }
        }
        guard start == nil, !frames.isEmpty else { throw GalleryDlError.malformedOutput("incomplete JSON response") }
        return frames
    }

    private static func mediaID(
        fromDirectURL value: String,
        metadata: [String: Any],
        mediaType: MediaAssetType
    ) -> String? {
        if let metadataID = LooseJSON.string(metadata["media_id"]), !metadataID.isEmpty {
            return metadataID
        }

        guard let components = URLComponents(string: value) else { return nil }
        let pathComponents = components.path.split(separator: "/").map(String.init)
        for marker in ["ext_tw_video", "amplify_video"] {
            guard let index = pathComponents.firstIndex(of: marker) else { continue }
            let nextIndex = pathComponents.index(after: index)
            guard nextIndex < pathComponents.endIndex else { continue }
            let candidate = pathComponents[nextIndex]
            if !candidate.isEmpty, candidate.allSatisfy(\.isNumber) {
                return candidate
            }
        }

        if let marker = pathComponents.firstIndex(of: "media") {
            let nextIndex = pathComponents.index(after: marker)
            if nextIndex < pathComponents.endIndex {
                let token = pathComponents[nextIndex].split(separator: ".", maxSplits: 1).first.map(String.init)
                if let token, !token.isEmpty {
                    return token
                }
            }
        }

        if let marker = pathComponents.firstIndex(of: "tweet_video") {
            let nextIndex = pathComponents.index(after: marker)
            if nextIndex < pathComponents.endIndex {
                let token = pathComponents[nextIndex].split(separator: ".", maxSplits: 1).first.map(String.init)
                if let token, !token.isEmpty {
                    return token
                }
            }
        }

        if mediaType != .video,
           let filename = LooseJSON.string(metadata["filename"]),
           !filename.isEmpty {
            return filename
        }
        return nil
    }

    private static func mediaType(
        metadata: [String: Any],
        directURL: String
    ) -> MediaAssetType? {
        let rawType = LooseJSON.string(metadata["type"])?.lowercased()
            ?? LooseJSON.string(metadata["typename"])?.lowercased()
            ?? LooseJSON.string(metadata["media_type"])?.lowercased()
            ?? ""
        if rawType == "animated_gif" || rawType.contains("animated") {
            return .animated
        }
        if rawType == "1" || rawType == "photo" || rawType.contains("image") || rawType.hasSuffix(":cover") {
            return .photo
        }
        if rawType == "2" || rawType == "video" || rawType.contains("video") || rawType.contains("reel") {
            return .video
        }
        if rawType == "preview" {
            return nil
        }

        guard let ext = detectedExtension(metadata: metadata, directURL: directURL) else {
            return nil
        }
        if ["jpg", "jpeg", "png", "webp", "heic", "avif"].contains(ext.lowercased()) {
            return .photo
        }
        if ["mp4", "mov", "m4v", "webm"].contains(ext.lowercased()) {
            return .video
        }
        return nil
    }

    private static func detectedExtension(
        metadata: [String: Any],
        directURL: String
    ) -> String? {
        if let ext = LooseJSON.string(metadata["extension"]), !ext.isEmpty {
            return ext.lowercased()
        }
        if let components = URLComponents(string: directURL),
           let format = components.queryItems?.first(where: { $0.name == "format" })?.value,
           !format.isEmpty {
            return format.lowercased()
        }
        if let components = URLComponents(string: directURL) {
            let ext = URL(fileURLWithPath: components.path).pathExtension
            if !ext.isEmpty {
                return ext.lowercased()
            }
        }
        return nil
    }
}
