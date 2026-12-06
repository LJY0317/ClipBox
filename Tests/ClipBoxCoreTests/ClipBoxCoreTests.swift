import Foundation
import SQLite3
import XCTest
@testable import ClipBoxCore

final class ClipBoxCoreTests: XCTestCase {
    func testArchiveIdentityPreservesLargeNumericLookingIDsAsStrings() {
        let identity = ArchiveIdentity(
            site: "example",
            mediaID: "1965423400123456789"
        )

        XCTAssertEqual(identity.mediaID, "1965423400123456789")
    }

    func testFilenameSanitizerPreservesSpacesAndReplacesUnsafeCharacters() {
        XCTAssertEqual(
            FilenameSanitizer.sanitize("A readable title [abc123]"),
            "A readable title [abc123]"
        )
        XCTAssertEqual(
            FilenameSanitizer.sanitize("A/B:C?D*E"),
            "A_B_C_D_E"
        )
        XCTAssertEqual(
            FilenameSanitizer.sanitize("@ExampleUser"),
            "@ExampleUser"
        )
    }

    func testPreferencesDefaultToDownloadsClipBox() {
        let preferences = ClipBoxPreferences()
        XCTAssertEqual(
            preferences.resolvedOutputDirectory.lastPathComponent,
            "ClipBox"
        )
    }

    func testMediaTypeSelectionDefaultsToCompleteVisualArchive() {
        let selection = MediaTypeSelection.defaultSelection
        XCTAssertTrue(selection.contains(.video))
        XCTAssertTrue(selection.contains(.photo))
        XCTAssertTrue(selection.contains(.animated))
    }

