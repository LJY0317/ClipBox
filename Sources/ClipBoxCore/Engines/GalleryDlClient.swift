import Foundation

/// The sites ClipBox reads through gallery-dl. The raw value is the archive's site name.
enum GallerySite: String, Sendable {
    case x = "twitter"
    case instagram

    var displayName: String { self == .x ? "X" : "Instagram" }
    var cookieDomain: String { self == .x ? ".x.com" : ".instagram.com" }

    /// Recognizes a single post, not a profile or collection page.
    init?(postURL value: String) {
        guard let url = URL(string: value), let host = url.host?.lowercased() else { return nil }
        let name = ["www.", "mobile."].reduce(host) { $0.hasPrefix($1) ? String($0.dropFirst($1.count)) : $0 }
        switch name {
        case "x.com", "twitter.com":
            guard Self.statusID(url) != nil else { return nil }
            self = .x
        case "instagram.com":
            guard !Set(url.pathComponents).isDisjoint(with: ["p", "reel", "tv"]) else { return nil }
            self = .instagram
        default:
            return nil
        }
    }

    static func statusID(_ url: URL) -> String? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "status"), parts.indices.contains(index + 1) else { return nil }
        return parts[index + 1]
    }

    func classify(_ text: String, browser: BrowserCookieSource?) -> GalleryDlError? {
        let failure = GalleryDlError.classifyError(text, browser: browser)
        guard self == .instagram else { return failure }
        if case .browserCookieAccessFailed = failure { return failure }
        let message = GalleryBridge.stderrWithoutPrivatePageState(text).lowercased()
        let signedOut = ["authrequired", "authenticated cookies", "login_required", "login required", "accounts/login"]
        return signedOut.contains { message.contains($0) } ? .signInRequired(displayName) : nil
    }
}

/// One listing of one or more collections, in the order the site returned the items.
struct GalleryListing: Sendable {
    var items: [BuiltInCollection: [CollectionItem]]
    /// Opaque cursors. They stay in process memory and never reach arguments, files or logs.
    var continuations: [BuiltInCollection: String] = [:]
    var diagnostics: [CollectionDiagnostic] = []
}

public struct GalleryDlClient: Sendable {
    private let executableURL: URL?

    public init(executableURL: URL? = ExternalTool.galleryDl.locate()) {
        self.executableURL = executableURL
    }

    // MARK: Reading posts and collections

    func inspectPost(url: String, session: BrowserSession?) async throws -> [CollectionItem] {
        guard let site = GallerySite(postURL: url) else {
            throw GalleryDlError.scanFailed("This link is not a supported X or Instagram post.")
        }
        var options = ["--retries", "1"]
        if site == .x {
            options += ["-o", "extractor.twitter.ratelimit=abort", "-o", "extractor.twitter.retries-api=1"]
        }
        let output = try await run(site: site, urls: [url], session: session, options: options, timeout: 90)
        var items = try GalleryMessageParser.items(
            output.messages[0], site: site, collectionName: "link", browser: session?.browser, mediaTypes: .all
        )
        // A quoted or parent post can come along; only the linked post was asked for.
        if site == .x, let id = URL(string: url).flatMap(GallerySite.statusID) {
            items.removeAll { $0.sourceID != id }
        }
        guard !items.isEmpty else {
            throw GalleryDlError.scanFailed("No downloadable photos or videos were found in this post.")
        }
        return items
    }

    /// Lists collections in one process, so the browser's cookies are read (and the Keychain
    /// asked) once even when several collections are selected.
    func list(_ request: CollectionRequest, collections: [BuiltInCollection], expectedOwnerID: String?) async throws -> GalleryListing {
        let site = try site(of: collections)
        var options = ["--retries", "2"]
        if site == .x {
            options += [
                "-o", "extractor.twitter.ratelimit=" + (request.limit == nil ? "wait" : "abort"),
                "-o", "extractor.twitter.retries-api=2", "--sleep-request", "1.0-2.0",
            ]
        }
        if let limit = request.limit { options += ["--post-range", "1-\(limit)"] }
        let output = try await run(
            site: site, urls: try urls(collections, handle: request.handle), session: request.session,
            options: options, bridgeInput: expectedOwnerID.map { ["expectedOwnerID": $0] },
            timeout: request.limit == nil ? 6 * 60 * 60 : 300
        )
        return try listing(output, collections: collections, site: site, request: request)
    }

