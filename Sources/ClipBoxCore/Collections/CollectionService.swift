import Foundation

/// The items shown for review, and whether the site has more to load.
public struct CollectionPreview: Sendable {
    public let result: ScanResult
    public let hasMore: Set<BuiltInCollection>
}

public enum CollectionPreviewError: LocalizedError, Sendable {
    case expired

    public var errorDescription: String? {
        "This preview is no longer current. Load it again so that ClipBox downloads exactly what you reviewed."
    }
}

/// Reads saved collections and downloads what the archive does not have yet.
///
/// Built-in sites and private adapters differ only in how they list items (`list`). Review,
/// deduplication, downloading, stopping and retrying are the same for all of them.
public actor CollectionService {
    private let archive: ArchiveStore
    private let ytDlp: YtDlpClient
    private let galleryDl: GalleryDlClient
    private let adapters: PrivateAdapterManager
    private let fetcher: MediaFetcher
    private let previewLifetime: TimeInterval
    private let coordinationDirectory: URL
    private var loaded: LoadedPreview?

    private struct LoadedPreview {
        let createdAt = Date()
        let request: CollectionRequest
        let ownerID: String?
        var listing: Listing
    }

    private struct Listing {
        var entries: [(collection: String, items: [CollectionItem])]
        var continuations: [BuiltInCollection: String] = [:]
        var diagnostics: [CollectionDiagnostic] = []

        init(entries: [(collection: String, items: [CollectionItem])]) { self.entries = entries }

        init(_ gallery: GalleryListing, order: [BuiltInCollection]) {
            entries = order.map { ($0.rawValue, gallery.items[$0] ?? []) }
            continuations = gallery.continuations
            diagnostics = gallery.diagnostics
        }
    }

    private struct Context {
        let request: CollectionRequest
        /// The account X itself confirmed; nil for other sites and unconfirmed sessions.
        let ownerID: String?
    }

    public init(
        archive: ArchiveStore? = nil,
        ytDlp: YtDlpClient = YtDlpClient(),
        galleryDl: GalleryDlClient = GalleryDlClient(),
        directDownloader: DirectMediaDownloader = DirectMediaDownloader(),
        adapters: PrivateAdapterManager = PrivateAdapterManager(),
        previewLifetime: TimeInterval = 10 * 60,
        coordinationDirectory: URL = CollectionWorkCoordinator.defaultDirectory
    ) throws {
        let archive = try archive ?? ArchiveStore()
        self.archive = archive
        self.ytDlp = ytDlp
        self.galleryDl = galleryDl
        self.adapters = adapters
        self.previewLifetime = previewLifetime
        self.coordinationDirectory = coordinationDirectory
        fetcher = MediaFetcher(archive: archive, ytDlp: ytDlp, galleryDl: galleryDl, direct: directDownloader)
    }

    // MARK: Reviewing

    /// Lists a collection without changing the archive.
    public func scan(_ request: CollectionRequest) async throws -> ScanResult {
        try await observe(request, stage: .scan) {
            try await withAccess(request) { context in
                try await annotate(try await list(context), ownerID: context.ownerID)
            }
        }
    }

    /// Loads items for review: one page per collection on X, up to the request's limit elsewhere.
    public func beginPreview(_ request: CollectionRequest, pageSize: Int = 50) async throws -> CollectionPreview {
        loaded = nil
        // Verifying the account and listing are separate upstream processes, each reading cookies
        // once. Sharing extractor state between them broke real X previews.
        return try await observe(request, stage: .scan, authLoadBudget: request.isX ? 2 : nil) {
            try await withAccess(request) { context in
                let listing = request.isX
                    ? Listing(try await galleryDl.listPage(
                        request, collections: request.builtInCollections, pageSize: pageSize,
                        expectedOwnerID: context.ownerID
                    ), order: request.builtInCollections)
                    : try await list(context)
                let preview = LoadedPreview(request: request, ownerID: context.ownerID, listing: listing)
                let result = try await annotate(listing, ownerID: context.ownerID)
                loaded = preview
                return CollectionPreview(result: result, hasMore: Set(listing.continuations.keys))
            }
        }
    }

    /// Adds the next X page of one collection to the loaded preview.
    public func loadMore(_ collection: BuiltInCollection, pageSize: Int = 50) async throws -> CollectionPreview {
        var preview = try currentPreview()
        let request = preview.request
        return try await observe(request, stage: .scan) {
            guard let cursor = preview.listing.continuations[collection] else {
                return CollectionPreview(
                    result: try await annotate(preview.listing, ownerID: preview.ownerID),
                    hasMore: Set(preview.listing.continuations.keys)
                )
            }
            let page = try await withAccess(request, knownOwnerID: preview.ownerID) { _ in
                try await galleryDl.listPage(
                    request, collections: [collection], continuations: [collection: cursor],
                    pageSize: pageSize, expectedOwnerID: preview.ownerID
                )
            }
            if let index = preview.listing.entries.firstIndex(where: { $0.collection == collection.rawValue }) {
                var seen = Set(preview.listing.entries[index].items.map(\.archiveIdentity))
                preview.listing.entries[index].items += (page.items[collection] ?? [])
                    .filter { seen.insert($0.archiveIdentity).inserted }
            }
            preview.listing.continuations[collection] = page.continuations[collection]
            preview.listing.diagnostics = Self.merge(preview.listing.diagnostics, page.diagnostics)
            loaded = preview
            return CollectionPreview(
                result: try await annotate(preview.listing, ownerID: preview.ownerID),
                hasMore: Set(preview.listing.continuations.keys)
            )
        }
    }

    private func currentPreview() throws -> LoadedPreview {
        guard let loaded, Date().timeIntervalSince(loaded.createdAt) <= previewLifetime else {
            loaded = nil
            throw CollectionPreviewError.expired
        }
        return loaded
    }

    // MARK: Downloading

    /// Downloads exactly the reviewed items. A preview is used once, so that a later run sees
    /// what was saved in the meantime.
    public func syncPreview(outputDirectory: URL? = nil, progress: SyncProgressHandler? = nil) async throws -> SyncResult {
        let preview = try currentPreview()
        return try await observe(preview.request, stage: .sync) {
            try await withAccess(preview.request, requiresOwner: true) { context in
                guard context.ownerID == preview.ownerID else {
                    loaded = nil
                    throw GalleryDlError.accountMismatch
                }
                loaded = nil
                var run = Run(context, outputDirectory: outputDirectory, progress: progress)
                try await process(preview.listing, in: &run)
                return run.result
            }
        }
    }

    public func sync(
        _ request: CollectionRequest, outputDirectory: URL? = nil, dryRun: Bool = false,
        progress: SyncProgressHandler? = nil
    ) async throws -> SyncResult {
        try await observe(request, stage: dryRun ? .scan : .sync) {
            try await withAccess(request, requiresOwner: !dryRun) { context in
                var run = Run(context, outputDirectory: outputDirectory, progress: progress)
                if dryRun {
                    let scan = try await annotate(try await list(context), ownerID: context.ownerID)
                    run.count(scan)
                    run.result.unarchived = scan.unarchivedCount
                    run.result.skippedAlreadyArchived = scan.uniqueMediaCount - scan.unarchivedCount
                    run.result.dryRun = true
                } else if request.isX, request.limit == nil {
                    try await walkXHistory(in: &run)
                } else {
                    await run.report(.listing)
                    try await process(try await list(context), in: &run)
                }
                return run.result
            }
        }
    }

    /// Tries failed and unfinished items again without listing the whole collection. Private
    /// adapters have no way to look up one item, so their collection is listed once more.
    public func retry(
        _ failures: [SyncFailure], request: CollectionRequest, outputDirectory: URL? = nil,
        progress: SyncProgressHandler? = nil
    ) async throws -> SyncResult {
        try await observe(request, stage: .sync) {
            try await withAccess(request, requiresOwner: true) { context in
                var run = Run(context, outputDirectory: outputDirectory, progress: progress)
                var seen = Set<String>()
                var items = failures.filter { seen.insert($0.id).inserted }.map(\.item)
                if case .adapter = request.source {
                    let current = try await list(context).entries.flatMap(\.items)
                    items = items.map { item in current.first { $0.mediaID == item.mediaID } ?? item }
                }
                run.result.scannedOccurrences = items.count
                run.result.uniqueMedia = items.count
                let unfinished = try await download(
                    items, refreshFirst: GallerySite(rawValue: request.site) != nil, in: &run
                )
                // Keep what was not reached, so that it can be retried again.
                let reasons = Dictionary(failures.map { ($0.id, $0.error) }) { first, _ in first }
                run.result.failures += unfinished.map {
                    SyncFailure(item: $0, error: reasons[$0.id] ?? "Not attempted")
                }
                run.result.failed = run.result.failures.count
                return run.result
            }
        }
    }

    /// Works through an X history one page at a time and archives each page before asking for
    /// the next, so an interruption never loses finished work.
    private func walkXHistory(in run: inout Run) async throws {
        let request = run.context.request
        guard let ownerID = run.context.ownerID else { return }

        // Posts an earlier run found but did not finish come first.
        let pending = try await archive.pendingCollectionMedia(
            site: request.site, ownerID: ownerID,
            collectionNames: request.builtInCollections.map(\.collectionName)
        ).compactMap { record -> CollectionItem? in
            guard let url = record.sourceURL, let collection = record.collection else { return nil }
            return CollectionItem(
                site: record.site, collectionName: collection, mediaID: record.mediaID,
                sourceID: record.sourceID, sourceURL: url, title: record.title, creator: record.creator
            )
        }
        if !pending.isEmpty { try await download(pending, refreshFirst: true, in: &run) }

        var active = request.builtInCollections
        var continuations: [BuiltInCollection: String] = [:]
        var seen = Set<ArchiveIdentity>()
        while !active.isEmpty, run.result.stoppedReason == nil {
            await run.report(.listing)
            let page: Listing
            do {
                page = Listing(try await galleryDl.listPage(
                    request, collections: active, continuations: continuations, expectedOwnerID: ownerID
                ), order: active)
            } catch is CancellationError {
                run.cancel(remaining: 0)
                break
            } catch where !seen.isEmpty || run.result.attempted > 0 {
                // Report the finished pages instead of losing their totals to a later page's error.
                if let error = error as? GalleryDlError { try pauseIfNeeded(error, context: run.context) }
                IssueJournal.record(error, scope: .twitter, stage: .scan)
                run.result.stoppedReason = error.localizedDescription
                break
            }
            for entry in page.entries { seen.formUnion(entry.items.map(\.archiveIdentity)) }
            try await process(page, in: &run)
            continuations = page.continuations
            active = active.filter { continuations[$0] != nil }
        }
        run.result.uniqueMedia = seen.count
        run.result.duplicatesCollapsed = max(0, run.result.scannedOccurrences - seen.count)
    }

    /// Records a listing's memberships and downloads the items the archive does not have.
    private func process(_ listing: Listing, in run: inout Run) async throws {
        let scan = try await annotate(listing, ownerID: run.context.ownerID)
        run.count(scan)
        for entry in listing.entries {
            try await archive.recordCollectionItems(entry.items, ownerID: run.context.ownerID)
        }
        let items = scan.items.map(\.item)
        if run.context.request.isX {
            // Stable post details let a later run finish these without walking the history again.
            for item in scan.items where !item.alreadyDownloaded {
                try await archive.record(
                    media: item.item.mediaMetadata, collection: item.item.collectionName, status: .discovered
                )
            }
        }
        try await download(items, refreshFirst: false, in: &run)
    }

    /// Downloads items one after another and returns those that were not finished because the
    /// run was cancelled or the site asked ClipBox to stop.
    @discardableResult
    private func download(_ items: [CollectionItem], refreshFirst: Bool, in run: inout Run) async throws -> [CollectionItem] {
        var queue: [CollectionItem] = []
        for item in items {
            if try await isDownloaded(item) { run.result.skippedAlreadyArchived += 1 } else { queue.append(item) }
        }
        run.result.unarchived += queue.count
        run.beginItems(queue.count)
        for (index, item) in queue.enumerated() {
            await run.report(.downloading, title: item.title)
            if Task.isCancelled {
                run.cancel(remaining: queue.count - index)
                return Array(queue[index...])
            }
            run.result.attempted += 1
            do {
                var current = item
                if refreshFirst {
                    guard let refreshed = try await fetcher.refresh(item, session: run.context.request.session) else {
                        throw GalleryDlError.scanFailed("The original post no longer contains this media item.")
                    }
                    current = refreshed
                }
                let outcome = try await fetcher.fetch(
                    current, collection: item.collectionName, session: run.context.request.session,
                    outputDirectory: run.outputDirectory
                )
                switch outcome {
                case .downloaded: run.result.downloaded += 1
                case .skippedAlreadyArchived: run.result.skippedAlreadyArchived += 1
                }
            } catch is CancellationError {
                run.cancel(remaining: queue.count - index)
                return Array(queue[index...])
            } catch {
                IssueJournal.record(error, scope: .site(item.site), stage: .download)
                run.fail(item, error)
                if let error = error as? GalleryDlError, Self.stopsRequests(error) {
                    try pauseIfNeeded(error, context: run.context)
                    run.result.stoppedReason = error.localizedDescription
                    run.result.remaining += queue.count - index - 1
                    return Array(queue[(index + 1)...])
                }
            }
            run.completed += 1
        }
        await run.report(.downloading)
        return []
    }

    private func isDownloaded(_ item: CollectionItem) async throws -> Bool {
        if try await archive.downloaded(identity: item.archiveIdentity) { return true }
        // Without a media-level ID, one archived item of the post stands for the post.
        guard item.directMediaURL == nil, GallerySite(rawValue: item.site) == nil,
              let sourceID = item.sourceID, !sourceID.isEmpty else { return false }
        return try await archive.downloaded(site: item.site, sourceID: sourceID)
    }

    // MARK: Listing

    private func list(_ context: Context) async throws -> Listing {
        let request = context.request
        switch request.source {
        case .adapter(let id, let collection):
            let response = try await adapters.scan(
                id: id, collection: collection, browser: request.session.browser, limit: request.limit
            )
            var seen = Set<String>()
            let items = response.items.filter { seen.insert($0.mediaID).inserted }
                .map { $0.collectionItem(site: request.site, collection: collection) }
            return Listing(entries: [(request.collectionIDs[0], items)])
        case .builtIn(let collections) where GallerySite(rawValue: request.site) != nil:
            return Listing(try await galleryDl.list(
                request, collections: collections, expectedOwnerID: context.ownerID
            ), order: collections)
        case .builtIn(let collections):
            var entries: [(collection: String, items: [CollectionItem])] = []
            for collection in collections {
                let items = try await ytDlp.list(collection, session: request.session, limit: request.limit)
                entries.append((collection.rawValue, items))
            }
            return Listing(entries: entries)
        }
    }

    /// Merges the same media found in several collections and marks what is already archived.
    private func annotate(_ listing: Listing, ownerID: String?) async throws -> ScanResult {
        var order: [ArchiveIdentity] = []
        var merged: [ArchiveIdentity: ScanItem] = [:]
        for (collection, items) in listing.entries {
            for item in items {
                let seen = try await archive.collectionContains(
                    site: item.site, collectionName: item.collectionName, mediaID: item.mediaID, ownerID: ownerID
                )
                if var existing = merged[item.archiveIdentity] {
                    if !existing.collections.contains(collection) {
                        existing.collections.append(collection)
                        if seen { existing.previouslySeenCollections.append(collection) }
                    }
                    if item.quality > existing.item.quality { existing.item = item }
                    merged[item.archiveIdentity] = existing
                } else {
                    order.append(item.archiveIdentity)
                    merged[item.archiveIdentity] = ScanItem(
                        item: item, collections: [collection],
                        previouslySeenCollections: seen ? [collection] : [],
                        alreadyDownloaded: try await isDownloaded(item)
                    )
                }
            }
        }
        return ScanResult(
            collections: listing.entries.map(\.collection), items: order.compactMap { merged[$0] },
            occurrences: listing.entries.reduce(0) { $0 + $1.items.count }, diagnostics: listing.diagnostics
        )
    }

    private static func merge(_ first: [CollectionDiagnostic], _ second: [CollectionDiagnostic]) -> [CollectionDiagnostic] {
        second.reduce(into: first) { merged, next in
            guard let index = merged.firstIndex(where: { $0.collection == next.collection }) else {
                merged.append(next)
                return
            }
            merged[index] = CollectionDiagnostic(
                collection: next.collection, pages: merged[index].pages + next.pages,
                entries: merged[index].entries + next.entries,
                lastPageEntries: next.lastPageEntries, stop: next.stop
            )
        }
    }

    // MARK: Access

    private func observe<T: Sendable>(
        _ request: CollectionRequest, stage: IssueStage, authLoadBudget: Int? = nil,
        _ operation: () async throws -> T
    ) async throws -> T {
        try await IssueJournal.observe(
            journal: IssueJournal(archive: archive), scope: .site(request.site), stage: stage,
            authLoadBudget: authLoadBudget, operation
        )
    }

    /// Holds the site's work leases for the whole operation, confirms the X account, and turns a
    /// rate limit or security check into a pause that later runs respect.
    private func withAccess<T>(
        _ request: CollectionRequest, requiresOwner: Bool = false, knownOwnerID: String? = nil,
        _ operation: (Context) async throws -> T
    ) async throws -> T {
        guard GallerySite(rawValue: request.site) != nil else {
            return try await operation(Context(request: request, ownerID: nil))
        }
        guard request.isX else {
            let lease = try CollectionWorkCoordinator.acquire(
                scope: CollectionWorkScope(site: request.site, session: request.session), directory: coordinationDirectory
            )
            defer { withExtendedLifetime(lease) {} }
            return try await operation(Context(request: request, ownerID: nil))
        }

        let sessionLease = try acquireX(ownerID: nil, session: request.session)
        defer { withExtendedLifetime(sessionLease) {} }
        var context = Context(request: request, ownerID: knownOwnerID)
        do {
            if knownOwnerID == nil {
                let identity = try await galleryDl.verifyIdentity(request.session, handle: request.handle)
                context = Context(
                    request: request, ownerID: identity?.evidence == .serverVerified ? identity?.userID : nil
                )
            }
            if requiresOwner, context.ownerID == nil {
                throw GalleryDlError.scanFailed(
                    "X could not confirm which account is signed in, so ClipBox changed nothing. Check the browser session and try again."
                )
            }
            let ownerLease = try context.ownerID.map { try acquireX(ownerID: $0, session: request.session) }
            defer { withExtendedLifetime(ownerLease) {} }
            return try await operation(context)
        } catch let error as GalleryDlError {
            if case .accountMismatch = error { loaded = nil }
            try pauseIfNeeded(error, context: context)
            throw error
        }
    }

    private func acquireX(ownerID: String?, session: BrowserSession) throws -> XWorkLease {
        try XWorkCoordinator.acquire(
            scope: XWorkScope(ownerID: ownerID, session: session), directory: coordinationDirectory
        )
    }

    private static func stopsRequests(_ error: GalleryDlError) -> Bool {
        switch error {
        case .rateLimited, .securityChallenge: true
        default: false
        }
    }

    private func pauseIfNeeded(_ error: GalleryDlError, context: Context) throws {
        guard context.request.isX else { return }
        let seconds: TimeInterval, reason: String
        switch error {
        case .rateLimited(let retryAfter):
            seconds = min(max(retryAfter ?? 15 * 60, 60), 6 * 60 * 60)
            reason = "an X rate limit"
        case .securityChallenge:
            seconds = 30 * 60
            reason = "an X security check"
        default:
            return
        }
        for ownerID in Set([nil, context.ownerID]) {
            try XWorkCoordinator.setCooldown(
                scope: XWorkScope(ownerID: ownerID, session: context.request.session),
                until: Date().addingTimeInterval(seconds), reason: reason, directory: coordinationDirectory
            )
        }
    }

    /// The running totals of one sync.
    private struct Run {
        let context: Context
        let outputDirectory: URL?
        let progress: SyncProgressHandler?
        var result: SyncResult
        var completed = 0
        private var total: Int?

        init(_ context: Context, outputDirectory: URL?, progress: SyncProgressHandler?) {
            self.context = context
            self.outputDirectory = outputDirectory
            self.progress = progress
            result = SyncResult(collections: context.request.collectionIDs)
        }

        mutating func count(_ scan: ScanResult) {
            result.scannedOccurrences += scan.scannedOccurrences
            result.uniqueMedia += scan.uniqueMediaCount
            result.duplicatesCollapsed += scan.duplicateOccurrencesCollapsed
        }

        mutating func beginItems(_ count: Int) {
            completed = 0
            total = count
        }

        mutating func fail(_ item: CollectionItem, _ error: Error) {
            result.failures.append(SyncFailure(item: item, error: error.localizedDescription))
            result.failed = result.failures.count
        }

        mutating func cancel(remaining: Int) {
            IssueJournal.interrupt()
            result.cancelled = true
            result.stoppedReason = "Cancelled"
            result.remaining += remaining
        }

        func report(_ stage: SyncProgress.Stage, title: String? = nil) async {
            await progress?(SyncProgress(
                stage: stage, completed: completed, total: stage == .listing ? nil : total,
                downloaded: result.downloaded, skipped: result.skippedAlreadyArchived,
                failed: result.failed, currentTitle: title
            ))
        }
    }
}

private extension CollectionItem {
    var quality: (Double, Int) { (bitrate ?? 0, (width ?? 0) * (height ?? 0)) }
}
