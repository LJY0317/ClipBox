import XCTest
import SQLite3
@testable import ClipBoxCore

final class BrowserSessionTests: XCTestCase, @unchecked Sendable {
    func testProfileReachesBothEnginesAndStaysScopedToOneSite() throws {
        let session = BrowserSession(browser: .chrome, profile: "Profile 1\"; example")
        let credentials = try session.galleryCredentials(domain: ".instagram.com")
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(credentials.specification.utf8)) as? [Any])
        XCTAssertEqual(value[0] as? String, "chrome")
        XCTAssertEqual(value[1] as? String, session.profile)
        XCTAssertEqual(value[4] as? String, ".instagram.com")
        XCTAssertNil(credentials.safariStore)

        // gallery-dl cannot open a Safari store by path, so it must not be passed as a profile name.
        let safari = try BrowserSession(browser: .safari, profile: "/synthetic/Cookies.binarycookies")
            .galleryCredentials(domain: ".x.com")
        XCTAssertEqual(safari.safariStore, "/synthetic/Cookies.binarycookies")
        XCTAssertFalse(safari.specification.contains("synthetic"))

        XCTAssertEqual(try BrowserSession(browser: .firefox, profile: "main", container: "Work").ytDlpArguments(),
                       ["--cookies-from-browser", "firefox:main::Work"])
        XCTAssertThrowsError(try BrowserSession(browser: .chrome, container: "Work").ytDlpArguments())
        XCTAssertThrowsError(try BrowserSession(browser: .chrome, container: "Work").galleryCredentials(domain: ".x.com"))
    }

    func testInvalidHandlesCannotConstructOtherURLs() {
        for handle in ["", "abc/../home", "user?query", "éxample", String(repeating: "a", count: 16)] {
            XCTAssertNil(BuiltInCollection.xLikes.collectionURL(accountName: handle))
        }
        XCTAssertEqual(BuiltInCollection.normalizedAccountName(" @Example_123 "), "Example_123")
    }

    func testCookiePermissionErrorIsNotMisreportedAsMissingSession() {
        let error = GalleryDlError.classifyError("cookies: Operation not permitted\nAuthRequired", browser: .safari)
        guard case .browserCookieAccessFailed = error else { return XCTFail("Wrong error category") }
        XCTAssertTrue(error?.localizedDescription.contains("macOS denied") == true)
        XCTAssertFalse(error?.localizedDescription.contains("No usable X session") == true)
    }

    func testSafariProfileNamesComeFromProfileRecordsNotUUIDFragments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let safariLibrary = root.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library")
        let databaseURL = safariLibrary.appendingPathComponent("Safari/SafariTabs.db")
        let namedStoreID = "11111111-2222-3333-4444-555555555555"
        let unknownStoreID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        defer { if let database { sqlite3_close(database) } }
        let schema = "CREATE TABLE bookmarks (type INTEGER, subtype INTEGER, title TEXT, external_uuid TEXT);"
        XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
        let rows = """
        INSERT INTO bookmarks(type, subtype, title, external_uuid) VALUES
          (1, 2, 'Work', '\(namedStoreID)'),
          (0, 0, 'A page title that must be ignored', '\(unknownStoreID)');
        """
        XCTAssertEqual(sqlite3_exec(database, rows, nil, nil, nil), SQLITE_OK)

        for storeID in [namedStoreID, unknownStoreID] {
            let cookieURL = safariLibrary
                .appendingPathComponent("WebKit/WebsiteDataStore/\(storeID)/Cookies/Cookies.binarycookies")
            try FileManager.default.createDirectory(at: cookieURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("cook".utf8).write(to: cookieURL)
        }

        let report = BrowserSessionDiscovery.report(home: root)
        let safari = report.sessions.filter { $0.browser == .safari && $0.profile != nil }
        let labels = safari.compactMap { report.labels[$0.id] }
        XCTAssertTrue(labels.contains("Safari · Work"))
        XCTAssertTrue(labels.contains("Safari · Unidentified store 1"))
        XCTAssertFalse(labels.contains { $0.contains("11111111") || $0.contains("AAAAAAAA") })
        XCTAssertFalse(labels.contains { $0.contains("A page title that must be ignored") })
    }

    func testRateLimitAndExpiredSessionDoNotEchoRawTokens() {
        for message in ["429 auth_token=synthetic-secret", "Could not authenticate you ct0=synthetic-secret"] {
            let error = GalleryDlError.classifyError(message, browser: .chrome)
            XCTAssertNotNil(error)
            XCTAssertFalse(error?.localizedDescription.contains("synthetic-secret") == true)
        }
    }

    func testTelemetryAndIdentifiersDoNotBecomeHTTPFailures() {
        for value in [
            #"CLIPBOX_AUTH {"cookieLoads":1,"cookieLoadSeconds":0.429401403}"#,
            #"CLIPBOX_SCAN {"entries":429,"stop":"no_next_cursor"}"#,
            #"CLIPBOX_IDENTITY {"cookieUserID":"429403401","serverVerified":true}"#,
            "item 429403401 unavailable",
            "Traceback: line 429 in extractor",
            "elapsed 0.429 seconds"
        ] {
            XCTAssertNil(GalleryDlError.classifyError(value, browser: .chrome), value)
        }
        guard case .rateLimited = GalleryDlError.classifyError("AbortExtraction 429 Too Many Requests", browser: .chrome) else {
            return XCTFail("Expected contextual HTTP failure")
        }
    }

    func testHTTPAndSecurityFailuresAreDistinct() {
        guard case .rateLimited(let delay) = GalleryDlError.classifyError("HTTP 429 Retry-After: 37", browser: .chrome) else {
            return XCTFail("Expected rate limit")
        }
        XCTAssertEqual(delay, 37)
        guard case .securityChallenge = GalleryDlError.classifyError("additional verification challenge_required", browser: .chrome) else {
            return XCTFail("Expected security challenge")
        }
        guard case .accessDenied = GalleryDlError.classifyError("HTTP 403 Forbidden", browser: .chrome) else {
            return XCTFail("Expected generic access denied")
        }
        guard case .sessionExpired = GalleryDlError.classifyError("HTTP 401 Could not authenticate", browser: .chrome) else {
            return XCTFail("Expected expired session")
        }
    }

    func testSafariMissingStoreAndEnumerationDenialAreNotEquivalent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let empty = BrowserSessionDiscovery.report(home: root)
        XCTAssertTrue(empty.issues.filter { $0.browser == .safari }.isEmpty)
        XCTAssertFalse(empty.sessions.contains { $0.browser == .safari && $0.profile != nil })

        let storeRoot = root.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/WebKit/WebsiteDataStore")
        try FileManager.default.createDirectory(at: storeRoot, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storeRoot.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storeRoot.path) }
        let denied = BrowserSessionDiscovery.report(home: root)
        XCTAssertTrue(denied.issues.contains { $0.kind == .enumerationPermissionDenied && $0.browser == .safari })
    }

    func testCrossProcessStyleLockAndPersistentCooldownContainNoSecrets() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserSession(browser: .chrome, profile: "/synthetic/Profile 1")
        let scope = XWorkScope(session: session)
        let first = try XWorkCoordinator.acquire(scope: scope, directory: directory)
        XCTAssertThrowsError(try XWorkCoordinator.acquire(scope: scope, directory: directory)) { error in
            guard case XWorkCoordinatorError.busy = error else { return XCTFail("Expected busy lock") }
        }
        withExtendedLifetime(first) { }
        let until = Date().addingTimeInterval(120)
        try XWorkCoordinator.setCooldown(scope: scope, until: until, reason: "synthetic rate limit", directory: directory)
        XCTAssertGreaterThan(XWorkCoordinator.cooldownRemaining(scope: scope, directory: directory) ?? 0, 0)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let text = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertFalse(text.contains("Profile 1"))
        XCTAssertFalse(text.contains("auth_token"))
        XCTAssertFalse(text.contains("ct0"))
    }

    func testAuthenticatedCollectionLockIsSingleFlightPerSiteAndSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserSession(browser: .chrome, profile: "/synthetic/Profile 1")
        let instagram = CollectionWorkScope(site: "instagram", session: session)
        let first = try CollectionWorkCoordinator.acquire(scope: instagram, directory: directory)
        XCTAssertThrowsError(try CollectionWorkCoordinator.acquire(scope: instagram, directory: directory)) { error in
            guard case CollectionWorkCoordinatorError.busy(let site) = error else {
                return XCTFail("Expected collection busy lock")
            }
            XCTAssertEqual(site, "instagram")
        }

        let twitter = CollectionWorkScope(site: "twitter", session: session)
        let independentSite = try CollectionWorkCoordinator.acquire(scope: twitter, directory: directory)
        withExtendedLifetime(independentSite) { }
        withExtendedLifetime(first) { }

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let names = files.map(\.lastPathComponent).joined(separator: "\n")
        XCTAssertFalse(names.contains("Profile 1"))
    }

    func testPageCursorControlChannelIsRemovedBeforeDiagnostics() {
        let syntheticCursor = "synthetic-opaque-cursor"
        let stderr = "CLIPBOX_SCAN {\"collection\":\"Bookmarks\",\"pages\":1,\"entries\":50,\"lastPageEntries\":50,\"stop\":\"stopped_with_next_cursor\"}\nCLIPBOX_PAGESTATE {\"collection\":\"Bookmarks\",\"nextCursor\":\"\(syntheticCursor)\"}\n"
        XCTAssertEqual(GalleryBridge.pageStates(stderr).first?.nextCursor, syntheticCursor)
        XCTAssertFalse(GalleryBridge.stderrWithoutPrivatePageState(stderr).contains(syntheticCursor))
        XCTAssertEqual(GalleryBridge.diagnostics(stderr).first?.pages, 1)
    }
}