    /// Fetches exactly one X timeline page per collection.
    func listPage(
        _ request: CollectionRequest, collections: [BuiltInCollection],
        continuations: [BuiltInCollection: String] = [:], pageSize: Int = 50, expectedOwnerID: String?
    ) async throws -> GalleryListing {
        let site = try site(of: collections)
        var input: [String: Any] = [
            "pageMode": true,
            "cursors": Dictionary(uniqueKeysWithValues: continuations.compactMap { collection, cursor in
                collection.xTimeline.map { ($0, cursor) }
            }),
        ]
        input["expectedOwnerID"] = expectedOwnerID
        let output = try await run(
            site: site, urls: try urls(collections, handle: request.handle), session: request.session,
            options: [
                "--retries", "1", "--sleep-request", "1.0-2.0",
                "-o", "extractor.twitter.ratelimit=abort", "-o", "extractor.twitter.retries-api=1",
                "-o", "extractor.twitter.limit=\(min(50, max(10, pageSize)))",
            ],
            bridgeInput: input, timeout: 120
        )
        var result = try listing(output, collections: collections, site: site, request: request)
        for state in GalleryBridge.pageStates(output.stderr) {
            guard let cursor = state.nextCursor,
                  let collection = collections.first(where: { $0.xTimeline == state.collection }) else { continue }
            result.continuations[collection] = cursor
        }
        return result
    }

    private func site(of collections: [BuiltInCollection]) throws -> GallerySite {
        guard let first = collections.first, let site = GallerySite(rawValue: first.site) else {
            throw GalleryDlError.scanFailed("No X or Instagram collection was selected.")
        }
        return site
    }

    private func urls(_ collections: [BuiltInCollection], handle: String?) throws -> [String] {
        try collections.map {
            guard let url = $0.collectionURL(accountName: handle) else { throw GalleryDlError.missingAccountName }
            return url
        }
    }

    private func listing(
        _ output: Output, collections: [BuiltInCollection], site: GallerySite, request: CollectionRequest
    ) throws -> GalleryListing {
        guard output.messages.count == collections.count else {
            throw GalleryDlError.malformedOutput("response count does not match requested collections")
        }
        var items: [BuiltInCollection: [CollectionItem]] = [:]
        for (collection, messages) in zip(collections, output.messages) {
            items[collection] = try GalleryMessageParser.items(
                messages, site: site, collectionName: collection.collectionName,
                browser: request.session.browser, mediaTypes: request.mediaTypes
            )
        }
        return GalleryListing(items: items, diagnostics: GalleryBridge.diagnostics(output.stderr))
    }

    // MARK: Running gallery-dl

    private struct Output {
        let messages: [[Any]]
        let stderr: String
    }

    private func run(
        site: GallerySite, urls: [String], session: BrowserSession?, options: [String],
        bridgeInput: [String: Any]? = nil, timeout: TimeInterval
    ) async throws -> Output {
        guard let executableURL else { throw GalleryDlError.unavailable }
        let credentials = try session?.galleryCredentials(domain: site.cookieDomain)
        let interpreter = GalleryBridge.interpreter(for: executableURL)
        if interpreter == nil, bridgeInput != nil || credentials?.safariStore != nil {
            throw GalleryDlError.unsupportedSession(
                "This gallery-dl installation cannot verify X accounts, load pages one at a time or select a Safari profile. Install the Python-based version (for example with Homebrew)."
            )
        }

        var arguments = [
            "--config-ignore", "--no-input", "--no-colors", "--no-postprocessors", "--dump-json",
            "-o", "extractor.cookies-update=false", "-o", "cache.file=null", "--http-timeout", "30",
        ]
        if let credentials {
            arguments += ["-o", "extractor.\(site.rawValue).cookies=" + credentials.specification]
        }
        arguments += options + urls
        if interpreter != nil {
            arguments = ["-c", GalleryBridge.script, credentials?.safariStore ?? ""] + arguments
        }

        let result = try await ProcessRunner.run(
            executable: interpreter ?? executableURL, arguments: arguments,
            standardInput: try bridgeInput.map { try JSONSerialization.data(withJSONObject: $0) },
            timeout: timeout
        )
        IssueJournal.recordAuth(GalleryBridge.authObservation(result.stderr))
        IssueJournal.recordBridge(GalleryBridge.boundaryObservation(result.stderr, exitCode: result.exitCode))
        if GalleryBridge.stderrWithoutPrivatePageState(result.stderr).contains("CLIPBOX_ACCOUNT_CHANGED") {
            throw GalleryDlError.accountMismatch
        }
        let failure = site.classify(result.stderr, browser: session?.browser)
        // gallery-dl can swallow a cookie reader error and exit successfully.
        if let failure, case .browserCookieAccessFailed = failure { throw failure }
        guard result.exitCode == 0 else {
            throw failure ?? GalleryDlError.scanFailed(
                "The extraction tool failed. Check its version, the network connection and the browser session, then retry."
            )
        }
        let messages = try GalleryMessageParser.jsonFrames(result.stdout).map { frame in
            guard let array = try? JSONSerialization.jsonObject(with: frame) as? [Any] else {
                throw GalleryDlError.malformedOutput("the response was not a JSON array; raw output is omitted for privacy")
            }
            return array
        }
        return Output(messages: messages, stderr: result.stderr)
    }

