import SQLite3
import XCTest
@testable import ClipBoxCore

final class ArchiveTests: XCTestCase {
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

    func testArchiveStoreRecordsAndFindsDownloadedMediaWithoutCheckingFilePresence() async throws {
        let temp = try makeTemporaryDirectory()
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

    func testDownloadedArchiveRecordIsNotDowngradedByLaterFailure() async throws {
        let temp = try makeTemporaryDirectory()
        let store = try ArchiveStore(databaseURL: temp.appendingPathComponent("archive.sqlite3"))
        let media = makeMedia()
        try await store.record(media: media, status: .downloaded, outputPath: "/archive/final.mp4")
        try await store.record(media: media, status: .failed, error: "synthetic retry failure")
        let record = try await store.record(identity: media.archiveIdentity)
        XCTAssertEqual(record?.status, .downloaded)
        XCTAssertEqual(record?.outputPath, "/archive/final.mp4")
        XCTAssertNil(record?.lastError)
    }

    func testFailedBackupAndXLSXPreserveExistingDestination() async throws {
        let temp = try makeTemporaryDirectory()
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

    func testHistoryExchangePreservesLargeIDsAndSpreadsheetTextSafety() async throws {
        let temp = try makeTemporaryDirectory()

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
        let sheetResult = try await ProcessRunner.run(
            executable: unzip,
            arguments: ["-p", xlsxURL.path, "xl/worksheets/sheet1.xml"], timeout: 10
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

    func testRecordingAgainKeepsWhatWasAlreadyKnown() async throws {
        let store = try ArchiveStore(databaseURL: makeTemporaryDirectory().appendingPathComponent("archive.sqlite3"))
        let media = makeMedia()
        try await store.record(media: media, status: .downloaded, outputPath: "/archive/final.mp4")
        let sparse = MediaMetadata(site: media.site, mediaID: media.mediaID, inputURL: media.inputURL)
        try await store.record(media: sparse, status: .discovered)
        let record = try await store.record(identity: media.archiveIdentity)
        XCTAssertEqual(record?.title, media.title)
        XCTAssertEqual(record?.creator, media.creator)
        XCTAssertEqual(record?.outputPath, "/archive/final.mp4")
    }

    func testArchiveFromANewerVersionIsLeftUntouched() async throws {
        let url = try makeTemporaryDirectory().appendingPathComponent("archive.sqlite3")
        try await ArchiveStore(databaseURL: url).record(media: makeMedia(), status: .downloaded)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE schema_metadata SET value = '99' WHERE key = 'schema_version'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertThrowsError(try ArchiveStore(databaseURL: url)) { error in
            guard case ArchiveStoreError.newerSchema(found: 99, supported: _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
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
}
