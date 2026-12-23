import Foundation

public enum BrowserCookieSource: String, CaseIterable, Codable, Sendable, Hashable {
    case safari
    case chrome
    case chromium
    case firefox
    case brave
    case edge

    public var displayName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .chromium: "Chromium"
        case .firefox: "Firefox"
        case .brave: "Brave"
        case .edge: "Edge"
        }
    }
}

public enum MediaAssetType: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case video
    case photo
    case animated

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .video: "Videos"
        case .photo: "Photos"
        case .animated: "Animated media"
        }
    }
}

public struct MediaTypeSelection: Codable, Equatable, Sendable {
    public var types: Set<MediaAssetType>

    public static let all = MediaTypeSelection(types: Set(MediaAssetType.allCases))

    public init(types: Set<MediaAssetType> = Set(MediaAssetType.allCases)) {
        self.types = types
    }

    public func contains(_ type: MediaAssetType) -> Bool {
        types.contains(type)
    }

    public mutating func set(_ type: MediaAssetType, enabled: Bool) {
        if enabled {
            types.insert(type)
        } else {
            types.remove(type)
        }
    }

    public var isEmpty: Bool { types.isEmpty }

    public var sortedTypes: [MediaAssetType] {
        MediaAssetType.allCases.filter(types.contains)
    }
}

public enum BuiltInCollection: String, CaseIterable, Codable, Sendable, Identifiable {
    case youtubeLiked = "youtube-liked"
    case youtubeWatchLater = "youtube-watch-later"
    case xLikes = "x-likes"
    case xBookmarks = "x-bookmarks"
    case instagramSaved = "instagram-saved"

    public var id: String { rawValue }

    public var site: String {
        switch self {
        case .youtubeLiked, .youtubeWatchLater: "youtube"
        case .xLikes, .xBookmarks: "twitter"
        case .instagramSaved: "instagram"
        }
    }

    public var collectionName: String {
        switch self {
        case .youtubeLiked: "liked"
        case .youtubeWatchLater: "watch-later"
        case .xLikes: "likes"
        case .xBookmarks: "bookmarks"
        case .instagramSaved: "saved"
        }
    }

    public var displayName: String {
        switch self {
        case .youtubeLiked: "YouTube Liked Videos"
        case .youtubeWatchLater: "YouTube Watch Later"
        case .xLikes: "X Likes"
        case .xBookmarks: "X Bookmarks"
        case .instagramSaved: "Instagram Saved Videos"
        }
    }

    public var youtubeFeed: String? {
        switch self {
        case .youtubeLiked: ":ytfav"
        case .youtubeWatchLater: ":ytwatchlater"
        case .xLikes, .xBookmarks, .instagramSaved: nil
        }
    }

    /// The name X gives this timeline in its API; it labels pages and cursors.
    var xTimeline: String? {
        switch self {
        case .xLikes: "Likes"
        case .xBookmarks: "Bookmarks"
        case .youtubeLiked, .youtubeWatchLater, .instagramSaved: nil
        }
    }

    public var requiresAccountName: Bool { self == .xLikes }

    /// Media this collection can contain. ClipBox imports only videos from Instagram Saved.
    public var supportedMediaTypes: Set<MediaAssetType> {
        switch self {
        case .xLikes, .xBookmarks: Set(MediaAssetType.allCases)
        case .youtubeLiked, .youtubeWatchLater, .instagramSaved: [.video]
        }
    }

    public func collectionURL(accountName: String?) -> String? {
        switch self {
        case .xLikes:
            guard let accountName = Self.normalizedAccountName(accountName), !accountName.isEmpty else {
                return nil
            }
            return "https://x.com/\(accountName)/likes"
        case .xBookmarks:
            return "https://x.com/i/bookmarks"
        case .instagramSaved:
            // gallery-dl's Saved extractor authenticates from browser cookies and
            // does not use this path segment as account identity.
            return "https://www.instagram.com/me/saved/"
        case .youtubeLiked, .youtubeWatchLater:
            return nil
        }
    }

    public static func resolve(site: String, collection: String) -> BuiltInCollection? {
        let normalizedSite = site.lowercased()
        let normalizedCollection = collection.lowercased()
        switch normalizedSite {
        case "youtube", "yt":
            switch normalizedCollection {
            case "liked", "likes", "favorite", "favorites", "favourites":
                return .youtubeLiked
            case "watch-later", "watchlater", "later":
                return .youtubeWatchLater
            default:
                return nil
            }
        case "x", "twitter":
            switch normalizedCollection {
            case "liked", "likes":
                return .xLikes
            case "bookmark", "bookmarks", "saved":
                return .xBookmarks
            default:
                return nil
            }
        case "instagram", "ig":
            switch normalizedCollection {
            case "saved", "save", "bookmarks", "saved-videos", "videos":
                return .instagramSaved
            default:
                return nil
            }
        default:
            return nil
        }
    }

