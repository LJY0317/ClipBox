import Foundation

/// One downloadable photo or video behind a link.
public struct MediaAsset: Sendable, Identifiable, Equatable, Encodable {
    public var id: String { "\(media.site):\(media.mediaID)" }
    public let media: MediaMetadata
    public let mediaType: MediaAssetType
    public let alreadyDownloaded: Bool
    let item: CollectionItem

    private enum CodingKeys: String, CodingKey { case media, mediaType, alreadyDownloaded }
}

public struct LinkInspection: Sendable, Equatable, Encodable {
    public let sourceURL: String
    public let assets: [MediaAsset]
}

/// Links and history, shared by the app and the CLI.
public actor ClipBoxService {
    private let archive: ArchiveStore
    private let fetcher: MediaFetcher

    public init(
        archive: ArchiveStore? = nil,
        ytDlp: YtDlpClient = YtDlpClient(),
        galleryDl: GalleryDlClient = GalleryDlClient(),
        directDownloader: DirectMediaDownloader = DirectMediaDownloader()
    ) throws {
        let archive = try archive ?? ArchiveStore()
        self.archive = archive
        fetcher = MediaFetcher(archive: archive, ytDlp: ytDlp, galleryDl: galleryDl, direct: directDownloader)
    }

    /// Lists what a link contains. X and Instagram posts can hold several photos and videos;
    /// every other page is read by yt-dlp as one video.
    public func inspect(url: String, session: BrowserSession? = nil) async throws -> LinkInspection {
        let site = GallerySite(postURL: url)
        return try await IssueJournal.observe(
            journal: IssueJournal(archive: archive), scope: site.map { .site($0.rawValue) } ?? .generic, stage: .inspect
        ) {
            var assets: [MediaAsset] = []
            if site != nil {
                for item in try await fetcher.galleryDl.inspectPost(url: url, session: session) {
                    assets.append(try await asset(item, media: item.mediaMetadata))
                }
            } else {
                let media = try await fetcher.ytDlp.inspect(url: url, session: session)
                let item = CollectionItem(
                    site: media.site, collectionName: "link", mediaID: media.mediaID, sourceID: media.sourceID,
                    sourceURL: url, title: media.title, creator: media.creator, thumbnailURL: media.thumbnailURL
                )
                assets.append(try await asset(item, media: media))
            }
            return LinkInspection(sourceURL: url, assets: assets)
        }
    }

    public func download(
        _ asset: MediaAsset, session: BrowserSession? = nil, outputDirectory: URL? = nil,
        force: Bool = false, onProgress: TransferProgressHandler? = nil
    ) async throws -> DownloadOutcome {
        try await IssueJournal.observe(
            journal: IssueJournal(archive: archive), scope: .site(asset.media.site), stage: .download
        ) {
            try await fetcher.fetch(
                asset.item, media: asset.media, collection: nil, session: session,
                outputDirectory: outputDirectory, force: force, onProgress: onProgress
            )
        }
    }

    public func historyCount() async throws -> Int { try await archive.count() }

    public func recentHistory(limit: Int = 50) async throws -> [ArchiveRecord] {
        try await archive.recent(limit: limit)
    }

    private func asset(_ item: CollectionItem, media: MediaMetadata) async throws -> MediaAsset {
        MediaAsset(
            media: media, mediaType: item.mediaType,
            alreadyDownloaded: try await archive.downloaded(identity: media.archiveIdentity), item: item
        )
    }
}