    // MARK: X identity

    /// Identity proof travels only in the private process-control channel.
    private struct IdentityProof: Decodable {
        let connected: Bool
        let cookieUserID: String?
        let serverUserID: String?
        let handle: String?
        let serverVerified: Bool

        var identity: XSessionIdentity? {
            if connected, serverVerified, let id = serverUserID, !id.isEmpty, id == cookieUserID {
                return XSessionIdentity(userID: id, handle: handle, evidence: .serverVerified)
            }
            return cookieUserID.map { XSessionIdentity(userID: $0, handle: nil, evidence: .cookieClaim) }
        }
    }

    /// A check the user or an agent asked for, reported as a result instead of an error.
    public func checkSession(
        _ session: BrowserSession, handle: String? = nil, journal: IssueJournal
    ) async throws -> BrowserSessionCheck {
        try await IssueJournal.observe(journal: journal, scope: .twitter, stage: .session) {
            do {
                let identity = try await verifyIdentity(session, handle: handle)
                return BrowserSessionCheck(session: session, identity: identity, failure: nil)
            } catch let error as GalleryDlError {
                IssueJournal.record(error, scope: .twitter, stage: .session)
                return BrowserSessionCheck(session: session, identity: nil, failure: error)
            }
        }
    }

    /// Returns the signed-in account. Its evidence tells whether X itself confirmed it.
    func verifyIdentity(_ session: BrowserSession, handle: String?) async throws -> XSessionIdentity? {
        guard let executableURL else { throw GalleryDlError.unavailable }
        guard let interpreter = GalleryBridge.interpreter(for: executableURL) else {
            throw GalleryDlError.unsupportedSession(
                "This gallery-dl installation cannot confirm which X account is signed in. Install the Python-based version (for example with Homebrew)."
            )
        }
        let credentials = try session.galleryCredentials(domain: GallerySite.x.cookieDomain)
        let result = try await ProcessRunner.run(
            executable: interpreter,
            arguments: ["-c", GalleryBridge.identityScript, credentials.safariStore ?? "", credentials.specification],
            timeout: 60
        )
        IssueJournal.recordAuth(GalleryBridge.authObservation(result.stderr))
        IssueJournal.recordBridge(GalleryBridge.boundaryObservation(result.stderr, exitCode: result.exitCode))
        guard result.exitCode == 0 else {
            throw GallerySite.x.classify(result.stderr, browser: session.browser)
                ?? GalleryDlError.scanFailed("The X identity check failed without exposing authentication details.")
        }
        guard let proof = try? JSONDecoder().decode(IdentityProof.self, from: Data(result.stdout.utf8)) else {
            throw GalleryDlError.malformedOutput("identity response was not valid JSON")
        }
        guard proof.connected else { throw GalleryDlError.authenticationRequired(session.browser) }
        let identity = proof.identity
        if let expected = BuiltInCollection.normalizedAccountName(handle), let actual = identity?.handle,
           expected.caseInsensitiveCompare(actual) != .orderedSame {
            throw GalleryDlError.accountMismatch
        }
        return identity
    }
}