    public static func normalizedAccountName(_ value: String?) -> String? {
        guard let value else { return nil }
        let handle = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard (1...15).contains(handle.utf8.count), handle.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }) else { return nil }
        return handle
    }
}

public struct CollectionItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(site):\(mediaID)" }

    public let site: String
    public let collectionName: String
    public let mediaID: String
    public let sourceID: String?
    public let sourceURL: String
    public let title: String?
    public let creator: String?
    public let creatorID: String?
    public let publishedAt: String?
    public var bookmarkedAt: String? = nil
    public let thumbnailURL: String?
    public let mediaType: MediaAssetType
    /// A ready media file. Without it, yt-dlp downloads `pageURL`.
    public let directMediaURL: String?
    /// The page yt-dlp should open when it differs from `sourceURL`.
    public let pageURL: String?
    public let extensionName: String?
    public let width: Int?
    public let height: Int?
    public let bitrate: Double?

    public init(
        site: String,
        collectionName: String,
        mediaID: String,
        sourceID: String? = nil,
        sourceURL: String,
        title: String? = nil,
        creator: String? = nil,
        creatorID: String? = nil,
        publishedAt: String? = nil,
        thumbnailURL: String? = nil,
        mediaType: MediaAssetType = .video,
        directMediaURL: String? = nil,
        pageURL: String? = nil,
        extensionName: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitrate: Double? = nil
    ) {
        self.site = site
        self.collectionName = collectionName
        self.mediaID = mediaID
        self.sourceID = sourceID
        self.sourceURL = sourceURL
        self.title = title
        self.creator = creator
        self.creatorID = creatorID
        self.publishedAt = publishedAt
        self.thumbnailURL = thumbnailURL
        self.mediaType = mediaType
        self.directMediaURL = directMediaURL
        self.pageURL = pageURL
        self.extensionName = extensionName
        self.width = width
        self.height = height
        self.bitrate = bitrate
    }

    public var archiveIdentity: ArchiveIdentity {
        ArchiveIdentity(site: site, mediaID: mediaID)
    }
}

public struct CollectionMembershipRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(site):\(ownerID ?? "unknown"):\(collectionName):\(mediaID)" }

    public let site: String
    public let ownerID: String?
    public let collectionName: String
    public let mediaID: String
    public let sourceURL: String?
    public let firstSeenAt: String
    public let lastSeenAt: String

    public init(
        site: String,
        ownerID: String? = nil,
        collectionName: String,
        mediaID: String,
        sourceURL: String?,
        firstSeenAt: String,
        lastSeenAt: String
    ) {
        self.site = site
        self.ownerID = ownerID
        self.collectionName = collectionName
        self.mediaID = mediaID
        self.sourceURL = sourceURL
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }
}

/// What to read, from where, and as whom.
public struct CollectionRequest: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// Collections of one site, read together.
        case builtIn([BuiltInCollection])
        case adapter(id: String, collection: String)
    }

    public let source: Source
    public let session: BrowserSession
    /// The expected X handle, normalized; nil when not given.
    public let handle: String?
    public let mediaTypes: MediaTypeSelection
    /// The number of newest entries to read; nil reads the whole collection.
    public let limit: Int?

    public init(
        collections: [BuiltInCollection], session: BrowserSession, handle: String? = nil,
        mediaTypes: MediaTypeSelection = .all, limit: Int? = 100
    ) throws {
        var unique: [BuiltInCollection] = []
        for collection in collections where !unique.contains(collection) { unique.append(collection) }
        guard Set(unique.map(\.site)).count == 1 else { throw CollectionRequestError.invalidSelection }
        let handle = BuiltInCollection.normalizedAccountName(handle)
        if handle == nil, unique.contains(where: \.requiresAccountName) { throw GalleryDlError.missingAccountName }
        source = .builtIn(unique)
        self.session = session
        self.handle = handle
        let supported = unique.reduce(into: Set<MediaAssetType>()) { $0.formUnion($1.supportedMediaTypes) }
        self.mediaTypes = MediaTypeSelection(types: mediaTypes.types.intersection(supported))
        guard !self.mediaTypes.isEmpty else { throw CollectionRequestError.noMatchingMediaType }
        self.limit = limit
    }

    public init(adapter id: String, collection: String, session: BrowserSession, limit: Int? = 100) {
        source = .adapter(id: id, collection: collection)
        self.session = session
        handle = nil
        mediaTypes = .all
        self.limit = limit
    }

    public var site: String {
        switch source {
        case .builtIn(let collections): collections[0].site
        case .adapter(let id, _): "custom:" + id
        }
    }

    public var builtInCollections: [BuiltInCollection] {
        if case .builtIn(let collections) = source { collections } else { [] }
    }

    /// Stable identifiers used in results: `x-likes`, or `custom:<adapter>/<collection>`.
    public var collectionIDs: [String] {
        switch source {
        case .builtIn(let collections): collections.map(\.rawValue)
        case .adapter(_, let collection): [site + "/" + collection]
        }
    }

    var isX: Bool { site == GallerySite.x.rawValue }
}

