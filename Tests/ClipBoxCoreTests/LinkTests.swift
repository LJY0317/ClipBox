import XCTest
@testable import ClipBoxCore

final class LinkTests: XCTestCase {
    private let page = "https://www.youtube.com/watch?v=abc123"

    func testVideoIsInspectedDownloadedWithProgressAndNotDownloadedTwice() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        let service = try tools.links()
        let session = BrowserSession(browser: .chrome, profile: "Profile 1")

        let first = try await service.inspect(url: page, session: session)
        let asset = try XCTUnwrap(first.assets.first)
        XCTAssertEqual(asset.id, "youtube:abc123")
        XCTAssertEqual(asset.media.formats.first?.resolutionDescription, "1920x1080")
        XCTAssertFalse(asset.alreadyDownloaded)

        let progress = Recorder()
        let outcome = try await service.download(asset, session: session, outputDirectory: temp) { progress.add($0) }
        guard case .downloaded(_, let path) = outcome else { return XCTFail("Expected a download") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(progress.values.first?.fraction, 0.25)
        XCTAssertTrue(tools.calls("yt-dlp").allSatisfy { $0.contains("--cookies-from-browser chrome:Profile 1") })

        let again = try await service.inspect(url: page)
        XCTAssertTrue(again.assets[0].alreadyDownloaded)
        let skipped = try await service.download(again.assets[0], outputDirectory: temp)
        guard case .skippedAlreadyArchived(_, let previous) = skipped else { return XCTFail("Expected a skip") }
        XCTAssertEqual(previous, path)
        let forced = try await service.download(again.assets[0], outputDirectory: temp, force: true)
        guard case .downloaded = forced else { return XCTFail("Expected a forced download") }
    }

    /// yt-dlp exits 0 when it could not join video and audio, leaving no finished file.
    func testReportedButMissingFileIsNotRecordedAsDownloaded() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("no-output", "")
        let service = try tools.links()
        let asset = try await service.inspect(url: page).assets[0]
        do {
            _ = try await service.download(asset, outputDirectory: temp)
            XCTFail("Expected a missing output error")
        } catch YtDlpError.outputMissing {}
        let status = try await tools.archive.record(identity: asset.media.archiveIdentity)?.status
        XCTAssertEqual(status, .failed)
    }

    func testDownloadNeedsFfmpegBeforeStarting() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        let client = YtDlpClient(executableURL: temp.appendingPathComponent("yt-dlp"), ffmpegURL: nil)
        do {
            _ = try await client.download(url: page, outputDirectory: temp, session: nil)
            XCTFail("Expected a missing ffmpeg error")
        } catch YtDlpError.mergerUnavailable {}
        XCTAssertTrue(tools.calls("yt-dlp").isEmpty)
    }

    func testStoppedDownloadKeepsThePartialFileAndStaysUnfinished() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("hang", "")
        let service = try tools.links()
        let asset = try await service.inspect(url: page).assets[0]
        let task = Task { try await service.download(asset, outputDirectory: temp) }
        let partial = temp.appendingPathComponent("abc123.part").path
        try await waitUntil { FileManager.default.fileExists(atPath: partial) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial))
        let record = try await tools.archive.record(identity: asset.media.archiveIdentity)
        XCTAssertEqual(record?.status, .discovered)
        XCTAssertNil(record?.lastError)
    }

    func testOnlyTheChosenItemOfAnXPostIsDownloaded() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        // A quoted post comes along in the answer; it was not asked for.
        try tools.set("status", FakeTools.listing(
            FakeTools.video("9001", post: "7001"), FakeTools.photo("PhotoABC", post: "7001"),
            FakeTools.animation("AnimXYZ", post: "7001"), FakeTools.video("9009", post: "7009")
        ))
        let service = try tools.links()
        let assets = try await service.inspect(url: "https://x.com/ExampleUser/status/7001").assets
        XCTAssertEqual(assets.map(\.mediaType), [.video, .photo, .animated])
        guard case .downloaded(let media, _) = try await service.download(assets[1], outputDirectory: temp) else {
            return XCTFail("Expected a download")
        }
        XCTAssertEqual(media.mediaID, "PhotoABC")
        let count = try await tools.archive.count()
        XCTAssertEqual(count, 1)
    }

    func testExpiredMediaAddressIsRefreshedOnceFromItsPost() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("status", FakeTools.listing(FakeTools.video("9001", post: "7001")))
        let service = try tools.links()
        let asset = try await service.inspect(url: "https://x.com/ExampleUser/status/7001").assets[0]
        try tools.set("curl-fail-once", "403")
        guard case .downloaded = try await service.download(asset, outputDirectory: temp) else {
            return XCTFail("Expected a download after refreshing")
        }
        XCTAssertEqual(tools.calls("gallery-dl").count, 2)
        XCTAssertEqual(tools.calls("curl").count, 2)
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TransferProgress] = []
    var values: [TransferProgress] { lock.withLock { stored } }
    func add(_ value: TransferProgress) { lock.withLock { stored.append(value) } }
}
