import Foundation

public enum DownloadOutcome: Equatable, Sendable {
    case downloaded(media: MediaMetadata, outputPath: String)
    case skippedAlreadyArchived(media: MediaMetadata, previousPath: String?)
}

/// The one path from "this media item" to "a file on disk, recorded in the archive".
/// Links, collections and private adapters all download through it.
struct MediaFetcher: Sendable {
    let archive: ArchiveStore
    let ytDlp: YtDlpClient
    let galleryDl: GalleryDlClient
    let direct: DirectMediaDownloader

    func fetch(
        _ item: CollectionItem, media: MediaMetadata? = nil, collection: String?,
        session: BrowserSession?, outputDirectory: URL?, force: Bool = false,
        onProgress: TransferProgressHandler? = nil
    ) async throws -> DownloadOutcome {
        let media = media ?? item.mediaMetadata
        if !force, try await archive.downloaded(identity: media.archiveIdentity) {
            let previous = try await archive.record(identity: media.archiveIdentity)?.outputPath
            return .skippedAlreadyArchived(media: media, previousPath: previous)
        }
        let directory = try ClipBoxPaths.ensureDownloadDirectory(
            outputDirectory ?? ClipBoxPreferencesStore.load().resolvedOutputDirectory
        )
        try await archive.record(media: media, collection: collection, status: .downloading)
        do {
            let (path, finished) = try await transfer(
                item, media: media, session: session, to: directory, onProgress: onProgress
            )
            try await archive.record(media: finished, collection: collection, status: .downloaded, outputPath: path)
            return .downloaded(media: finished, outputPath: path)
        } catch is CancellationError {
            // Stopping is not a failure: the item stays unfinished and can be picked up again.
            try? await archive.record(media: media, collection: collection, status: .discovered)
            throw CancellationError()
        } catch {
            try? await archive.record(
                media: media, collection: collection, status: .failed, error: error.localizedDescription
            )
            throw error
        }
    }

    private func transfer(
        _ item: CollectionItem, media: MediaMetadata, session: BrowserSession?, to directory: URL,
        onProgress: TransferProgressHandler?
    ) async throws -> (String, MediaMetadata) {
        guard item.directMediaURL != nil else {
            let result = try await ytDlp.download(
                url: item.pageURL ?? item.sourceURL, outputDirectory: directory,
                session: session, onProgress: onProgress
            )
            // The item's own identity wins; yt-dlp only fills in what is known after downloading.
            return (result.path, media.completed(by: result.media))
        }
        do {
            return (try await direct.download(item: item, outputDirectory: directory, onProgress: onProgress), media)
        } catch DirectMediaDownloaderError.httpStatus(let status)
            where [401, 403, 404, 410].contains(status) && GallerySite(rawValue: item.site) != nil {
            // Media URLs are short-lived. Read this one post again, once; never the whole collection.
            guard let refreshed = try await refresh(item, session: session) else {
                throw DirectMediaDownloaderError.httpStatus(status)
            }
            return (try await direct.download(item: refreshed, outputDirectory: directory, onProgress: onProgress), media)
        }
    }

    /// Reads the item's post again to obtain a current media URL.
    func refresh(_ item: CollectionItem, session: BrowserSession?) async throws -> CollectionItem? {
        try await galleryDl.inspectPost(url: item.sourceURL, session: session).first { $0.mediaID == item.mediaID }
    }
}

extension CollectionItem {
    var mediaMetadata: MediaMetadata {
        MediaMetadata(
            site: site, mediaID: mediaID, sourceID: sourceID,
            inputURL: sourceURL, webpageURL: sourceURL, title: title, creator: creator,
            uploadDate: publishedAt.map { String($0.filter(\.isNumber).prefix(8)) },
            width: width, height: height,
            formatID: directMediaURL == nil ? nil : bitrate.map { String(format: "direct-%.0f", $0) } ?? "direct",
            thumbnailURL: thumbnailURL
        )
    }
}

private extension MediaMetadata {
    func completed(by other: MediaMetadata) -> MediaMetadata {
        MediaMetadata(
            site: site, mediaID: mediaID, sourceID: sourceID ?? other.sourceID,
            inputURL: inputURL, webpageURL: webpageURL ?? other.webpageURL,
            title: title ?? other.title, creator: creator ?? other.creator,
            uploadDate: uploadDate ?? other.uploadDate,
            durationSeconds: other.durationSeconds ?? durationSeconds,
            width: other.width ?? width, height: other.height ?? height, fps: other.fps ?? fps,
            videoCodec: other.videoCodec ?? videoCodec, audioCodec: other.audioCodec ?? audioCodec,
            formatID: other.formatID ?? formatID, thumbnailURL: thumbnailURL, formats: formats
        )
    }
}