    func testArchiveStoreRecordsAndFindsDownloadedMediaWithoutCheckingFilePresence() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("history.sqlite3"))
        let media = makeMedia()

        try await store.record(
            media: media,
            status: .downloaded,
            outputPath: "/Volumes/Offline Archive/Fake Video [1965423400123456789].mp4"
        )

        let isDownloaded = try await store.downloaded(identity: media.archiveIdentity)
        XCTAssertTrue(isDownloaded)
        let record = try await store.record(identity: media.archiveIdentity)
        XCTAssertEqual(record?.mediaID, "1965423400123456789")
        XCTAssertEqual(record?.status, .downloaded)
        XCTAssertEqual(record?.outputPath, "/Volumes/Offline Archive/Fake Video [1965423400123456789].mp4")
        let count = try await store.count()
        XCTAssertEqual(count, 1)
    }

    func testYtDlpClientParsesFormatsAndServiceSkipsSecondDownload() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let fakeYtDlp = temp.appendingPathComponent("yt-dlp")
        try fakeYtDlpScript.write(to: fakeYtDlp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeYtDlp.path
        )

        let client = YtDlpClient(executableURL: fakeYtDlp)
        let media = try await client.inspect(url: "https://media.example.invalid/watch/123")
        XCTAssertEqual(media.site, "exampleextractor")
        XCTAssertEqual(media.mediaID, "1965423400123456789")
        XCTAssertEqual(media.formats.first?.resolutionDescription, "1920x1080")

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try ClipBoxService(archive: store, ytDlp: client)

        let first = try await service.download(
            url: "https://media.example.invalid/watch/123",
            outputDirectory: temp
        )
        guard case .downloaded(_, let firstPath) = first else {
            return XCTFail("Expected first request to download")
        }
        XCTAssertTrue(firstPath.contains("Fake Video"))

        let second = try await service.download(
            url: "https://media.example.invalid/watch/123",
            outputDirectory: temp
        )
        guard case .skippedAlreadyArchived(_, let previousPath) = second else {
            return XCTFail("Expected second request to be skipped")
        }
        XCTAssertEqual(previousPath, firstPath)
        let count = try await store.count()
        XCTAssertEqual(count, 1)
    }

    func testSingleXPostInspectionReturnsSelectableAssetsAndDownloadsOnlyChosenAsset() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let gallery = temp.appendingPathComponent("gallery-dl")
        try fakeGalleryDlScript.write(to: gallery, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gallery.path)
        let curl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try ClipBoxService(
            archive: store,
            ytDlp: YtDlpClient(executableURL: nil),
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl)
        )

        let inspection = try await service.inspectLink(
            url: "https://x.com/ExampleUser/status/7001"
        )
        XCTAssertEqual(inspection.assets.count, 4)
        XCTAssertEqual(Set(inspection.assets.map(\.mediaType)), Set([.video, .photo, .animated]))
        XCTAssertTrue(inspection.assets.allSatisfy { !$0.alreadyDownloaded })

        guard let photo = inspection.assets.first(where: { $0.mediaType == .photo }) else {
            return XCTFail("Expected a photo asset")
        }
        let outcome = try await service.download(asset: photo, outputDirectory: temp)
        guard case .downloaded(let media, let path) = outcome else {
            return XCTFail("Expected the chosen photo to download")
        }
        XCTAssertEqual(media.mediaID, "PhotoTokenABC")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        let recordCount = try await store.count()
        XCTAssertEqual(recordCount, 1)
        let photoDownloaded = try await store.downloaded(identity: photo.media.archiveIdentity)
        XCTAssertTrue(photoDownloaded)
        for asset in inspection.assets where asset.id != photo.id {
            let otherDownloaded = try await store.downloaded(identity: asset.media.archiveIdentity)
            XCTAssertFalse(otherDownloaded)
        }
    }

    func testDownloadedArchiveRecordIsNotDowngradedByLaterFailure() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let media = makeMedia()
        try await store.record(media: media, status: .downloaded, outputPath: "/archive/final.mp4")
        try await store.record(media: media, status: .failed, error: "synthetic retry failure")
        let record = try await store.record(identity: media.archiveIdentity)
        XCTAssertEqual(record?.status, .downloaded)
        XCTAssertEqual(record?.outputPath, "/archive/final.mp4")
        XCTAssertNil(record?.lastError)
    }

    func testYtDlpCancellationPreservesPartialAndRetryableArchiveState() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let partial = temp.appendingPathComponent("synthetic.part")
        let executable = temp.appendingPathComponent("yt-dlp")
        let script = """
        #!/bin/sh
        case " $* " in
          *" --dump-single-json "*)
            echo '{"id":"cancel123","display_id":"cancel123","extractor_key":"Youtube","webpage_url":"https://www.youtube.com/watch?v=cancel123","title":"Cancelable","format_id":"720","formats":[]}'
            exit 0
            ;;
          *" --print "*)
            printf partial > '\(partial.path)'
            exec /bin/sleep 20
            ;;
        esac
        exit 2
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try ClipBoxService(archive: store, ytDlp: YtDlpClient(executableURL: executable))
        let task = Task {
            try await service.download(url: "https://www.youtube.com/watch?v=cancel123", outputDirectory: temp)
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: partial.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path), "fake yt-dlp never entered the download phase")
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        let record = try await store.record(identity: ArchiveIdentity(site: "youtube", mediaID: "cancel123"))
        XCTAssertEqual(record?.status, .downloading)
    }

    func testFirstXPreviewStopsBeforeListingOnAccountMismatch() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let marker = temp.appendingPathComponent("listed")
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"DifferentUser","serverVerified":true}'; exit 0 ;;
        esac
        touch '\(marker.path)'
        echo '[]'
        """)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            xWorkDirectory: temp.appendingPathComponent("coord"))
        do {
            _ = try await service.beginPagedXPreview(collections: [.xBookmarks], accountName: "ExampleUser",
                cookiesFromBrowser: .chrome)
            XCTFail("Expected account mismatch")
        } catch GalleryDlError.accountMismatch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let observation = try IssueJournal(archive: store).report().operations.first { $0.stage == .scan }
        XCTAssertEqual(observation?.browserAuth?.last.cookieLoads, 1)
    }

    func testFailedNewPreviewDiscardsEarlierPlanAndRecordsBoundary() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let flag = temp.appendingPathComponent("fail")
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'; exit 0 ;;
        esac
        if [ -f '\(flag.path)' ]; then
          echo 'CLIPBOX_BOUNDARY {"phase":"response","failure":"KeyError"}' >&2
          echo 'synthetic extractor error' >&2
          exit 1
        fi
        echo '[]'
        """)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            xWorkDirectory: temp.appendingPathComponent("coord"))
        _ = try await service.beginPagedXPreview(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: .chrome)
        try Data().write(to: flag)
        do {
            _ = try await service.beginPagedXPreview(collections: [.xBookmarks], accountName: "ExampleUser",
                cookiesFromBrowser: .chrome)
            XCTFail("Expected failed refresh")
        } catch {}
        let stale = try await service.syncLoadedXPreview(collections: [.xBookmarks],
            accountName: "ExampleUser", cookiesFromBrowser: .chrome)
        XCTAssertNil(stale)
        let evidence = try IssueJournal(archive: store).report().operations.first { $0.stage == .scan }
        XCTAssertEqual(evidence?.lastFailedBridge?.phase, .response)
        XCTAssertEqual(evidence?.lastFailedBridge?.failure, .keyError)
        XCTAssertEqual(evidence?.lastFailedBridge?.exitCode, 1)
    }

    func testConsumedXPreviewDoesNotHideNewItemOnNextSync() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let state = temp.appendingPathComponent("state")
        try "old".write(to: state, atomically: true, encoding: .utf8)
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'; exit 0 ;;
        esac
        if [ "$(cat '\(state.path)')" = "new" ]; then
          cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9101/old.mp4",{"tweet_id":8101,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}],[3,"https://video.twimg.com/ext_tw_video/9102/new.mp4",{"tweet_id":8102,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        else
          cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9101/old.mp4",{"tweet_id":8101,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        fi
        """)
        let curl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl),
            xWorkDirectory: temp.appendingPathComponent("coord"))
        let session: BrowserCookieSource = .chrome
        _ = try await service.beginPagedXPreview(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: session, pageSize: 50)
        let auth = try IssueJournal(archive: store).report().operations.first { $0.stage == .scan }?.browserAuth
        XCTAssertEqual(auth?.observedRuns, 1)
        XCTAssertEqual(auth?.last.cookieLoads, 2)
        XCTAssertEqual(auth?.last.keychainRequests, 2)
        XCTAssertEqual(auth?.last.securityCommands, 2)
        let first = try await service.syncLoadedXPreview(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: session, outputDirectory: temp)
        XCTAssertEqual(first?.downloaded, 1)
        try "new".write(to: state, atomically: true, encoding: .utf8)
        let second = try await service.sync(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: session, outputDirectory: temp, limit: 50)
        XCTAssertEqual(second.downloaded, 1)
        XCTAssertEqual(second.skippedAlreadyArchived, 1)
        let newItemDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "twitter", mediaID: "9102")
        )
        XCTAssertTrue(newItemDownloaded)
    }

    func testNewServiceInstanceResumesFromArchiveWithoutDuplicateXDownload() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let state = temp.appendingPathComponent("restart-state")
        try "old".write(to: state, atomically: true, encoding: .utf8)
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'; exit 0 ;;
        esac
        if [ "$(cat '\(state.path)')" = "new" ]; then
          cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9301/old.mp4",{"tweet_id":8301,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}],[3,"https://video.twimg.com/ext_tw_video/9302/new.mp4",{"tweet_id":8302,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        else
          cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9301/old.mp4",{"tweet_id":8301,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        fi
        """)
        let curl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        let database = temp.appendingPathComponent("archive.sqlite3")
        let coord = temp.appendingPathComponent("coord")

        let firstStore = try ArchiveStore(databaseURL: database)
        let firstService = try CollectionSyncService(
            archive: firstStore,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl),
            xWorkDirectory: coord
        )
        let first = try await firstService.sync(
            collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: .chrome, outputDirectory: temp, limit: 50
        )
        XCTAssertEqual(first.downloaded, 1)

        try "new".write(to: state, atomically: true, encoding: .utf8)
        let restartedStore = try ArchiveStore(databaseURL: database)
        let restartedService = try CollectionSyncService(
            archive: restartedStore,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl),
            xWorkDirectory: coord
        )
        let resumed = try await restartedService.sync(
            collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: .chrome, outputDirectory: temp, limit: 50
        )
        XCTAssertEqual(resumed.downloaded, 1)
        XCTAssertEqual(resumed.skippedAlreadyArchived, 1)
        let restartedCount = try await restartedStore.count()
        XCTAssertEqual(restartedCount, 2)
    }

    func testRetryFailuresRetriesOnlyRemainingFailedItems() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let state = temp.appendingPathComponent("retry-state")
        try "fail".write(to: state, atomically: true, encoding: .utf8)
        let executable = temp.appendingPathComponent("yt-dlp")
        let script = """
        #!/bin/sh
        case " $* " in
          *" --dump-single-json "*"retry-ok"*)
            echo '{"id":"retry-ok","display_id":"retry-ok","extractor_key":"Youtube","webpage_url":"https://www.youtube.com/watch?v=retry-ok","title":"Retry OK","format_id":"720","formats":[]}'
            exit 0
            ;;
          *" --dump-single-json "*"retry-bad"*)
            echo '{"id":"retry-bad","display_id":"retry-bad","extractor_key":"Youtube","webpage_url":"https://www.youtube.com/watch?v=retry-bad","title":"Retry Bad","format_id":"720","formats":[]}'
            exit 0
            ;;
          *" --print "*"retry-ok"*)
            echo "/tmp/retry-ok.mp4"
            exit 0
            ;;
          *" --print "*"retry-bad"*)
            if [ "$(cat '\(state.path)')" = "fail" ]; then
              echo "synthetic first-attempt failure" >&2
              exit 2
            fi
            echo "/tmp/retry-bad.mp4"
            exit 0
            ;;
        esac
        exit 2
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store, ytDlp: YtDlpClient(executableURL: executable))
        let failures = [
            CollectionSyncFailure(
                site: "youtube", mediaID: "retry-ok", title: "Retry OK",
                sourceURL: "https://www.youtube.com/watch?v=retry-ok", mediaType: .video, error: "previous failure"
            ),
            CollectionSyncFailure(
                site: "youtube", mediaID: "retry-bad", title: "Retry Bad",
                sourceURL: "https://www.youtube.com/watch?v=retry-bad", mediaType: .video, error: "previous failure"
            )
        ]
        let partial = try await service.retryFailures(
            failures, cookiesFromBrowser: .chrome, outputDirectory: temp
        )
        XCTAssertEqual(partial.downloaded, 1)
        XCTAssertEqual(partial.failed, 1)
        XCTAssertEqual(partial.failures.first?.mediaID, "retry-bad")
        XCTAssertEqual(partial.failures.first?.sourceURL, "https://www.youtube.com/watch?v=retry-bad")
        let journal = IssueJournal(archive: store)
        let observed = try journal.report()
        XCTAssertEqual(observed.issues.count, 1)
        XCTAssertEqual(observed.issues.first?.scope, .youtube)
        XCTAssertEqual(observed.issues.first?.stage, .download)
        XCTAssertEqual(observed.issues.first?.occurrences, 1)
        XCTAssertEqual(observed.issues.first?.affectedRuns, 1)
        XCTAssertEqual(observed.operations.first?.failedRuns, 1)

        try "success".write(to: state, atomically: true, encoding: .utf8)
        let retried = try await service.retryFailures(
            partial.failures, cookiesFromBrowser: .chrome, outputDirectory: temp
        )
        XCTAssertEqual(retried.downloaded, 1)
        XCTAssertEqual(retried.failed, 0)
        let retriedCount = try await store.count()
        XCTAssertEqual(retriedCount, 2)
        // A successful unrelated/later run cannot prove an earlier defect fixed.
        let afterRetry = try journal.report()
        XCTAssertEqual(afterRetry.issues.first?.occurrences, 1)
        XCTAssertEqual(afterRetry.operations.first?.completedRuns, 1)
    }

    func testXRefreshRateLimitStopsBeforeNextMediaRequest() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let calls = temp.appendingPathComponent("curl-calls")
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'; exit 0 ;;
        esac
        for input in "$@"; do
          case "$input" in
            *"/status/"*) echo 'HTTP 429 rate limit retry-after: 120' >&2; exit 1 ;;
          esac
        done
        cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9201/one.mp4",{"tweet_id":8201,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}],[3,"https://video.twimg.com/ext_tw_video/9202/two.mp4",{"tweet_id":8202,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        """)
        let curl = temp.appendingPathComponent("curl")
        try """
        #!/bin/sh
        echo x >> '\(calls.path)'
        echo 403
        exit 22
        """.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        let coord = temp.appendingPathComponent("coord")
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl), xWorkDirectory: coord)
        let result = try await service.sync(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: .chrome, outputDirectory: temp, limit: 50)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.remaining, 1)
        XCTAssertNotNil(result.stoppedReason)
        let callCount = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n").count ?? 0
        XCTAssertEqual(callCount, 1)
        let journal = IssueJournal(archive: store)
        let observed = try journal.report()
        XCTAssertEqual(observed.issues.count, 1)
        XCTAssertEqual(observed.issues.first?.kind, .rateLimited)
        XCTAssertEqual(observed.issues.first?.occurrences, 1)
        XCTAssertEqual(observed.issues.first?.disposition, .external)
        XCTAssertNil(try journal.next())
        XCTAssertGreaterThan(XWorkCoordinator.cooldownRemaining(
            scope: XWorkScope(session: BrowserSession(browser: .chrome)), directory: coord) ?? 0, 0)
    }

    func testRestartAfterCancellationSkipsCompletedMediaAndContinuesRemainingItems() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let calls = temp.appendingPathComponent("curl-calls")
        let gallery = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*) echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'; exit 0 ;;
        esac
        cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9301/one.mp4",{"tweet_id":8301,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}],[3,"https://video.twimg.com/ext_tw_video/9302/two.mp4",{"tweet_id":8302,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}],[3,"https://video.twimg.com/ext_tw_video/9303/three.mp4",{"tweet_id":8303,"author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4"}]]
        JSON
        """)
        let curl = temp.appendingPathComponent("curl")
        try """
        #!/bin/sh
        count=1
        if [ -f '\(calls.path)' ]; then count=$(( $(wc -l < '\(calls.path)') + 1 )); fi
        echo "$count" >> '\(calls.path)'
        output=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--output" ]; then shift; output="$1"; fi
          shift
        done
        printf 'synthetic mp4 data' > "$output"
        if [ "$count" -eq 2 ]; then exec /bin/sleep 20; fi
        exit 0
        """.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let coord = temp.appendingPathComponent("coord")
        let firstService = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl), xWorkDirectory: coord)
        let firstTask = Task {
            try await firstService.sync(collections: [.xBookmarks], accountName: "ExampleUser",
                cookiesFromBrowser: .chrome, outputDirectory: temp, limit: nil)
        }
        for _ in 0..<150 {
            let count = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n").count ?? 0
            if count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        firstTask.cancel()
        let first = try await firstTask.value
        XCTAssertEqual(first.downloaded, 1)
        XCTAssertEqual(first.remaining, 2)
        XCTAssertEqual(first.stoppedReason, "Cancelled")

        let secondService = try CollectionSyncService(archive: store,
            galleryDl: GalleryDlClient(executableURL: gallery),
            directDownloader: DirectMediaDownloader(executableURL: curl), xWorkDirectory: coord)
        let second = try await secondService.sync(collections: [.xBookmarks], accountName: "ExampleUser",
            cookiesFromBrowser: .chrome, outputDirectory: temp, limit: nil)
        XCTAssertEqual(second.downloaded, 2)
        // The two interrupted items are resumed before the fresh history walk. The
        // subsequent page correctly sees all three as already archived.
        XCTAssertEqual(second.skippedAlreadyArchived, 3)
        let archiveCount = try await store.count()
        XCTAssertEqual(archiveCount, 3)
    }

    func testFailedItemCanBeRetriedThroughSharedCollectionCore() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let ytDlp = temp.appendingPathComponent("yt-dlp")
        try fakeYtDlpScript.write(to: ytDlp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ytDlp.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store, ytDlp: YtDlpClient(executableURL: ytDlp))
        let failure = CollectionSyncFailure(site: "youtube", mediaID: "new456", title: "Brand New Video",
            sourceURL: "https://www.youtube.com/watch?v=new456", collectionName: "liked", mediaType: .video,
            error: "synthetic first-attempt failure")
        let result = try await service.retryFailures([failure], cookiesFromBrowser: .chrome, outputDirectory: temp)
        XCTAssertEqual(result.downloaded, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(result.attempted, 1)
    }

    func testCancelledFailureRetryKeepsEveryUnattemptedItemRetryable() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let executable = temp.appendingPathComponent("yt-dlp")
        try "#!/bin/sh\nexit 1\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let service = try CollectionSyncService(archive: store, ytDlp: YtDlpClient(executableURL: executable))
        let failures = ["one", "two", "three"].map {
            CollectionSyncFailure(site: "youtube", mediaID: $0, title: $0,
                sourceURL: "https://www.youtube.com/watch?v=\($0)", collectionName: "liked",
                mediaType: .video, error: "synthetic failure")
        }

        let result = try await service.retryFailures(failures, cookiesFromBrowser: .chrome,
            outputDirectory: temp, progress: { progress in
                if progress.stage == .downloading && progress.completedItems == 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })

        XCTAssertEqual(result.stoppedReason, "Cancelled")
        XCTAssertEqual(result.remaining, 3)
        XCTAssertEqual(result.failures.map(\.mediaID), failures.map(\.mediaID))
        let observed = try IssueJournal(archive: store).report()
        XCTAssertTrue(observed.issues.isEmpty)
        XCTAssertEqual(observed.operations.first?.interruptedRuns, 1)
    }

    func testFailedBackupAndXLSXPreserveExistingDestination() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let failedTool = temp.appendingPathComponent("failed-ditto")
        try """
        #!/bin/sh
        echo 'partial output' > "$5"
        exit 3
        """.write(to: failedTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failedTool.path)
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let backup = try BackupService(archive: store, dittoURL: failedTool)
        let history = try HistoryExchangeService(archive: store, dittoURL: failedTool)
        let previous = Data("previous valid artifact".utf8)
        let backupURL = temp.appendingPathComponent("previous.clipboxbackup")
        let xlsxURL = temp.appendingPathComponent("previous.xlsx")
        try previous.write(to: backupURL)
        try previous.write(to: xlsxURL)
        do { _ = try await backup.createBackup(at: backupURL); XCTFail("Expected packaging failure") } catch {}
        do { _ = try await history.export(to: xlsxURL); XCTFail("Expected export failure") } catch {}
        XCTAssertEqual(try Data(contentsOf: backupURL), previous)
        XCTAssertEqual(try Data(contentsOf: xlsxURL), previous)
        // A tool claiming success while emitting an invalid archive must also
        // leave the existing backup and workbook intact.
        try """
        #!/bin/sh
        echo 'not a zip' > "$5"
        exit 0
        """.write(to: failedTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failedTool.path)
        do { _ = try await backup.createBackup(at: backupURL); XCTFail("Expected invalid ZIP") } catch {}
        do { _ = try await history.export(to: xlsxURL); XCTFail("Expected invalid ZIP") } catch {}
        XCTAssertEqual(try Data(contentsOf: backupURL), previous)
        XCTAssertEqual(try Data(contentsOf: xlsxURL), previous)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: temp.path).contains { $0.hasPrefix(".clipbox-output-") })
    }

    func testPortableBackupRestoresHistoryIntoAnotherDatabaseByMerge() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let sourceStore = try ArchiveStore(databaseURL: temp.appendingPathComponent("source.sqlite3"))
        let media = makeMedia()
        try await sourceStore.record(
            media: media,
            status: .downloaded,
            outputPath: "/Volumes/Old Mac Archive/Fake Video [1965423400123456789].mp4"
        )
        _ = try await sourceStore.recordCollectionItems([
            CollectionItem(
                site: "youtube",
                collectionName: "liked",
                mediaID: media.mediaID,
                sourceURL: media.webpageURL ?? media.inputURL,
                title: media.title,
                creator: media.creator
            )
        ])

        let backupURL = temp.appendingPathComponent("portable.clipboxbackup")
        let sourceBackupService = try BackupService(archive: sourceStore)
        try Data("previous artifact".utf8).write(to: backupURL)
        let created = try await sourceBackupService.createBackup(at: backupURL)
        XCTAssertEqual(created.recordCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))

        let destinationStore = try ArchiveStore(databaseURL: temp.appendingPathComponent("destination.sqlite3"))
        let destinationBackupService = try BackupService(archive: destinationStore)
        let restored = try await destinationBackupService.restoreBackup(from: backupURL)

        XCTAssertEqual(restored.backupRecordCount, 1)
        XCTAssertEqual(restored.recordsProcessed, 1)
        XCTAssertEqual(restored.recordsAdded, 1)
        XCTAssertEqual(restored.finalRecordCount, 1)
        XCTAssertFalse(restored.preferencesRestored)

        let restoredRecord = try await destinationStore.record(identity: media.archiveIdentity)
        XCTAssertEqual(restoredRecord?.status, .downloaded)
        XCTAssertEqual(
            restoredRecord?.outputPath,
            "/Volumes/Old Mac Archive/Fake Video [1965423400123456789].mp4"
        )
        let membershipCount = try await destinationStore.collectionCount(
            site: "youtube",
            collectionName: "liked"
        )
        XCTAssertEqual(membershipCount, 1)
    }

    func testLegacyCollectionMembershipMigrationKeepsUnknownOwnerAndSeparatesVerifiedOwners() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let databaseURL = temp.appendingPathComponent("legacy-v2.sqlite3")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &db), SQLITE_OK)
        guard let db else { return XCTFail("Could not create legacy database") }
        let legacySQL = """
        CREATE TABLE collection_memberships (
            site TEXT NOT NULL,
            collection_name TEXT NOT NULL,
            media_id TEXT NOT NULL,
            source_url TEXT,
            first_seen_at TEXT NOT NULL,
            last_seen_at TEXT NOT NULL,
            PRIMARY KEY(site, collection_name, media_id)
        );
        INSERT INTO collection_memberships
        VALUES ('twitter', 'likes', 'same-media', 'https://x.com/example/status/1', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
        """
        XCTAssertEqual(sqlite3_exec(db, legacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = try ArchiveStore(databaseURL: databaseURL)
        let legacyPresent = try await store.collectionContains(
            site: "twitter", collectionName: "likes", mediaID: "same-media"
        )
        XCTAssertTrue(legacyPresent)
        let incorrectlyAssigned = try await store.collectionContains(
            site: "twitter", collectionName: "likes", mediaID: "same-media", ownerID: "111"
        )
        XCTAssertFalse(incorrectlyAssigned)

        let item = CollectionItem(
            site: "twitter",
            collectionName: "likes",
            mediaID: "same-media",
            sourceURL: "https://x.com/example/status/1"
        )
        _ = try await store.recordCollectionItems([item], ownerID: "111")
        _ = try await store.recordCollectionItems([item], ownerID: "222")

        let unknownCount = try await store.collectionCount(site: "twitter", collectionName: "likes")
        let ownerOneCount = try await store.collectionCount(site: "twitter", collectionName: "likes", ownerID: "111")
        let ownerTwoCount = try await store.collectionCount(site: "twitter", collectionName: "likes", ownerID: "222")
        XCTAssertEqual(unknownCount, 1)
        XCTAssertEqual(ownerOneCount, 1)
        XCTAssertEqual(ownerTwoCount, 1)
        let memberships = try await store.allCollectionMemberships()
        XCTAssertEqual(memberships.count, 3)
        XCTAssertEqual(Set(memberships.compactMap(\.ownerID)), Set(["111", "222"]))
        XCTAssertEqual(memberships.filter { $0.ownerID == nil }.count, 1)
    }

    func testArchiveImportDoesNotDowngradeExistingDownloadedRecord() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("history.sqlite3"))
        let media = makeMedia()

        try await store.record(
            media: media,
            status: .downloaded,
            outputPath: "/Current/Archive/Fake Video.mp4"
        )

        let failedIncoming = ArchiveRecord(
            site: media.site,
            mediaID: media.mediaID,
            sourceID: media.sourceID,
            sourceURL: media.webpageURL,
            creator: media.creator,
            title: "Older Backup Title",
            publishedAt: media.uploadDate,
            firstSeenAt: "2026-01-01T00:00:00Z",
            downloadedAt: nil,
            status: .failed,
            lastError: "old backup failure"
        )

        _ = try await store.importRecords([failedIncoming])
        let merged = try await store.record(identity: media.archiveIdentity)
        XCTAssertEqual(merged?.status, .downloaded)
        XCTAssertEqual(merged?.outputPath, "/Current/Archive/Fake Video.mp4")
        XCTAssertNil(merged?.lastError)
    }

    func testYouTubeCollectionSyncDownloadsOnlyUnarchivedItems() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let fakeYtDlp = temp.appendingPathComponent("yt-dlp")
        try fakeYtDlpScript.write(to: fakeYtDlp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeYtDlp.path
        )

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("collections.sqlite3"))
        let alreadyArchived = MediaMetadata(
            site: "youtube",
            mediaID: "old123",
            inputURL: "https://www.youtube.com/watch?v=old123",
            webpageURL: "https://www.youtube.com/watch?v=old123",
            title: "Already Archived"
        )
        try await store.record(
            media: alreadyArchived,
            status: .downloaded,
            outputPath: "/Volumes/Archive/Already Archived [old123].mp4"
        )

        let client = YtDlpClient(executableURL: fakeYtDlp)
        let service = try CollectionSyncService(archive: store, ytDlp: client)

        let preview = try await service.scan(
            collection: .youtubeLiked,
            cookiesFromBrowser: .safari,
            limit: 100
        )
        XCTAssertEqual(preview.items.count, 2)
        XCTAssertEqual(preview.unarchivedCount, 1)
        XCTAssertTrue(preview.items.first { $0.item.mediaID == "old123" }?.alreadyDownloaded == true)
        XCTAssertTrue(preview.items.first { $0.item.mediaID == "new456" }?.alreadyDownloaded == false)

        let result = try await service.sync(
            collection: .youtubeLiked,
            cookiesFromBrowser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(result.scanned, 2)
        XCTAssertEqual(result.unarchived, 1)
        XCTAssertEqual(result.downloaded, 1)
        XCTAssertEqual(result.skippedAlreadyArchived, 1)
        XCTAssertEqual(result.failed, 0)

        let collectionCount = try await store.collectionCount(site: "youtube", collectionName: "liked")
        XCTAssertEqual(collectionCount, 2)
        let newDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "youtube", mediaID: "new456")
        )
        XCTAssertTrue(newDownloaded)
        let archiveCount = try await store.count()
        XCTAssertEqual(archiveCount, 2)
    }

    func testXCollectionSyncPreservesMixedMediaAndMediaTypeFilters() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let fakeGalleryDl = try makeFakeGalleryDl(in: temp, interpreterScript: fakeGalleryInterpreterScript)

        let fakeCurl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: fakeCurl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeCurl.path
        )

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("x-collections.sqlite3"))
        let firstVideo = MediaMetadata(
            site: "twitter",
            mediaID: "9001",
            sourceID: "7001",
            inputURL: "https://x.com/ExampleUser/status/7001",
            webpageURL: "https://x.com/ExampleUser/status/7001",
            title: "Two videos in one post",
            creator: "ExampleUser",
            uploadDate: "20260908",
            width: 1280,
            height: 720,
            formatID: "gallery-dl-direct-2176000"
        )
        try await store.record(
            media: firstVideo,
            status: .downloaded,
            outputPath: "/Volumes/Archive/@ExampleUser_2026-09-08_7001_9001_1280x720.mp4"
        )

        let galleryClient = GalleryDlClient(executableURL: fakeGalleryDl)
        let directDownloader = DirectMediaDownloader(executableURL: fakeCurl)
        let service = try CollectionSyncService(
            archive: store,
            galleryDl: galleryClient,
            directDownloader: directDownloader
        )

        let preview = try await service.scan(
            collection: .xBookmarks,
            cookiesFromBrowser: .safari,
            limit: 100
        )
        XCTAssertEqual(preview.items.count, 5)
        XCTAssertEqual(preview.unarchivedCount, 4)
        XCTAssertTrue(preview.items.first { $0.item.mediaID == "9001" }?.alreadyDownloaded == true)
        XCTAssertTrue(preview.items.first { $0.item.mediaID == "9002" }?.alreadyDownloaded == false)
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "9002" }?.item.sourceID, "7001")
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "PhotoTokenABC" }?.item.mediaType, .photo)
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "AnimTokenXYZ" }?.item.mediaType, .animated)

        let photoAndVideoOnly = try await service.scan(
            collection: .xBookmarks,
            cookiesFromBrowser: .safari,
            mediaTypes: MediaTypeSelection(types: [.photo, .video]),
            limit: 100
        )
        XCTAssertEqual(photoAndVideoOnly.items.count, 4)
        XCTAssertFalse(photoAndVideoOnly.items.contains { $0.item.mediaType == .animated })

        let result = try await service.sync(
            collection: .xBookmarks,
            cookiesFromBrowser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(result.scanned, 5)
        XCTAssertEqual(result.unarchived, 4)
        XCTAssertEqual(result.downloaded, 4)
        XCTAssertEqual(result.skippedAlreadyArchived, 1)
        XCTAssertEqual(result.failed, 0)

        let secondVideoDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "twitter", mediaID: "9002")
        )
        let thirdVideoDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "twitter", mediaID: "9003")
        )
        XCTAssertTrue(secondVideoDownloaded)
        XCTAssertTrue(thirdVideoDownloaded)
        let photoDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "twitter", mediaID: "PhotoTokenABC")
        )
        let animatedDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "twitter", mediaID: "AnimTokenXYZ")
        )
        XCTAssertTrue(photoDownloaded)
        XCTAssertTrue(animatedDownloaded)

        let secondRecord = try await store.record(
            identity: ArchiveIdentity(site: "twitter", mediaID: "9002")
        )
        XCTAssertEqual(secondRecord?.sourceID, "7001")
        XCTAssertTrue(secondRecord?.outputPath?.contains("x_424242_2026-09-08_@ExampleUser_9002_1280x720.mp4") == true)

        let photoRecord = try await store.record(
            identity: ArchiveIdentity(site: "twitter", mediaID: "PhotoTokenABC")
        )
        XCTAssertTrue(photoRecord?.outputPath?.contains("x_424242_2026-09-08_@ExampleUser_PhotoTokenABC_2048x1365.jpg") == true)

        let animatedRecord = try await store.record(
            identity: ArchiveIdentity(site: "twitter", mediaID: "AnimTokenXYZ")
        )
        XCTAssertTrue(animatedRecord?.outputPath?.contains("x_424242_2026-09-08_@ExampleUser_AnimTokenXYZ_640x360.mp4") == true)

        let secondSync = try await service.sync(
            collection: .xBookmarks,
            cookiesFromBrowser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(secondSync.downloaded, 0)
        XCTAssertEqual(secondSync.skippedAlreadyArchived, 5)
    }

    func testInstagramSavedImportsVideosOnlyAndSkipsSecondDownload() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let galleryCalls = temp.appendingPathComponent("instagram-gallery-calls")

        let fakeGalleryDl = try makeFakeGalleryDl(in: temp, interpreterScript: """
        #!/bin/sh
        for input in "$@"; do
          case "$input" in
            *"instagram.com/me/saved"*)
              echo scan >> '\(galleryCalls.path)'
              cat <<'JSON'
        [
          [3,"https://cdn.example.invalid/video-9001.mp4",{"media_id":"9001","post_id":"7001","post_shortcode":"SavedVideoABC","post_url":"https://www.instagram.com/reel/SavedVideoABC/","description":"Saved example reel","username":"ExampleCreator","owner_id":"424242","date":"2026-09-20 10:00:00","type":"reel","extension":"mp4","display_url":"https://cdn.example.invalid/video-9001.jpg","width":1080,"height":1920}],
          [3,"https://cdn.example.invalid/photo-9002.jpg",{"media_id":"9002","post_id":"7002","post_shortcode":"SavedPhotoABC","post_url":"https://www.instagram.com/p/SavedPhotoABC/","description":"Saved example photo","username":"ExampleCreator","owner_id":"424242","date":"2026-09-20 11:00:00","type":"post","extension":"jpg","display_url":"https://cdn.example.invalid/photo-9002.jpg","width":1080,"height":1080}]
        ]
        JSON
              exit 0
              ;;
          esac
        done
        echo "unexpected gallery-dl input" >&2
        exit 2
        """)
        let fakeCurl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: fakeCurl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCurl.path)

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("instagram.sqlite3"))
        let service = try CollectionSyncService(
            archive: store,
            galleryDl: GalleryDlClient(executableURL: fakeGalleryDl),
            directDownloader: DirectMediaDownloader(executableURL: fakeCurl)
        )
        let videosOnly = MediaTypeSelection(types: [.video])

        let preview = try await service.scan(
            collection: .instagramSaved,
            cookiesFromBrowser: .chrome,
            mediaTypes: videosOnly,
            limit: 100
        )
        XCTAssertEqual(preview.items.count, 1)
        XCTAssertEqual(preview.items.first?.item.site, "instagram")
        XCTAssertEqual(preview.items.first?.item.collectionName, "saved")
        XCTAssertEqual(preview.items.first?.item.mediaID, "9001")
        XCTAssertEqual(preview.items.first?.item.sourceID, "7001")
        XCTAssertEqual(preview.items.first?.item.mediaType, .video)
        XCTAssertEqual(preview.items.first?.item.creator, "ExampleCreator")
        XCTAssertEqual(
            (try? String(contentsOf: galleryCalls, encoding: .utf8))?.split(separator: "\n").count,
            1
        )

        let first = try await service.sync(
            collection: .instagramSaved,
            cookiesFromBrowser: .chrome,
            outputDirectory: temp,
            mediaTypes: videosOnly,
            limit: 100
        )
        XCTAssertEqual(first.scanned, 1)
        XCTAssertEqual(first.downloaded, 1)
        XCTAssertEqual(first.failed, 0)
        XCTAssertEqual(
            (try? String(contentsOf: galleryCalls, encoding: .utf8))?.split(separator: "\n").count,
            1,
            "Preview→Sync should reuse the in-memory Instagram execution plan instead of listing Saved again"
        )
        let instagramDownloaded = try await store.downloaded(
            identity: ArchiveIdentity(site: "instagram", mediaID: "9001")
        )
        XCTAssertTrue(instagramDownloaded)

        let second = try await service.sync(
            collection: .instagramSaved,
            cookiesFromBrowser: .chrome,
            outputDirectory: temp,
            mediaTypes: videosOnly,
            limit: 100
        )
        XCTAssertEqual(second.downloaded, 0)
        XCTAssertEqual(second.skippedAlreadyArchived, 1)
        XCTAssertEqual(
            (try? String(contentsOf: galleryCalls, encoding: .utf8))?.split(separator: "\n").count,
            2,
            "A completed Sync consumes the plan so a later Sync can see newly saved items"
        )
    }

    func testXBatchSyncDeduplicatesLikesAndBookmarksButPreservesMemberships() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let fakeGalleryDl = try makeFakeGalleryDl(in: temp,
            interpreterScript: fakeGalleryOverlappingInterpreterScript)

        let fakeCurl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: fakeCurl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeCurl.path
        )

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("x-batch.sqlite3"))
        let service = try CollectionSyncService(
            archive: store,
            galleryDl: GalleryDlClient(executableURL: fakeGalleryDl),
            directDownloader: DirectMediaDownloader(executableURL: fakeCurl)
        )
        let selectedCollections: [BuiltInCollection] = [.xLikes, .xBookmarks]

        let preview = try await service.scan(
            collections: selectedCollections,
            accountName: "ExampleUser",
            cookiesFromBrowser: .safari,
            limit: 100
        )
        XCTAssertEqual(preview.scannedOccurrences, 4)
        XCTAssertEqual(preview.uniqueMediaCount, 3)
        XCTAssertEqual(preview.duplicateOccurrencesCollapsed, 1)
        XCTAssertEqual(preview.unarchivedCount, 3)
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "9001" }?.collections, selectedCollections)
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "9002" }?.collections, [.xLikes])
        XCTAssertEqual(preview.items.first { $0.item.mediaID == "9003" }?.collections, [.xBookmarks])

        let firstSync = try await service.sync(
            collections: selectedCollections,
            accountName: "ExampleUser",
            cookiesFromBrowser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(firstSync.scannedOccurrences, 4)
        XCTAssertEqual(firstSync.uniqueMedia, 3)
        XCTAssertEqual(firstSync.duplicatesCollapsed, 1)
        XCTAssertEqual(firstSync.unarchived, 3)
        XCTAssertEqual(firstSync.downloaded, 3)
        XCTAssertEqual(firstSync.skippedAlreadyArchived, 0)
        XCTAssertEqual(firstSync.failed, 0)

        let archiveCount = try await store.count()
        let likesMembershipCount = try await store.collectionCount(site: "twitter", collectionName: "likes", ownerID: "424242")
        let bookmarkMembershipCount = try await store.collectionCount(site: "twitter", collectionName: "bookmarks", ownerID: "424242")
        XCTAssertEqual(archiveCount, 3)
        XCTAssertEqual(likesMembershipCount, 2)
        XCTAssertEqual(bookmarkMembershipCount, 2)

        let downloadedFiles = try FileManager.default.contentsOfDirectory(
            at: temp,
            includingPropertiesForKeys: nil
        ).filter { ["mp4", "jpg"].contains($0.pathExtension.lowercased()) }
        XCTAssertEqual(downloadedFiles.count, 3)

        let secondSync = try await service.sync(
            collections: selectedCollections,
            accountName: "ExampleUser",
            cookiesFromBrowser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(secondSync.downloaded, 0)
        XCTAssertEqual(secondSync.skippedAlreadyArchived, 3)
        XCTAssertEqual(secondSync.duplicatesCollapsed, 1)
    }

    func testGalleryDlXLikesRequiresAccountName() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let fakeGalleryDl = temp.appendingPathComponent("gallery-dl")
        try fakeGalleryDlScript.write(to: fakeGalleryDl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeGalleryDl.path
        )

        let client = GalleryDlClient(executableURL: fakeGalleryDl)
        do {
            _ = try await client.scanCollection(
                .xLikes,
                cookiesFromBrowser: .safari,
                limit: 10
            )
            XCTFail("Expected X Likes without an account name to fail")
        } catch let error as GalleryDlError {
            guard case .missingAccountName = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testGalleryDlMapsXAuthRequiredToSelectedBrowserGuidance() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let fakeGalleryDl = temp.appendingPathComponent("gallery-dl")
        try """
        #!/bin/sh
        cat <<'JSON'
        [[-1,{"error":"AuthRequired","message":"authenticated cookies needed to access this timeline"}]]
        JSON
        """.write(to: fakeGalleryDl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeGalleryDl.path
        )

        let client = GalleryDlClient(executableURL: fakeGalleryDl)
        do {
            _ = try await client.scanCollection(
                .xBookmarks,
                cookiesFromBrowser: .safari,
                limit: 1
            )
            XCTFail("Expected X authentication failure")
        } catch let error as GalleryDlError {
            guard case .authenticationRequired(.safari) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(error.localizedDescription.contains("Safari"))
            XCTAssertFalse(error.localizedDescription.contains("Full Disk Access"))
        }
    }

    func testXLikesCollectionURLAcceptsHandleWithOrWithoutAtPrefix() {
        XCTAssertEqual(
            BuiltInCollection.xLikes.collectionURL(accountName: "ExampleUser"),
            "https://x.com/ExampleUser/likes"
        )
        XCTAssertEqual(
            BuiltInCollection.xLikes.collectionURL(accountName: "@ExampleUser"),
            "https://x.com/ExampleUser/likes"
        )
    }

    func testHistoryExchangePreservesLargeIDsAndSpreadsheetTextSafety() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let sourceStore = try ArchiveStore(databaseURL: temp.appendingPathComponent("exchange-source.sqlite3"))
        let media = MediaMetadata(
            site: "twitter",
            mediaID: "1965423400123456789",
            sourceID: "1965423456789012345",
            inputURL: "https://x.com/ExampleUser/status/1965423456789012345",
            webpageURL: "https://x.com/ExampleUser/status/1965423456789012345",
            title: "=HYPERLINK(\"https://example.invalid\",\"not a formula\")",
            creator: "ExampleUser",
            uploadDate: "20260908",
            width: 1920,
            height: 1080,
            formatID: "http-2176"
        )
        try await sourceStore.record(
            media: media,
            status: .downloaded,
            outputPath: "/Volumes/Archive/Example [1965423400123456789].mp4"
        )

        let exchange = try HistoryExchangeService(archive: sourceStore)
        let csvURL = temp.appendingPathComponent("history.csv")
        let jsonlURL = temp.appendingPathComponent("history.jsonl")
        let xlsxURL = temp.appendingPathComponent("history.xlsx")

        let csvResult = try await exchange.export(to: csvURL, format: .csv)
        let jsonlResult = try await exchange.export(to: jsonlURL, format: .jsonl)
        let xlsxResult = try await exchange.export(to: xlsxURL, format: .xlsx)
        XCTAssertEqual(csvResult.recordCount, 1)
        XCTAssertEqual(jsonlResult.recordCount, 1)
        XCTAssertEqual(xlsxResult.recordCount, 1)

        let csvText = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(csvText.contains("1965423400123456789"))
        XCTAssertTrue(csvText.contains("'=HYPERLINK"))

        let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
        let sheetResult = try ProcessRunner.run(
            executable: unzip,
            arguments: ["-p", xlsxURL.path, "xl/worksheets/sheet1.xml"]
        )
        XCTAssertEqual(sheetResult.exitCode, 0)
        XCTAssertTrue(sheetResult.stdout.contains("t=\"inlineStr\""))
        XCTAssertTrue(sheetResult.stdout.contains("1965423400123456789"))

        let csvStore = try ArchiveStore(databaseURL: temp.appendingPathComponent("csv-import.sqlite3"))
        let csvImporter = try HistoryExchangeService(archive: csvStore)
        let csvImport = try await csvImporter.importHistory(from: csvURL)
        XCTAssertEqual(csvImport.recordsAdded, 1)
        let csvRecord = try await csvStore.record(
            identity: ArchiveIdentity(site: "twitter", mediaID: "1965423400123456789")
        )
        XCTAssertEqual(csvRecord?.sourceID, "1965423456789012345")
        XCTAssertEqual(csvRecord?.title, "=HYPERLINK(\"https://example.invalid\",\"not a formula\")")

        let jsonStore = try ArchiveStore(databaseURL: temp.appendingPathComponent("json-import.sqlite3"))
        let jsonImporter = try HistoryExchangeService(archive: jsonStore)
        let jsonImport = try await jsonImporter.importHistory(from: jsonlURL)
        XCTAssertEqual(jsonImport.recordsAdded, 1)
        let jsonRecord = try await jsonStore.record(
            identity: ArchiveIdentity(site: "twitter", mediaID: "1965423400123456789")
        )
        XCTAssertEqual(jsonRecord?.mediaID, "1965423400123456789")
        XCTAssertEqual(jsonRecord?.status, .downloaded)
    }

    func testPrivateAdapterScaffoldLivesInExternalRuntimeDirectory() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let adapterRoot = temp.appendingPathComponent("adapters", isDirectory: true)
        let manager = PrivateAdapterManager(rootDirectory: adapterRoot)

        let directory = try await manager.initialize(id: "ai-test-adapter")
        XCTAssertEqual(directory.deletingLastPathComponent().standardizedFileURL, adapterRoot.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("adapter.json").path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("adapter.py").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("AGENT_INSTRUCTIONS.md").path))

        let manifest = try await manager.manifest(id: "ai-test-adapter")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.id, "ai-test-adapter")
        XCTAssertEqual(manifest.collections.first?.id, "favorites")

        let doctor = try await manager.doctor(id: "ai-test-adapter")
        XCTAssertFalse(doctor.ok)
        XCTAssertTrue(doctor.message?.contains("not implemented") == true)
    }

    func testPrivateAdapterSyncUsesAdapterNamespaceAndSkipsSecondRun() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let adapterRoot = temp.appendingPathComponent("adapters", isDirectory: true)
        let manager = PrivateAdapterManager(rootDirectory: adapterRoot)
        let adapterDirectory = try await manager.initialize(id: "synthetic-private")

        let adapterExecutable = adapterDirectory.appendingPathComponent("adapter.py")
        try privateAdapterTestScript.write(to: adapterExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: adapterExecutable.path
        )

        let fakeCurl = temp.appendingPathComponent("curl")
        try fakeCurlScript.write(to: fakeCurl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeCurl.path
        )

        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("private.sqlite3"))
        let service = try PrivateAdapterSyncService(
            manager: manager,
            archive: store,
            directDownloader: DirectMediaDownloader(executableURL: fakeCurl)
        )

        let preview = try await service.scan(
            adapterID: "synthetic-private",
            collection: "favorites",
            browser: .safari,
            limit: 100
        )
        XCTAssertEqual(preview.items.count, 2)
        XCTAssertEqual(preview.unarchivedCount, 2)

        let firstSync = try await service.sync(
            adapterID: "synthetic-private",
            collection: "favorites",
            browser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(firstSync.downloaded, 2)
        XCTAssertEqual(firstSync.skippedAlreadyArchived, 0)
        XCTAssertEqual(firstSync.failed, 0)

        let customRecord = try await store.record(
            identity: ArchiveIdentity(site: "custom:synthetic-private", mediaID: "private-media-001")
        )
        XCTAssertEqual(customRecord?.status, .downloaded)
        XCTAssertEqual(customRecord?.sourceID, "private-post-001")

        let secondSync = try await service.sync(
            adapterID: "synthetic-private",
            collection: "favorites",
            browser: .safari,
            outputDirectory: temp,
            limit: 100
        )
        XCTAssertEqual(secondSync.downloaded, 0)
        XCTAssertEqual(secondSync.skippedAlreadyArchived, 2)
    }

    func testPrivateAdapterRejectsExecutableSymlinkOutsideAdapterDirectory() async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let adapterRoot = temp.appendingPathComponent("adapters", isDirectory: true)
        let manager = PrivateAdapterManager(rootDirectory: adapterRoot)
        let adapterDirectory = try await manager.initialize(id: "symlink-test")

        let outsideExecutable = temp.appendingPathComponent("outside-adapter.sh")
        try "#!/bin/sh\necho '{}'\n".write(
            to: outsideExecutable,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: outsideExecutable.path
        )

        let linkedExecutable = adapterDirectory.appendingPathComponent("outside-link")
        try FileManager.default.createSymbolicLink(
            at: linkedExecutable,
            withDestinationURL: outsideExecutable
        )

        let manifest = PrivateAdapterManifest(
            id: "symlink-test",
            displayName: "Symlink Test",
            executable: "outside-link",
            collections: [
                PrivateAdapterCollectionDefinition(id: "favorites", displayName: "Favorites")
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(
            to: adapterDirectory.appendingPathComponent("adapter.json"),
            options: .atomic
        )

        do {
            _ = try await manager.doctor(id: "symlink-test")
            XCTFail("Expected adapter executable symlink escape to be rejected")
        } catch let error as PrivateAdapterError {
            guard case .unsafeExecutablePath = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipBoxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeMedia() -> MediaMetadata {
        MediaMetadata(
            site: "exampleextractor",
            mediaID: "1965423400123456789",
            sourceID: "post-123",
            inputURL: "https://media.example.invalid/watch/123",
            webpageURL: "https://media.example.invalid/watch/123",
            title: "Fake Video",
            creator: "Example Creator",
            uploadDate: "20260908",
            width: 1920,
            height: 1080,
            fps: 30,
            videoCodec: "h264",
            audioCodec: "aac",
            formatID: "1080"
        )
    }

    private var fakeYtDlpScript: String {
        """
        #!/bin/sh
        case " $* " in
          *" --version "*)
            echo "2026.09.08-test"
            exit 0
            ;;
          *" :ytfav "*)
            cat <<'JSON'
        {"id":"LL","title":"Liked videos","entries":[{"id":"old123","url":"https://www.youtube.com/watch?v=old123","title":"Already Archived"},{"id":"new456","url":"https://www.youtube.com/watch?v=new456","title":"Brand New Video"}]}
        JSON
            exit 0
            ;;
          *" --dump-single-json "*"new456"*)
            cat <<'JSON'
        {"id":"new456","display_id":"new456","extractor_key":"Youtube","webpage_url":"https://www.youtube.com/watch?v=new456","title":"Brand New Video","uploader":"Example Creator","upload_date":"20260908","duration":10,"width":1280,"height":720,"fps":30,"vcodec":"h264","acodec":"aac","format_id":"720","formats":[{"format_id":"720","ext":"mp4","width":1280,"height":720,"fps":30,"tbr":2500,"vcodec":"h264","acodec":"aac"}]}
        JSON
            exit 0
            ;;
          *" --dump-single-json "*"old123"*)
            cat <<'JSON'
        {"id":"old123","display_id":"old123","extractor_key":"Youtube","webpage_url":"https://www.youtube.com/watch?v=old123","title":"Already Archived","uploader":"Example Creator","upload_date":"20260907","duration":10,"width":640,"height":360,"fps":30,"vcodec":"h264","acodec":"aac","format_id":"360","formats":[{"format_id":"360","ext":"mp4","width":640,"height":360,"fps":30,"tbr":800,"vcodec":"h264","acodec":"aac"}]}
        JSON
            exit 0
            ;;
          *" --dump-single-json "*)
            cat <<'JSON'
        {"id":"1965423400123456789","display_id":"post-123","extractor_key":"ExampleExtractor","webpage_url":"https://media.example.invalid/watch/123","title":"Fake Video","uploader":"Example Creator","upload_date":"20260908","duration":42.5,"width":1920,"height":1080,"fps":30,"vcodec":"h264","acodec":"aac","format_id":"1080","formats":[{"format_id":"360","ext":"mp4","width":640,"height":360,"fps":30,"tbr":800,"vcodec":"h264","acodec":"aac"},{"format_id":"1080","ext":"mp4","width":1920,"height":1080,"fps":30,"tbr":5000,"vcodec":"h264","acodec":"aac"}]}
        JSON
            exit 0
            ;;
          *" --print "*)
            case " $* " in
              *"new456"*) echo "/tmp/Brand New Video [new456].mp4" ;;
              *"old123"*) echo "/tmp/Already Archived [old123].mp4" ;;
              *) echo "/tmp/Fake Video [1965423400123456789].mp4" ;;
            esac
            exit 0
            ;;
        esac
        echo "unsupported fake yt-dlp invocation" >&2
        exit 2
        """
    }

    private func makeFakeGalleryDl(in directory: URL, interpreterScript: String) throws -> URL {
        let interpreter = directory.appendingPathComponent("python-clipbox-test")
        let observations = """
        printf '%s\\n' 'CLIPBOX_AUTH {"cookieLoads":1,"cookieLoadSeconds":0.01,"keychainRequests":1,"keychainSeconds":0.005,"securityCommands":1,"securityCommandFailures":0}' >&2
        """
        let script = interpreterScript.replacingOccurrences(of: "#!/bin/sh\n",
            with: "#!/bin/sh\n" + observations + "\n")
        try script.write(to: interpreter, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: interpreter.path)
        let executable = directory.appendingPathComponent("gallery-dl")
        try "#!\(interpreter.path)\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    private var fakeGalleryInterpreterScript: String {
        """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*)
            echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'
            exit 0
            ;;
        esac
        for input in "$@"; do
          case "$input" in
            *"/bookmarks"*|*"/likes"*|*"/status/"*)
              cat <<'JSON'
        [
          [2,{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"count":4}],
          [3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/example-one.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://video.twimg.com/ext_tw_video/9002/pu/vid/1280x720/example-two.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":2,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://pbs.twimg.com/media/PhotoTokenABC?format=jpg&name=orig",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":3,"type":"photo","filename":"PhotoTokenABC","extension":"jpg","width":2048,"height":1365}],
          [3,"https://video.twimg.com/tweet_video/AnimTokenXYZ.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":4,"type":"animated_gif","filename":"AnimTokenXYZ","extension":"mp4","width":640,"height":360}],
          [2,{"tweet_id":7002,"content":"Another video post","date":"2026-09-08 11:00:00","author":{"id":525252,"name":"AnotherUser"},"count":1}],
          [3,"https://video.twimg.com/amplify_video/9003/vid/avc1/1920x1080/example-three.mp4",{"tweet_id":7002,"content":"Another video post","date":"2026-09-08 11:00:00","author":{"id":525252,"name":"AnotherUser"},"num":1,"type":"video","extension":"mp4","width":1920,"height":1080,"bitrate":5000000}]
        ]
        JSON
              ;;
          esac
        done
        """
    }

    private var fakeGalleryOverlappingInterpreterScript: String {
        """
        #!/bin/sh
        case "$2" in
          *"user_by_rest_id"*)
            echo '{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}'
            exit 0
            ;;
        esac
        for input in "$@"; do
          case "$input" in
            *"/likes"*)
              cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/shared.mp4",{"tweet_id":7001,"content":"Shared media","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],[3,"https://video.twimg.com/ext_tw_video/9002/pu/vid/1280x720/likes-only.mp4",{"tweet_id":7002,"content":"Likes only","date":"2026-09-08 11:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}]]
        JSON
              ;;
            *"/bookmarks"*)
              cat <<'JSON'
        [[3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/shared.mp4",{"tweet_id":7001,"content":"Shared media","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],[3,"https://video.twimg.com/ext_tw_video/9003/pu/vid/1920x1080/bookmarks-only.mp4",{"tweet_id":7003,"content":"Bookmarks only","date":"2026-09-08 12:00:00","author":{"id":525252,"name":"AnotherUser"},"num":1,"type":"video","extension":"mp4","width":1920,"height":1080,"bitrate":5000000}]]
        JSON
              ;;
          esac
        done
        """
    }

    private var fakeGalleryDlScript: String {
        """
        #!/bin/sh
        case " $* " in
          *" --version "*)
            echo "1.32.11-test"
            exit 0
            ;;
          *)
            cat <<'JSON'
        [
          [2,{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"count":4}],
          [3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/example-one.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://video.twimg.com/ext_tw_video/9002/pu/vid/1280x720/example-two.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":2,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://pbs.twimg.com/media/PhotoTokenABC?format=jpg&name=orig",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":3,"type":"photo","filename":"PhotoTokenABC","extension":"jpg","width":2048,"height":1365}],
          [3,"https://video.twimg.com/tweet_video/AnimTokenXYZ.mp4",{"tweet_id":7001,"content":"Mixed media in one post","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":4,"type":"animated_gif","filename":"AnimTokenXYZ","extension":"mp4","width":640,"height":360}],
          [2,{"tweet_id":7002,"content":"Another video post","date":"2026-09-08 11:00:00","author":{"id":525252,"name":"AnotherUser"},"count":1}],
          [3,"https://video.twimg.com/amplify_video/9003/vid/avc1/1920x1080/example-three.mp4",{"tweet_id":7002,"content":"Another video post","date":"2026-09-08 11:00:00","author":{"id":525252,"name":"AnotherUser"},"num":1,"type":"video","extension":"mp4","width":1920,"height":1080,"bitrate":5000000}]
        ]
        JSON
            exit 0
            ;;
        esac
        """
    }

    private var fakeGalleryDlOverlappingCollectionsScript: String {
        """
        #!/bin/sh
        for input in "$@"; do
        case "$input" in
          *"/likes"*)
            cat <<'JSON'
        [
          [3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/shared.mp4",{"tweet_id":7001,"content":"Shared media","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://video.twimg.com/ext_tw_video/9002/pu/vid/1280x720/likes-only.mp4",{"tweet_id":7002,"content":"Likes only","date":"2026-09-08 11:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}]
        ]
        JSON
            ;;
          *"/bookmarks"*)
            cat <<'JSON'
        [
          [3,"https://video.twimg.com/ext_tw_video/9001/pu/vid/1280x720/shared.mp4",{"tweet_id":7001,"content":"Shared media","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"num":1,"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}],
          [3,"https://video.twimg.com/ext_tw_video/9003/pu/vid/1920x1080/bookmarks-only.mp4",{"tweet_id":7003,"content":"Bookmarks only","date":"2026-09-08 12:00:00","author":{"id":525252,"name":"AnotherUser"},"num":1,"type":"video","extension":"mp4","width":1920,"height":1080,"bitrate":5000000}]
        ]
        JSON
            ;;
        esac
        done
        """
    }

    private var fakeCurlScript: String {
        """
        #!/bin/sh
        output=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--output" ]; then
            shift
            output="$1"
          fi
          shift
        done
        if [ -z "$output" ]; then
          echo "missing --output" >&2
          exit 2
        fi
        printf 'synthetic mp4 data' > "$output"
        exit 0
        """
    }

    private var privateAdapterTestScript: String {
        """
        #!/usr/bin/env python3
        import json
        import sys

        request = json.load(sys.stdin)
        if request.get("command") == "doctor":
            json.dump({"protocolVersion": 1, "ok": True, "message": "Ready"}, sys.stdout)
            raise SystemExit(0)

        if request.get("command") == "scan":
            json.dump({
                "protocolVersion": 1,
                "items": [
                    {
                        "mediaID": "private-media-001",
                        "sourceID": "private-post-001",
                        "sourceURL": "https://media.example.invalid/watch/private-post-001",
                        "title": "Synthetic private video one",
                        "creator": "ExampleCreator",
                        "publishedAt": "2026-09-08T12:00:00Z",
                        "extensionName": "mp4",
                        "width": 1920,
                        "height": 1080,
                        "bitrate": 5000000,
                        "download": {
                            "strategy": "direct",
                            "url": "https://cdn.example.invalid/video/private-media-001.mp4"
                        }
                    },
                    {
                        "mediaID": "private-media-002",
                        "sourceID": "private-post-002",
                        "sourceURL": "https://media.example.invalid/watch/private-post-002",
                        "title": "Synthetic private video two",
                        "creator": "ExampleCreator",
                        "publishedAt": "2026-09-08T13:00:00Z",
                        "extensionName": "mp4",
                        "width": 1280,
                        "height": 720,
                        "download": {
                            "strategy": "direct",
                            "url": "https://cdn.example.invalid/video/private-media-002.mp4"
                        }
                    }
                ]
            }, sys.stdout)
            raise SystemExit(0)

        raise SystemExit(2)
        """
    }
}
