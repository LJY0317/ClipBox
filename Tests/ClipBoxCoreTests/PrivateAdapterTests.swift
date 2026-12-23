import XCTest
@testable import ClipBoxCore

final class PrivateAdapterTests: XCTestCase {
    func testPrivateAdapterScaffoldLivesInExternalRuntimeDirectory() async throws {
        let temp = try makeTemporaryDirectory()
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

        let doctor = try await manager.doctor(id: "ai-test-adapter", journal: IssueJournal(directory: temp.appendingPathComponent("diagnostics")))
        XCTAssertFalse(doctor.ok)
        XCTAssertTrue(doctor.message?.contains("not implemented") == true)
    }

    func testAdapterCollectionUsesItsOwnNamespaceAndTheSharedDownloadPath() async throws {
        let temp = try makeTemporaryDirectory()
        let tools = try FakeTools(in: temp)
        let manager = PrivateAdapterManager(rootDirectory: temp.appendingPathComponent("adapters"))
        let directory = try await manager.initialize(id: "synthetic-private")
        try writeExecutable(adapterScript, to: directory.appendingPathComponent("adapter.py"))
        let service = try tools.collections(adapters: manager)
        let request = CollectionRequest(
            adapter: "synthetic-private", collection: "favorites", session: BrowserSession(browser: .safari)
        )

        let preview = try await service.beginPreview(request)
        XCTAssertEqual(preview.result.collections, ["custom:synthetic-private/favorites"])
        XCTAssertEqual(preview.result.unarchivedCount, 2)

        let first = try await service.sync(request, outputDirectory: temp)
        XCTAssertEqual(first.downloaded, 2)
        XCTAssertTrue(first.isComplete)
        let record = try await tools.archive.record(
            identity: ArchiveIdentity(site: "custom:synthetic-private", mediaID: "private-media-001")
        )
        XCTAssertEqual(record?.status, .downloaded)
        XCTAssertEqual(record?.sourceID, "private-post-001")

        let second = try await service.sync(request, outputDirectory: temp)
        XCTAssertEqual(second.downloaded, 0)
        XCTAssertEqual(second.skippedAlreadyArchived, 2)
    }

    func testPrivateAdapterRejectsExecutableSymlinkOutsideAdapterDirectory() async throws {
        let temp = try makeTemporaryDirectory()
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
            _ = try await manager.doctor(id: "symlink-test", journal: IssueJournal(directory: temp.appendingPathComponent("diagnostics")))
            XCTFail("Expected adapter executable symlink escape to be rejected")
        } catch let error as PrivateAdapterError {
            guard case .unsafeExecutablePath = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private var adapterScript: String {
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