public enum CollectionRequestError: Error, LocalizedError, Sendable {
    case invalidSelection
    case noMatchingMediaType

    public var errorDescription: String? {
        switch self {
        case .invalidSelection: "Select one or more collections of a single site."
        case .noMatchingMediaType: "The selected collections do not contain the selected media types."
        }
    }
}

public struct ScanItem: Encodable, Equatable, Sendable, Identifiable {
    public var id: String { item.id }
    public internal(set) var item: CollectionItem
    public internal(set) var collections: [String]
    public internal(set) var previouslySeenCollections: [String]
    public internal(set) var alreadyDownloaded: Bool

    public var previouslySeen: Bool { !previouslySeenCollections.isEmpty }
}

public struct ScanResult: Encodable, Equatable, Sendable {
    public let collections: [String]
    /// Unique media; an item found in several collections appears once.
    public let items: [ScanItem]
    public let scannedOccurrences: Int
    public let uniqueMediaCount: Int
    public let duplicateOccurrencesCollapsed: Int
    public let unarchivedCount: Int
    public let diagnostics: [CollectionDiagnostic]

    init(collections: [String], items: [ScanItem], occurrences: Int, diagnostics: [CollectionDiagnostic]) {
        self.collections = collections
        self.items = items
        self.diagnostics = diagnostics
        scannedOccurrences = occurrences
        uniqueMediaCount = items.count
        duplicateOccurrencesCollapsed = max(0, occurrences - items.count)
        unarchivedCount = items.lazy.filter { !$0.alreadyDownloaded }.count
    }
}

public struct SyncFailure: Encodable, Equatable, Sendable, Identifiable {
    public var id: String { item.id }
    let item: CollectionItem
    public let error: String

    public var site: String { item.site }
    public var mediaID: String { item.mediaID }
    public var title: String? { item.title }
    public var sourceURL: String { item.sourceURL }

    private enum CodingKeys: String, CodingKey { case site, mediaID, title, sourceURL, collectionName, mediaType, error }

    /// Omits the media URL, which can carry a temporary access token.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(site, forKey: .site)
        try container.encode(mediaID, forKey: .mediaID)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(sourceURL, forKey: .sourceURL)
        try container.encode(item.collectionName, forKey: .collectionName)
        try container.encode(item.mediaType, forKey: .mediaType)
        try container.encode(error, forKey: .error)
    }
}

public struct SyncProgress: Equatable, Sendable {
    public enum Stage: Equatable, Sendable { case listing, downloading }

    public let stage: Stage
    public var completed = 0
    /// Unknown while a whole collection is processed page by page.
    public var total: Int?
    public var downloaded = 0
    public var skipped = 0
    public var failed = 0
    public var currentTitle: String?
}

public typealias SyncProgressHandler = @Sendable (SyncProgress) async -> Void

public struct SyncResult: Encodable, Equatable, Sendable {
    public let collections: [String]
    public internal(set) var scannedOccurrences = 0
    public internal(set) var uniqueMedia = 0
    public internal(set) var duplicatesCollapsed = 0
    public internal(set) var unarchived = 0
    public internal(set) var downloaded = 0
    public internal(set) var skippedAlreadyArchived = 0
    public internal(set) var failed = 0
    public internal(set) var attempted = 0
    /// Items not finished because the run stopped early.
    public internal(set) var remaining = 0
    public internal(set) var cancelled = false
    public internal(set) var stoppedReason: String?
    public internal(set) var dryRun = false
    public internal(set) var failures: [SyncFailure] = []

    public var isComplete: Bool { failed == 0 && remaining == 0 && stoppedReason == nil }
}
