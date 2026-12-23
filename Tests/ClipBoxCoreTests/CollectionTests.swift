import XCTest
@testable import ClipBoxCore

final class CollectionTests: XCTestCase {
    private let chrome = BrowserSession(browser: .chrome)

    private func bookmarks(limit: Int? = 50, types: MediaTypeSelection = .all) throws -> CollectionRequest {
        try CollectionRequest(collections: [.xBookmarks], session: chrome, handle: "ExampleUser", mediaTypes: types, limit: limit)
    }

    func testYouTubeSyncDownloadsOnlyWhatIsNotArchived() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("feed", #"[{"id":"old123","title":"Old"},{"id":"new456","title":"New"}]"#)
        try await tools.archive.record(
            media: MediaMetadata(site: "youtube", mediaID: "old123", inputURL: "https://www.youtube.com/watch?v=old123"),
            status: .downloaded, outputPath: "/Volumes/Offline/old.mp4"
        )
        let service = try tools.collections()
        let request = try CollectionRequest(
            collections: [.youtubeLiked], session: BrowserSession(browser: .chrome, profile: "Profile 1")
        )

        let dryRun = try await service.sync(request, outputDirectory: temp, dryRun: true)
        XCTAssertEqual(dryRun.unarchived, 1)
        let untouched = try await tools.archive.count()
        XCTAssertEqual(untouched, 1)

        let result = try await service.sync(request, outputDirectory: temp)
        XCTAssertEqual(result.downloaded, 1)
        XCTAssertEqual(result.skippedAlreadyArchived, 1)
        XCTAssertTrue(result.isComplete)
        let members = try await tools.archive.collectionCount(site: "youtube", collectionName: "liked")
        XCTAssertEqual(members, 2)
        XCTAssertTrue(tools.calls("yt-dlp").allSatisfy { $0.contains("chrome:Profile 1") })
    }

    func testXKeepsMediaTypesApartAndNamesFilesFromThePost() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("bookmarks", FakeTools.listing(
            FakeTools.video("9001", post: "7001"), FakeTools.photo("PhotoABC", post: "7001"),
            FakeTools.animation("AnimXYZ", post: "7001")
        ))
        let service = try tools.collections()

        let still = try await service.scan(try bookmarks(types: MediaTypeSelection(types: [.photo, .video])))
        XCTAssertEqual(still.items.map(\.item.mediaType), [.video, .photo])

