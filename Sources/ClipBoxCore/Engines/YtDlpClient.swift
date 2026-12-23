import Foundation

public enum YtDlpError: Error, LocalizedError, Sendable {
    case unavailable
    case mergerUnavailable
    case inspectionFailed(String)
    case malformedMetadata(String)
    case downloadFailed(String)
    case outputMissing

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "yt-dlp is not installed or could not be found. Install yt-dlp, then try again."
        case .mergerUnavailable:
            "ffmpeg is not installed or could not be found. ClipBox needs it to join video and audio. Install ffmpeg, then try again."
        case .inspectionFailed(let message):
            "Could not inspect media: \(message)"
        case .malformedMetadata(let message):
            "yt-dlp returned metadata ClipBox could not understand: \(message)"
        case .downloadFailed(let message):
            "Download failed: \(message)"
        case .outputMissing:
            "yt-dlp finished, but the completed media file was not found, so nothing was recorded as downloaded."
        }
    }
}

struct YtDlpDownload: Sendable {
    let path: String
    let media: MediaMetadata
}

/// Runs yt-dlp. The user's own yt-dlp configuration is ignored so that formats, file names and
/// output stay under ClipBox's control.
public struct YtDlpClient: Sendable {
    private let executableURL: URL?
    private let ffmpegURL: URL?

    private static let progressPrefix = "CLIPBOX_PROGRESS "
    private static let processPrefix = "CLIPBOX_PROCESS "
    private static let filePrefix = "CLIPBOX_FILE "

    public init(
        executableURL: URL? = ExternalTool.ytDlp.locate(),
        ffmpegURL: URL? = ExternalTool.ffmpeg.locate()
    ) {
        self.executableURL = executableURL
        self.ffmpegURL = ffmpegURL
    }

    func inspect(url: String, session: BrowserSession?) async throws -> MediaMetadata {
        let result = try await run(
            ["--dump-single-json", "--no-playlist"], session: session, target: url, timeout: 2 * 60
        )
        guard result.exitCode == 0 else { throw YtDlpError.inspectionFailed(Self.errorText(result)) }
        guard let json = LooseJSON.object(result.stdout) else {
            throw YtDlpError.malformedMetadata("the response was not a JSON object")
        }
        return try Self.metadata(json, inputURL: url)
    }

    /// Downloads one page and returns only after the finished file has been found on disk.
    func download(
        url: String, outputDirectory: URL, session: BrowserSession?,
        onProgress: TransferProgressHandler? = nil
    ) async throws -> YtDlpDownload {
        guard let ffmpegURL else { throw YtDlpError.mergerUnavailable }
        let fields = "id,display_id,extractor_key,webpage_url,title,uploader,channel,creator,upload_date,"
            + "duration,width,height,fps,vcodec,acodec,format_id,filepath"
        let result = try await run([
            "--no-playlist",
            "--format", "bestvideo*+bestaudio/best",
            "--merge-output-format", "mp4",
            "--ffmpeg-location", ffmpegURL.path,
            "--continue", "--part",
            "--output", outputDirectory.appendingPathComponent("%(title).180B [%(id)s].%(ext)s").path,
            "--newline", "--progress",
            "--progress-template", "download:\(Self.progressPrefix)%(progress.{downloaded_bytes,total_bytes,total_bytes_estimate})j",
            "--progress-template", "postprocess:\(Self.processPrefix)%(progress.{postprocessor})j",
            "--print", "after_move:\(Self.filePrefix)%(.{\(fields)})j",
        ], session: session, target: url, timeout: 24 * 60 * 60) { line in
            if let onProgress, let progress = Self.progress(line) { onProgress(progress) }
        }
        guard result.exitCode == 0 else { throw YtDlpError.downloadFailed(Self.errorText(result)) }

        let report = result.stdout.split(whereSeparator: \.isNewline)
            .last { $0.hasPrefix(Self.filePrefix) }
            .flatMap { LooseJSON.object($0.dropFirst(Self.filePrefix.count)) }
        guard let report, let path = LooseJSON.string(report["filepath"]) else {
            throw YtDlpError.malformedMetadata("the finished download was not reported")
        }
        // yt-dlp exits successfully even when it could not join video and audio.
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
        guard let size, size > 0 else { throw YtDlpError.outputMissing }
        return YtDlpDownload(path: path, media: try Self.metadata(report, inputURL: url))
    }

