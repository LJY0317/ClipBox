import ClipBoxCore
import Foundation
import Observation

/// One saved-items source: check what is there, review it, download what is new.
@MainActor @Observable
final class CollectionModel {
    enum Activity { case idle, checking, loadingMore, downloading }

    let source: Source
    var enabledCollections: Set<BuiltInCollection> { didSet { storeXCollections() } }
    var adapterCollection: String
    var search = ""
    var showsOnlyNew = false
    private(set) var activity = Activity.idle
    private(set) var progress: SyncProgress?
    private(set) var result: SyncResult?
    private(set) var message: UserMessage?
    private(set) var signInStatus: String?
    private var preview: (request: CollectionRequest, content: CollectionPreview)?

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private let service: CollectionService
    @ObservationIgnored private var resultRequest: CollectionRequest?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(source: Source, app: AppModel) throws {
        self.source = source
        self.app = app
        service = try CollectionService(archive: app.archive, adapters: app.adapterManager)
        enabledCollections = source == .x
            ? Set(app.preferences.xCollections ?? source.collections) : Set(source.collections.prefix(1))
        if case .adapter(let manifest) = source { adapterCollection = manifest.collections.first?.id ?? "" }
        else { adapterCollection = "" }
    }

    var isBusy: Bool { activity != .idle }
    var needsHandle: Bool { enabledCollections.contains(where: \.requiresAccountName) }

    /// How many of the newest entries a check reads. X loads page by page instead.
    var usesLimit: Bool { source != .x }

    private func request(limit: Int?) throws -> CollectionRequest {
        if case .adapter(let manifest) = source {
            return CollectionRequest(adapter: manifest.id, collection: adapterCollection, session: app.session, limit: limit)
        }
        return try CollectionRequest(
            collections: source.collections.filter(enabledCollections.contains), session: app.session,
            handle: app.preferences.xHandle,
            mediaTypes: source == .x ? app.preferences.mediaTypes ?? .all : .all, limit: limit
        )
    }

    private var checkRequest: CollectionRequest? { try? request(limit: app.preferences.scanLimit ?? 100) }

    var canCheck: Bool { !isBusy && checkRequest != nil }

    /// The reviewed items, as long as they still match the settings on screen.
    var current: CollectionPreview? {
        guard let preview, preview.request == checkRequest else { return nil }
        return preview.content
    }

    var visibleItems: [ScanItem] {
        guard let items = current?.result.items else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard !showsOnlyNew || !item.alreadyDownloaded else { return false }
            guard !query.isEmpty else { return true }
            // A pasted post address finds that post even when only its number matches.
            let postID = URL(string: query).flatMap { $0.host == nil ? nil : $0.lastPathComponent }
            return [item.item.title, item.item.creator, item.item.sourceURL]
                .contains { $0?.localizedCaseInsensitiveContains(query) == true }
                || (postID != nil && item.item.sourceID == postID)
        }
    }

    var moreCollections: [BuiltInCollection] { source.collections.filter { current?.hasMore.contains($0) == true } }

    // MARK: Actions

    func check() {
        guard canCheck else { return }
        result = nil
        preview = nil
        run(.checking) { [self] in
            guard let request = checkRequest else { return }
            preview = (request, try await service.beginPreview(request))
        }
    }

    func loadMore(_ collection: BuiltInCollection) {
        guard let request = checkRequest, current != nil, !isBusy else { return }
        run(.loadingMore) { [self] in preview = (request, try await service.loadMore(collection)) }
    }

    func downloadNew() {
        guard let request = checkRequest, current != nil, !isBusy else { return }
        download({ request }) { [service] _, output, progress in
            try await service.syncPreview(outputDirectory: output, progress: progress)
        }
    }

    func downloadEverything() {
        guard canCheck else { return }
        download({ try self.request(limit: nil) }) { [service] request, output, progress in
            try await service.sync(request, outputDirectory: output, progress: progress)
        }
    }

    func retryFailures() {
        guard let request = resultRequest, let failures = result?.failures, !failures.isEmpty, !isBusy else { return }
        download({ request }) { [service] request, output, progress in
            try await service.retry(failures, request: request, outputDirectory: output, progress: progress)
        }
    }

    func checkSignIn() {
        guard source == .x, !isBusy else { return }
        run(.checking) { [self] in
            let check = try await GalleryDlClient().checkSession(app.session, handle: app.preferences.xHandle, journal: IssueJournal())
            if let failure = check.failure { message = UserMessage(failure) }
            else if let handle = check.identity?.handle {
                signInStatus = tr("@\(handle) 계정으로 로그인되어 있습니다.", "Signed in as @\(handle).")
                if app.preferences.xHandle?.isEmpty != false { app.update { $0.xHandle = handle } }
            } else {
                signInStatus = tr("로그인되어 있지만 X가 계정을 확인해 주지 않았습니다.", "Signed in, but X didn't confirm the account.")
            }
        }
    }

    func stop() { task?.cancel() }

    func stopAndWait() async {
        task?.cancel()
        await task?.value
    }

    private func download(
        _ makeRequest: @escaping @MainActor () throws -> CollectionRequest,
        _ work: @escaping @Sendable (CollectionRequest, URL, @escaping SyncProgressHandler) async throws -> SyncResult
    ) {
        let output = app.outputDirectory
        progress = nil
        run(.downloading) { [self] in
            defer { Task { await app.refreshHistory() } }
            let request = try makeRequest()
            let outcome = try await work(request, output) { [weak self] value in await self?.show(value) }
            result = outcome
            resultRequest = request
            // The download used up the reviewed list; a new check shows what is saved now.
            preview = nil
        }
    }

    private func show(_ value: SyncProgress) { progress = value }

    /// Finds browser sign-ins first, because that can change which one is selected. Work that
    /// depends on the selection reads it inside `work`.
    private func run(_ activity: Activity, _ work: @escaping @MainActor () async throws -> Void) {
        self.activity = activity
        message = nil
        signInStatus = nil
        task = Task {
            await app.findSignIns()
            do { try await work() }
            catch is CancellationError {}
            catch { message = UserMessage(error) }
            self.activity = .idle
            progress = nil
        }
    }

    private func storeXCollections() {
        guard source == .x, enabledCollections != Set(app.preferences.xCollections ?? []) else { return }
        let ordered = source.collections.filter(enabledCollections.contains)
        app.update { $0.xCollections = ordered }
    }
}