        let result = try await service.sync(try bookmarks(), outputDirectory: temp)
        XCTAssertEqual(result.downloaded, 3)
        for (id, name) in [
            ("9001", "x_424242_2026-09-08_@ExampleUser_9001_1280x720.mp4"),
            ("PhotoABC", "x_424242_2026-09-08_@ExampleUser_PhotoABC_2048x1365.jpg"),
            ("AnimXYZ", "x_424242_2026-09-08_@ExampleUser_AnimXYZ_640x360.mp4"),
        ] {
            let record = try await tools.archive.record(identity: ArchiveIdentity(site: "twitter", mediaID: id))
            XCTAssertEqual(record?.sourceID, "7001")
            XCTAssertEqual(record?.outputPath.map { URL(fileURLWithPath: $0).lastPathComponent }, name)
        }
    }

    func testItemInLikesAndBookmarksIsDownloadedOnceButBelongsToBoth() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("likes", FakeTools.listing(FakeTools.video("9001", post: "7001"), FakeTools.video("9002", post: "7002")))
        try tools.set("bookmarks", FakeTools.listing(FakeTools.video("9001", post: "7001"), FakeTools.video("9003", post: "7003")))
        let request = try CollectionRequest(collections: [.xLikes, .xBookmarks], session: chrome, handle: "@ExampleUser")

        let result = try await tools.collections().sync(request, outputDirectory: temp)
        XCTAssertEqual(result.scannedOccurrences, 4)
        XCTAssertEqual(result.duplicatesCollapsed, 1)
        XCTAssertEqual(result.downloaded, 3)
        for name in ["likes", "bookmarks"] {
            let count = try await tools.archive.collectionCount(site: "twitter", collectionName: name, ownerID: "424242")
            XCTAssertEqual(count, 2)
        }
    }

    func testInstagramSavedAndPostLinkShareOneIdentity() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("saved", """
        [[3,"https://cdn.example.invalid/9001.mp4",{"media_id":"9001","post_id":"7001","post_shortcode":"SavedABC","post_url":"https://www.instagram.com/reel/SavedABC/","username":"ExampleCreator","type":"reel","extension":"mp4"}],
         [3,"https://cdn.example.invalid/9002.jpg",{"media_id":"9002","post_id":"7002","post_shortcode":"SavedDEF","post_url":"https://www.instagram.com/p/SavedDEF/","username":"ExampleCreator","type":"post","extension":"jpg"}]]
        """)
        let request = try CollectionRequest(collections: [.instagramSaved], session: chrome)
        let result = try await tools.collections().sync(request, outputDirectory: temp)
        XCTAssertEqual(result.downloaded, 1, "Only videos are imported from Instagram Saved")

        let link = try await tools.links().inspect(url: "https://www.instagram.com/reel/SavedABC/")
        XCTAssertEqual(link.assets.first?.id, "instagram:9001")
        XCTAssertTrue(link.assets.first?.alreadyDownloaded == true)
    }

    func testPreviewDownloadsExactlyTheReviewedItemsOnce() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("bookmarks", FakeTools.listing(FakeTools.video("9001", post: "7001")))
        try tools.set("bookmarks-2", FakeTools.listing(FakeTools.video("9002", post: "7002")))
        try tools.set("more", "")
        let service = try tools.collections()

        let first = try await service.beginPreview(try bookmarks())
        XCTAssertEqual(first.hasMore, [.xBookmarks])
        let auth = try IssueJournal(archive: tools.archive).report().operations.first { $0.stage == .scan }?.browserAuth
        XCTAssertEqual(auth?.last.cookieLoads, 2, "Checking the account and listing read cookies once each")
        let second = try await service.loadMore(.xBookmarks)
        XCTAssertEqual(second.result.items.map(\.item.mediaID), ["9001", "9002"])
        XCTAssertTrue(second.hasMore.isEmpty)

        // Something saved after the review is not part of it.
        try tools.set("bookmarks", FakeTools.listing(FakeTools.video("9001", post: "7001"), FakeTools.video("9003", post: "7003")))
        let reviewed = try await service.syncPreview(outputDirectory: temp)
        XCTAssertEqual(reviewed.downloaded, 2)
        do {
            _ = try await service.syncPreview(outputDirectory: temp)
            XCTFail("A preview is used once")
        } catch CollectionPreviewError.expired {}
        let next = try await service.sync(try bookmarks(), outputDirectory: temp)
        XCTAssertEqual(next.downloaded, 1)
        XCTAssertEqual(next.skippedAlreadyArchived, 1)
    }

    func testFailedPreviewReplacesTheEarlierOneAndRecordsWhereItFailed() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("bookmarks", "[]")
        let service = try tools.collections()
        _ = try await service.beginPreview(try bookmarks())
        try tools.set("bookmarks-error", "CLIPBOX_BOUNDARY {\"phase\":\"response\",\"failure\":\"KeyError\"}\nsynthetic extractor error\n")
        do {
            _ = try await service.beginPreview(try bookmarks())
            XCTFail("Expected a failed listing")
        } catch is GalleryDlError {}
        do {
            _ = try await service.syncPreview(outputDirectory: temp)
            XCTFail("Expected no preview")
        } catch CollectionPreviewError.expired {}
        let evidence = try IssueJournal(archive: tools.archive).report().operations.first { $0.stage == .scan }?.lastFailedBridge
        XCTAssertEqual(evidence?.phase, .response)
        XCTAssertEqual(evidence?.failure, .keyError)
    }

    func testWrongAccountStopsBeforeListing() async throws {
        let tools = try FakeTools(in: makeTemporaryDirectory())
        try tools.set("identity", FakeTools.identity("DifferentUser"))
        do {
            _ = try await tools.collections().beginPreview(try bookmarks())
            XCTFail("Expected an account mismatch")
        } catch GalleryDlError.accountMismatch {}
        XCTAssertTrue(tools.calls("gallery-dl").isEmpty)
    }

    func testRetryRepeatsOnlyFailuresAndKeepsWhatIsStillFailing() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("feed", #"[{"id":"good"},{"id":"bad1"},{"id":"bad2"}]"#)
        try tools.set("fail-bad1", "")
        try tools.set("fail-bad2", "")
        let service = try tools.collections()
        let request = try CollectionRequest(collections: [.youtubeLiked], session: chrome)
        let first = try await service.sync(request, outputDirectory: temp)
        XCTAssertEqual(first.downloaded, 1)
        XCTAssertEqual(first.failures.map(\.mediaID), ["bad1", "bad2"])
        let issue = try IssueJournal(archive: tools.archive).report().issues.first
        XCTAssertEqual(issue?.scope, .youtube)
        XCTAssertEqual(issue?.occurrences, 2)
        XCTAssertEqual(issue?.affectedRuns, 1)

        try tools.clear("fail-bad1")
        let second = try await service.retry(first.failures, request: request, outputDirectory: temp)
        XCTAssertEqual(second.attempted, 2)
        XCTAssertEqual(second.downloaded, 1)
        XCTAssertEqual(second.failures.map(\.mediaID), ["bad2"])
    }

    func testStoppedRetryKeepsEveryItemRetryable() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("feed", #"[{"id":"one"},{"id":"two"}]"#)
        try tools.set("fail-one", "")
        try tools.set("fail-two", "")
        let service = try tools.collections()
        let request = try CollectionRequest(collections: [.youtubeLiked], session: chrome)
        let failures = try await service.sync(request, outputDirectory: temp).failures
        let result = try await service.retry(failures, request: request, outputDirectory: temp) { progress in
            if progress.stage == .downloading { withUnsafeCurrentTask { $0?.cancel() } }
        }
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.remaining, 2)
        XCTAssertEqual(result.failures.map(\.mediaID), ["one", "two"])
    }

    func testRateLimitStopsTheRunAndIsRemembered() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("bookmarks", FakeTools.listing(FakeTools.video("9201", post: "8201"), FakeTools.video("9202", post: "8202")))
        try tools.set("status-error", "HTTP 429 rate limit retry-after: 120")
        try tools.set("curl-status", "403")
        let service = try tools.collections()
        let result = try await service.sync(try bookmarks(), outputDirectory: temp)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.remaining, 1)
        XCTAssertFalse(result.cancelled)
        XCTAssertNotNil(result.stoppedReason)
        XCTAssertEqual(tools.calls("curl").count, 1)
        let journal = IssueJournal(archive: tools.archive)
        XCTAssertEqual(try journal.report().issues.first?.kind, .rateLimited)
        XCTAssertNil(try journal.next(), "A site's limit is not a defect to work on")
        do {
            _ = try await service.scan(try bookmarks())
            XCTFail("Expected the pause to be respected")
        } catch XWorkCoordinatorError.cooldown {}
    }

    func testFullHistoryContinuesInANewServiceAfterBeingStopped() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        try tools.set("bookmarks", FakeTools.listing(
            FakeTools.video("9301", post: "8301"), FakeTools.video("9302", post: "8302"), FakeTools.video("9303", post: "8303")
        ))
        // The first post answers for all three when they are looked up again.
        try tools.set("status", FakeTools.listing(FakeTools.video("9302", post: "8302"), FakeTools.video("9303", post: "8303")))
        try tools.set("curl-hang-at", "2")
        let request = try bookmarks(limit: nil)
        let service = try tools.collections()
        let task = Task { try await service.sync(request, outputDirectory: temp) }
        try await waitUntil { tools.calls("curl").count >= 2 }
        task.cancel()
        let stopped = try await task.value
        XCTAssertEqual(stopped.downloaded, 1)
        XCTAssertEqual(stopped.remaining, 2)
        XCTAssertTrue(stopped.cancelled)

        let resumed = try await tools.collections().sync(request, outputDirectory: temp)
        XCTAssertEqual(resumed.downloaded, 2)
        XCTAssertTrue(resumed.isComplete)
        let count = try await tools.archive.count()
        XCTAssertEqual(count, 3)
    }

    func testRequestRejectsWhatCouldNeverRun() {
        XCTAssertThrowsError(try CollectionRequest(collections: [.xLikes], session: chrome)) { error in
            guard case GalleryDlError.missingAccountName = error else { return XCTFail("Unexpected: \(error)") }
        }
        XCTAssertThrowsError(try CollectionRequest(collections: [.xBookmarks, .youtubeLiked], session: chrome))
        XCTAssertThrowsError(try CollectionRequest(
            collections: [.instagramSaved], session: chrome, mediaTypes: MediaTypeSelection(types: [.photo])
        ))
    }
}