    func list(_ collection: BuiltInCollection, session: BrowserSession, limit: Int?) async throws -> [CollectionItem] {
        guard let feed = collection.youtubeFeed else {
            throw YtDlpError.inspectionFailed("\(collection.displayName) is not a YouTube feed")
        }
        var arguments = ["--flat-playlist", "--dump-single-json"]
        if let limit { arguments += ["--playlist-end", String(limit)] }
        let result = try await run(arguments, session: session, target: feed, timeout: 10 * 60)
        guard result.exitCode == 0 else { throw YtDlpError.inspectionFailed(Self.errorText(result)) }
        guard let entries = LooseJSON.object(result.stdout)?["entries"] as? [[String: Any]] else {
            throw YtDlpError.malformedMetadata("the collection response has no entries")
        }
        return entries.compactMap { entry in
            guard let mediaID = LooseJSON.string(entry["id"]), !mediaID.isEmpty else { return nil }
            let link = [entry["webpage_url"], entry["url"]].compactMap(LooseJSON.string).first { $0.hasPrefix("http") }
            return CollectionItem(
                site: collection.site, collectionName: collection.collectionName,
                mediaID: mediaID, sourceID: mediaID,
                sourceURL: link ?? "https://www.youtube.com/watch?v=\(mediaID)",
                title: LooseJSON.string(entry["title"]), creator: Self.creator(entry),
                thumbnailURL: LooseJSON.string(entry["thumbnail"])
                    ?? "https://i.ytimg.com/vi/\(mediaID)/mqdefault.jpg"
            )
        }
    }

    private func run(
        _ arguments: [String], session: BrowserSession?, target: String, timeout: TimeInterval,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        guard let executableURL else { throw YtDlpError.unavailable }
        // `--` keeps a pasted value that starts with a dash from being read as an option.
        return try await ProcessRunner.run(
            executable: executableURL,
            arguments: ["--ignore-config", "--no-warnings"] + arguments
                + (try session?.ytDlpArguments() ?? []) + ["--", target],
            timeout: timeout, onLine: onLine
        )
    }

    static func progress(_ line: String) -> TransferProgress? {
        if line.hasPrefix(processPrefix) { return TransferProgress(phase: .processing) }
        guard line.hasPrefix(progressPrefix),
              let json = LooseJSON.object(line.dropFirst(progressPrefix.count)) else { return nil }
        let received = LooseJSON.int64(json["downloaded_bytes"])
        let total = LooseJSON.double(json["total_bytes"]) ?? LooseJSON.double(json["total_bytes_estimate"])
        return TransferProgress(
            phase: .receiving,
            fraction: total.flatMap { total in received.flatMap { total > 0 ? Double($0) / total : nil } },
            receivedBytes: received
        )
    }

    private static func errorText(_ result: ProcessResult) -> String {
        result.stderr.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("CLIPBOX_") }
            .suffix(8).joined(separator: "\n")
    }

    private static func creator(_ json: [String: Any]) -> String? {
        ["uploader", "channel", "creator"].lazy.compactMap { LooseJSON.string(json[$0]) }.first
    }

    private static func metadata(_ json: [String: Any], inputURL: String) throws -> MediaMetadata {
        guard let mediaID = LooseJSON.string(json["id"]), !mediaID.isEmpty else {
            throw YtDlpError.malformedMetadata("missing media id")
        }
        let formats = (json["formats"] as? [[String: Any]] ?? []).compactMap { format -> MediaFormat? in
            guard let formatID = LooseJSON.string(format["format_id"]), !formatID.isEmpty else { return nil }
            return MediaFormat(
                formatID: formatID,
                note: LooseJSON.string(format["format_note"]),
                extensionName: LooseJSON.string(format["ext"]),
                width: LooseJSON.int(format["width"]),
                height: LooseJSON.int(format["height"]),
                fps: LooseJSON.double(format["fps"]),
                totalBitrateKbps: LooseJSON.double(format["tbr"]),
                fileSize: LooseJSON.int64(format["filesize"]) ?? LooseJSON.int64(format["filesize_approx"]),
                videoCodec: LooseJSON.string(format["vcodec"]),
                audioCodec: LooseJSON.string(format["acodec"])
            )
        }
        return MediaMetadata(
            site: (LooseJSON.string(json["extractor_key"]) ?? LooseJSON.string(json["extractor"]) ?? "generic").lowercased(),
            mediaID: mediaID,
            sourceID: LooseJSON.string(json["display_id"]),
            inputURL: inputURL,
            webpageURL: LooseJSON.string(json["webpage_url"]),
            title: LooseJSON.string(json["title"]),
            creator: creator(json),
            uploadDate: LooseJSON.string(json["upload_date"]),
            durationSeconds: LooseJSON.double(json["duration"]),
            width: LooseJSON.int(json["width"]),
            height: LooseJSON.int(json["height"]),
            fps: LooseJSON.double(json["fps"]),
            videoCodec: LooseJSON.string(json["vcodec"]),
            audioCodec: LooseJSON.string(json["acodec"]),
            formatID: LooseJSON.string(json["format_id"]),
            thumbnailURL: LooseJSON.string(json["thumbnail"]),
            formats: formats.sorted {
                ($0.pixels, $0.totalBitrateKbps ?? 0) > ($1.pixels, $1.totalBitrateKbps ?? 0)
            }
        )
    }
}
