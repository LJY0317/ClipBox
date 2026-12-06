import AppKit
import ClipBoxCore
import Combine
import Foundation
import OSLog

enum CollectionSourceMode: String, CaseIterable, Identifiable {
    case xCollections
    case instagramSaved
    case youtubeLiked
    case youtubeWatchLater

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .xCollections: "X Likes & Bookmarks"
        case .instagramSaved: "Instagram Saved Videos"
        case .youtubeLiked: "YouTube Liked Videos"
        case .youtubeWatchLater: "YouTube Watch Later"
        }
    }
}

@MainActor
final class CollectionViewModel: ObservableObject {
    private static let browserLogger = Logger(subsystem: "io.github.LJY0317.ClipBox", category: "BrowserSessions")
    @Published var selectedSource: CollectionSourceMode = .xCollections { didSet { persistScanSettings() } }
    @Published var xLikesEnabled = true { didSet { persistScanSettings() } }
    @Published var xBookmarksEnabled = true { didSet { persistScanSettings() } }
    @Published var browser: BrowserCookieSource = .chrome
    @Published var browserProfile = ""
    @Published var browserContainer = ""
    @Published var availableSessions: [BrowserSession] = []
    @Published private var profileLabels: [String: String] = [:]
    @Published var discoveryIssues: [BrowserSessionDiscoveryIssue] = []
    @Published var sessionChecks: [BrowserSessionCheck] = []
    @Published var rememberAccount = true
    private var workTask: Task<Void, Never>?
    private let sessionClient = GalleryDlClient()
    @Published var xAccountName = ""
    @Published var mediaTypes: MediaTypeSelection = .defaultSelection { didSet { persistScanSettings() } }
    @Published var scanLimit = 100 { didSet { persistScanSettings() } }
    @Published var scanAll = false { didSet { persistScanSettings() } }
    @Published var outputDirectory: URL
    @Published var scanResult: CollectionBatchScanResult?
    @Published var comparison: CollectionComparison?
    @Published var previewCollection: BuiltInCollection = .xLikes
    @Published var previewRowLimit = 50
    @Published var isPagedXPreview = false
    @Published var pagedPreviewHasMoreCollections: Set<BuiltInCollection> = []
    @Published var snapshotWarning: String?
    @Published var comparisonPostURL = ""
    var postComparisonMessage: String? {
        guard !comparisonPostURL.isEmpty, let snapshot = comparison?.current else { return nil }
        guard let url = URL(string: comparisonPostURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(url.host?.lowercased() ?? ""),
              let status = url.pathComponents.firstIndex(of: "status"),
              url.pathComponents.indices.contains(status + 1),
              url.pathComponents[status + 1].allSatisfy(\.isNumber) else {
            return text("/status/와 게시물 번호가 포함된 X 게시물 주소를 붙여넣어 주세요.", "Paste an X post URL containing /status/ and its numeric ID.")
        }
        let matches = snapshot.entries.filter { $0.postID == url.pathComponents[status + 1] }
        if matches.isEmpty {
            return text(
                "이번 확인에서는 이 게시물을 찾지 못했습니다. 확인 범위 밖이거나, 저장할 사진·동영상이 없거나, X가 이번 목록에 포함하지 않았을 수 있습니다.",
                "This post wasn't found in the checked items. It may be outside the selected range, have no downloadable photos or videos, or not be included by X this time."
            )
        }
        return matches.map {
            "\(collectionName($0.collection)) #\($0.position) · \(mediaTypeName($0.type)) · \($0.downloaded ? text("이미 저장됨", "Already Saved") : text("새 항목", "New"))"
        }.joined(separator: "\n")
    }

    var observedRows: [CollectionObservation] {
        comparison?.current.entries.filter { $0.collection == previewCollection } ?? []
    }
    @Published var syncResult: CollectionBatchSyncResult?
    @Published var syncProgress: CollectionSyncProgress?
    @Published var isWorking = false
    @Published var statusMessage = ""
    @Published var errorMessage: String?

    private let service: CollectionSyncService?
    private let initializationError: Error?

    init() {
        let preferences = (try? ClipBoxPreferencesStore.load()) ?? ClipBoxPreferences()
        selectedSource = preferences.collectionSource.flatMap(CollectionSourceMode.init(rawValue:)) ?? .xCollections
        if let enabled = preferences.enabledXCollections {
            xLikesEnabled = enabled.contains(.xLikes)
            xBookmarksEnabled = enabled.contains(.xBookmarks)
        }
        mediaTypes = preferences.collectionMediaTypes ?? .defaultSelection
        scanAll = preferences.collectionScanAll ?? false
        scanLimit = min(1_000_000, max(1, preferences.collectionScanLimit ?? 100))
        outputDirectory = preferences.resolvedOutputDirectory
        xAccountName = preferences.xAccountHandle ?? ""
        let discovery = BrowserSessionDiscovery.report()
        let discovered = discovery.sessions
        availableSessions = discovered
        profileLabels = discovery.labels
        discoveryIssues = discovery.issues
        let safariIssueKinds = discovery.issues.filter { $0.browser == .safari }.map(\.kind.rawValue).joined(separator: ",")
        Self.browserLogger.info("Local Safari discovery stores=\(discovery.discoveredSafariStoreCount, privacy: .public) issues=\(safariIssueKinds, privacy: .public)")
        let initialSession = preferences.xBrowserSession ?? discovered.first ?? BrowserSession(browser: .chrome)
        browser = initialSession.browser
        browserProfile = initialSession.profile ?? ""
        browserContainer = initialSession.container ?? ""
        do {
            service = try CollectionSyncService()
            initializationError = nil
        } catch {
            service = nil
            initializationError = error
        }
    }

    private func persistScanSettings() {
        do {
            var preferences = try ClipBoxPreferencesStore.load()
            preferences.collectionScanAll = scanAll
            preferences.collectionScanLimit = scanLimit
            preferences.collectionSource = selectedSource.rawValue
            preferences.enabledXCollections = [.xLikes, .xBookmarks].filter { $0 == .xLikes ? xLikesEnabled : xBookmarksEnabled }
            preferences.collectionMediaTypes = mediaTypes
            try ClipBoxPreferencesStore.save(preferences)
        } catch { errorMessage = text("확인 범위 설정을 이 Mac에 저장하지 못했습니다.", "Couldn't save these check settings on this Mac.") }
    }

    var effectiveLimit: Int? {
        if scanAll { return nil }
        if isXMode { return 50 }
        return max(1, scanLimit)
    }

    var currentPreviewHasMore: Bool {
        pagedPreviewHasMoreCollections.contains(previewCollection)
    }

    var currentPreviewPageResponses: Int {
        let key: String
        switch previewCollection {
        case .xLikes: key = "Likes"
        case .xBookmarks: key = "Bookmarks"
        default: return 0
        }
        return scanResult?.diagnostics?.first { $0.collection == key }?.pages ?? 0
    }

    var selectedCollections: [BuiltInCollection] {
        switch selectedSource {
        case .xCollections:
            var collections: [BuiltInCollection] = []
            if xLikesEnabled { collections.append(.xLikes) }
            if xBookmarksEnabled { collections.append(.xBookmarks) }
            return collections
        case .instagramSaved:
            return [.instagramSaved]
        case .youtubeLiked:
            return [.youtubeLiked]
        case .youtubeWatchLater:
            return [.youtubeWatchLater]
        }
    }

    var isXMode: Bool {
        selectedSource == .xCollections
    }

    var isInstagramMode: Bool {
        selectedSource == .instagramSaved
    }

    var usesGalleryBrowserSession: Bool {
        isXMode || isInstagramMode
    }

    var effectiveMediaTypes: MediaTypeSelection {
        isInstagramMode ? MediaTypeSelection(types: [.video]) : mediaTypes
    }

    var requiresXAccountName: Bool {
        selectedCollections.contains(.xLikes)
    }

    var hasRequiredXAccountName: Bool {
        !requiresXAccountName || BuiltInCollection.normalizedAccountName(xAccountName) != nil
    }

    var hasSelectedCollections: Bool {
        !selectedCollections.isEmpty
    }

    var hasSelectedMediaTypes: Bool {
        !effectiveMediaTypes.isEmpty
    }

    var canRun: Bool {
        hasSelectedCollections && hasSelectedMediaTypes && hasRequiredXAccountName && !isWorking
    }

    var normalizedXAccountName: String {
        xAccountName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    }

    func setSource(_ source: CollectionSourceMode) {
        selectedSource = source
        sessionChecks = []
        clearResults()
    }

    func isXCollectionEnabled(_ collection: BuiltInCollection) -> Bool {
        switch collection {
        case .xLikes: xLikesEnabled
        case .xBookmarks: xBookmarksEnabled
        case .youtubeLiked, .youtubeWatchLater, .instagramSaved: false
        }
    }

    func setXCollection(_ collection: BuiltInCollection, enabled: Bool) {
        switch collection {
        case .xLikes:
            xLikesEnabled = enabled
        case .xBookmarks:
            xBookmarksEnabled = enabled
        case .youtubeLiked, .youtubeWatchLater, .instagramSaved:
            return
        }
        clearResults()
    }

    func setXAccountName(_ value: String) {
        xAccountName = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        sessionChecks = []
        clearResults()
    }

    func isMediaTypeEnabled(_ type: MediaAssetType) -> Bool {
        mediaTypes.contains(type)
    }

    func setMediaType(_ type: MediaAssetType, enabled: Bool) {
        mediaTypes.set(type, enabled: enabled)
        clearResults()
    }

    func setOutputDirectory(_ url: URL) {
        outputDirectory = url
        var preferences = (try? ClipBoxPreferencesStore.load()) ?? ClipBoxPreferences()
        preferences.outputDirectoryPath = url.path
        do {
            try ClipBoxPreferencesStore.save(preferences)
            errorMessage = nil
        } catch {
            errorMessage = text(
                "저장할 폴더를 기억하지 못했습니다. 이번 작업에는 선택한 폴더를 계속 사용할 수 있습니다.",
                "ClipBox couldn't remember this folder, but you can still use it for this task."
            )
        }
    }

    func preview() {
        guard let service else {
            errorMessage = initializationError?.localizedDescription ?? text("저장한 항목 가져오기 기능을 사용할 수 없습니다.", "Saved-item downloads aren't available right now.")
            return
        }
        guard canRun else {
            errorMessage = validationMessage
            return
        }

        isWorking = true
        errorMessage = nil
        syncResult = nil
        scanResult = nil
        comparison = nil
        isPagedXPreview = false
        pagedPreviewHasMoreCollections = []
        snapshotWarning = nil
        statusMessage = text("\(sourceName(selectedSource))을 확인하는 중…", "Checking \(selectedSource.displayName)…")
            + fullScanStatusSuffix

        let collections = selectedCollections
        let browser = browser
        let accountName = normalizedXAccountName
        let mediaTypes = effectiveMediaTypes
        let limit = effectiveLimit
        let session = selectedSession
        workTask = Task {
            do {
                let result: CollectionBatchScanResult
                if isXMode && !scanAll {
                    let page = try await service.beginPagedXPreview(
                        collections: collections,
                        accountName: accountName,
                        cookiesFromBrowser: browser,
                        browserProfile: session.profile,
                        browserContainer: session.container,
                        mediaTypes: mediaTypes,
                        pageSize: 50
                    )
                    result = page.result
                    isPagedXPreview = true
                    pagedPreviewHasMoreCollections = page.hasMoreCollections
                } else {
                    result = try await service.scan(
                        collections: collections,
                        accountName: accountName,
                        cookiesFromBrowser: browser,
                        browserProfile: usesGalleryBrowserSession ? session.profile : nil,
                        browserContainer: usesGalleryBrowserSession ? session.container : nil,
                        mediaTypes: mediaTypes,
                        limit: limit
                    )
                    isPagedXPreview = false
                    pagedPreviewHasMoreCollections = []
                }
                scanResult = result
                snapshotWarning = nil
                let snapshot = CollectionSnapshot(result: result, limit: limit, mediaTypes: mediaTypes)
                if isPagedXPreview {
                    comparison = CollectionComparison(current: snapshot, previousDate: nil,
                        added: snapshot.entries.count, notReturned: [])
                } else {
                    do {
                        comparison = try await CollectionSnapshotStore.shared.record(snapshot, session: session, handle: accountName)
                    } catch {
                        comparison = CollectionComparison(current: snapshot, previousDate: nil, added: snapshot.entries.count, notReturned: [])
                        snapshotWarning = text("항목은 확인했지만 다음에 비교할 수 있도록 이번 결과를 저장하지 못했습니다.", "Items were checked, but ClipBox couldn't save this result for comparison next time.")
                    }
                }
                previewCollection = collections.first ?? .xLikes
                previewRowLimit = 50
                saveConnection(session)
                let executionNote = await service.lastExecutionNote
                statusMessage = scanSummary(result) + englishExecutionNote(executionNote)
            } catch is CancellationError {
                statusMessage = text("중지했습니다. 이미 다운로드한 항목은 그대로 유지됩니다.", "Stopped. Items already downloaded stay saved.")
            } catch {
                errorMessage = friendlyError(error)
                statusMessage = ""
            }
            isWorking = false
        }
    }

    func loadNextXPreviewPage() {
        guard let service, isPagedXPreview, currentPreviewHasMore, !isWorking else { return }
        let collection = previewCollection
        let browser = browser
        let accountName = normalizedXAccountName
        let mediaTypes = effectiveMediaTypes
        let session = selectedSession
        isWorking = true
        errorMessage = nil
        statusMessage = text("\(collectionName(collection))의 다음 항목을 불러오는 중…", "Loading more items from \(collection.displayName)…")
        workTask = Task {
            do {
                let page = try await service.loadNextXPreviewPage(
                    collection: collection,
                    accountName: accountName,
                    cookiesFromBrowser: browser,
                    browserProfile: session.profile,
                    browserContainer: session.container,
                    mediaTypes: mediaTypes,
                    pageSize: 50
                )
                scanResult = page.result
                pagedPreviewHasMoreCollections = page.hasMoreCollections
                let snapshot = CollectionSnapshot(result: page.result, limit: effectiveLimit, mediaTypes: mediaTypes)
                comparison = CollectionComparison(current: snapshot, previousDate: nil,
                    added: snapshot.entries.count, notReturned: [])
                let executionNote = await service.lastExecutionNote
                statusMessage = scanSummary(page.result) + englishExecutionNote(executionNote)
            } catch is CancellationError {
                statusMessage = text("중지했습니다.", "Stopped.")
            } catch {
                errorMessage = friendlyError(error)
                statusMessage = ""
            }
            isWorking = false
        }
    }

    func thumbnailURL(for observation: CollectionObservation) -> URL? {
        guard let item = scanResult?.collectionItems?.first(where: {
            $0.collectionName == observation.collection.collectionName &&
            ($0.sourceID ?? $0.mediaID) == observation.postID &&
            $0.thumbnailURL != nil
        }), let value = item.thumbnailURL else { return nil }
        return URL(string: value)
    }

    func creatorHandle(for observation: CollectionObservation) -> String? {
        scanResult?.collectionItems?.first(where: {
            $0.collectionName == observation.collection.collectionName &&
            ($0.sourceID ?? $0.mediaID) == observation.postID
        })?.creator
    }

    func sync() {
        guard let service else {
            errorMessage = initializationError?.localizedDescription ?? text("저장한 항목 가져오기 기능을 사용할 수 없습니다.", "Saved-item downloads aren't available right now.")
            return
        }
        guard canRun else {
            errorMessage = validationMessage
            return
        }

        isWorking = true
        syncProgress = CollectionSyncProgress(stage: .preparing)
        errorMessage = nil
        statusMessage = text("\(sourceName(selectedSource))에서 새 항목을 다운로드하는 중…", "Downloading new items from \(selectedSource.displayName)…")
            + fullScanStatusSuffix

        let collections = selectedCollections
        let browser = browser
        let accountName = normalizedXAccountName
        let mediaTypes = effectiveMediaTypes
        let limit = effectiveLimit
        let outputDirectory = outputDirectory
        let session = selectedSession
        let updateProgress: CollectionSyncProgressHandler = { [weak self] value in
            await MainActor.run { self?.syncProgress = value }
        }
        workTask = Task {
            do {
                let result: CollectionBatchSyncResult
                if isXMode && !scanAll,
                   let loaded = try await service.syncLoadedXPreview(
                    collections: collections,
                    accountName: accountName,
                    cookiesFromBrowser: browser,
                    browserProfile: session.profile,
                    browserContainer: session.container,
                    outputDirectory: outputDirectory,
                    mediaTypes: mediaTypes,
                    progress: updateProgress
                   ) {
                    result = loaded
                } else {
                    result = try await service.sync(
                        collections: collections,
                        accountName: accountName,
                        cookiesFromBrowser: browser,
                        browserProfile: usesGalleryBrowserSession ? session.profile : nil,
                        browserContainer: usesGalleryBrowserSession ? session.container : nil,
                        outputDirectory: outputDirectory,
                        mediaTypes: mediaTypes,
                        limit: limit,
                        progress: updateProgress
                    )
                }
                syncResult = result
                scanResult = nil
                isPagedXPreview = false
                pagedPreviewHasMoreCollections = []
                saveConnection(session)
                let executionNote = await service.lastExecutionNote
                let summary = text(
                    "다운로드 \(result.downloaded)개 · 이미 저장됨 \(result.skippedAlreadyArchived)개 · 실패 \(result.failed)개 · 중복 제외 \(result.duplicatesCollapsed)개",
                    "Downloaded \(result.downloaded), already saved \(result.skippedAlreadyArchived), failed \(result.failed), duplicates skipped \(result.duplicatesCollapsed)."
                )
                if let reason = result.stoppedReason {
                    statusMessage = summary + text(" · 중단됨: \(reason)", " · Stopped: \(reason)") + englishExecutionNote(executionNote)
                } else {
                    statusMessage = summary + englishExecutionNote(executionNote)
                }
            } catch CollectionPreviewError.expired {
                // Do not silently replace a multi-page Preview with the ordinary
                // one-page sync. The user should explicitly refresh the reviewed list.
                errorMessage = text(
                    "확인한 목록의 사용 시간이 지나 다운로드를 시작하지 않았습니다. ‘항목 확인’을 다시 눌러 목록을 새로 불러와 주세요.",
                    "The checked list expired, so nothing was downloaded. Use Check Items again to refresh the list."
                )
                statusMessage = ""
            } catch is CancellationError {
                statusMessage = text("중지했습니다. 이미 다운로드한 항목은 그대로 유지됩니다.", "Stopped. Items already downloaded stay saved.")
            } catch {
                errorMessage = friendlyError(error)
                statusMessage = ""
            }
            isWorking = false
        }
    }

    var canRetryFailures: Bool {
        !isWorking && !(syncResult?.failures.isEmpty ?? true)
    }

    func retryFailures() {
        guard let service, let previous = syncResult, !previous.failures.isEmpty, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        syncProgress = CollectionSyncProgress(stage: .preparing, totalItems: previous.failures.count)
        statusMessage = text("실패한 항목만 다시 시도하는 중…", "Retrying failed items only…")
        let failures = previous.failures
        let session = selectedSession
        let outputDirectory = outputDirectory
        let mediaTypes = effectiveMediaTypes
        let browser = browser
        let accountName = normalizedXAccountName
        let updateProgress: CollectionSyncProgressHandler = { [weak self] value in
            await MainActor.run { self?.syncProgress = value }
        }
        workTask = Task {
            do {
                let result = try await service.retryFailures(failures, accountName: accountName,
                    cookiesFromBrowser: browser, browserProfile: session.profile,
                    browserContainer: session.container, outputDirectory: outputDirectory,
                    mediaTypes: mediaTypes, progress: updateProgress)
                syncResult = result
                statusMessage = text(
                    "다시 시도 완료: 다운로드 \(result.downloaded)개 · 이미 저장됨 \(result.skippedAlreadyArchived)개 · 실패 \(result.failed)개",
                    "Retry complete: downloaded \(result.downloaded), already saved \(result.skippedAlreadyArchived), failed \(result.failed)."
                )
                if let reason = result.stoppedReason {
                    statusMessage += text(" · 중단됨: \(reason)", " · Stopped: \(reason)")
                }
            } catch is CancellationError {
                statusMessage = text("재시도를 중지했습니다.", "Retry stopped.")
            } catch {
                errorMessage = friendlyError(error)
            }
            isWorking = false
        }
    }

    var selectedSession: BrowserSession {
        BrowserSession(browser: browser, profile: browserProfile, container: browserContainer)
    }

    func profileLabel(_ session: BrowserSession) -> String {
        profileLabels[session.id] ?? session.displayName
    }

    var profilesForBrowser: [BrowserSession] { availableSessions.filter { $0.browser == browser } }

    func setBrowser(_ value: BrowserCookieSource) {
        browser = value
        browserProfile = availableSessions.first { $0.browser == value }?.profile ?? ""
        browserContainer = ""
        sessionChecks = []
        clearResults()
    }

    func setBrowserProfile(_ value: String) {
        guard browserProfile != value else { return }
        browserProfile = value
        if browser != .firefox { browserContainer = "" }
        sessionChecks = []
        clearResults()
    }

    func setBrowserContainer(_ value: String) {
        guard browserContainer != value else { return }
        browserContainer = value
        sessionChecks = []
        clearResults()
    }

    func useSession(_ session: BrowserSession) {
        browser = session.browser
        browserProfile = session.profile ?? ""
        browserContainer = session.container ?? ""
        sessionChecks = []
        clearResults()
    }

    func openXLogin() {
        openLoginURL(
            "https://x.com/i/bookmarks",
            koreanInstruction: "브라우저에서 X에 로그인한 뒤 ClipBox로 돌아와 ‘로그인 확인’을 눌러 주세요.",
            englishInstruction: "Sign in to X in the browser, return to ClipBox, then use Check Sign-In."
        )
    }

    func openInstagramLogin() {
        openLoginURL(
            "https://www.instagram.com/",
            koreanInstruction: "브라우저에서 Instagram에 로그인한 뒤 ClipBox로 돌아와 ‘항목 확인’을 눌러 주세요.",
            englishInstruction: "Sign in to Instagram in the browser, return to ClipBox, then use Check Items."
        )
    }

    private func openLoginURL(
        _ urlString: String,
        koreanInstruction: String,
        englishInstruction: String
    ) {
        let identifiers: [BrowserCookieSource: String] = [
            .chrome: "com.google.Chrome", .firefox: "org.mozilla.firefox", .brave: "com.brave.Browser",
            .safari: "com.apple.Safari", .edge: "com.microsoft.edgemac", .chromium: "org.chromium.Chromium"
        ]
        guard let identifier = identifiers[browser],
              let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            errorMessage = text("선택한 브라우저가 설치되어 있지 않습니다. 다른 브라우저를 선택해 주세요.", "The selected browser is not installed. Choose another browser.")
            return
        }
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: application,
            configuration: NSWorkspace.OpenConfiguration())
        statusMessage = text(koreanInstruction, englishInstruction)
    }

    func refreshSessions() {
        guard !isWorking else { return }
        let discovery = BrowserSessionDiscovery.report()
        availableSessions = discovery.sessions
        profileLabels = discovery.labels
        discoveryIssues = discovery.issues
        let safariIssueKinds = discovery.issues.filter { $0.browser == .safari }.map(\.kind.rawValue).joined(separator: ",")
        Self.browserLogger.info("Local Safari discovery refresh stores=\(discovery.discoveredSafariStoreCount, privacy: .public) issues=\(safariIssueKinds, privacy: .public)")
        if !availableSessions.contains(selectedSession), let replacement = availableSessions.first(where: { $0.browser == browser }) {
            browserProfile = replacement.profile ?? ""
            browserContainer = replacement.container ?? ""
        }
        sessionChecks = []
        statusMessage = text("사용할 수 있는 브라우저 프로필을 다시 불러왔습니다.", "Refreshed the available browser profiles.")
    }

    func testSessions(all: Bool = false) {
        guard !isWorking else { return }
        if all {
            refreshSessions()
            return
        }
        let sessions = [selectedSession]
        isWorking = true
        errorMessage = nil
        sessionChecks = []
        workTask = Task {
            do {
                for session in sessions {
                    try Task.checkCancellation()
                    statusMessage = text("로그인 상태를 확인하는 중…", "Checking sign-in for \(session.displayName)…")
                    let result = try await sessionClient.checkSession(session,
                        accountName: BuiltInCollection.normalizedAccountName(xAccountName), journal: IssueJournal())
                    sessionChecks.append(result)
                    if result.connected { saveConnection(session) }
                }
                statusMessage = text(
                    "로그인 확인을 마쳤습니다. 브라우저에서 계정을 바꿨다면 다시 확인해 주세요.",
                    "Sign-in check complete. If you switch accounts in the browser, check again."
                )
            } catch is CancellationError { statusMessage = text("로그인 확인을 중지했습니다.", "Sign-in check stopped.") }
            catch { errorMessage = friendlyError(error) }
            isWorking = false
        }
    }

    func cancel() {
        workTask?.cancel()
        statusMessage = text("중지하는 중… 이미 다운로드한 항목은 그대로 유지됩니다.", "Stopping… Items already downloaded stay saved.")
    }

    func forgetConnection() {
        var preferences = (try? ClipBoxPreferencesStore.load()) ?? ClipBoxPreferences()
        preferences.xAccountHandle = nil
        preferences.xBrowserSession = nil
        do {
            try ClipBoxPreferencesStore.save(preferences)
            xAccountName = ""
            sessionChecks = []
            clearResults()
        } catch {
            errorMessage = text(
                "저장한 로그인 선택을 지우지 못했습니다. 잠시 후 다시 시도해 주세요.",
                "ClipBox couldn't forget the saved sign-in choice. Please try again."
            )
        }
    }

    private func saveConnection(_ session: BrowserSession) {
        guard isXMode else { return }
        var preferences = (try? ClipBoxPreferencesStore.load()) ?? ClipBoxPreferences()
        preferences.xBrowserSession = session
        preferences.xAccountHandle = rememberAccount ? BuiltInCollection.normalizedAccountName(xAccountName) : nil
        do { try ClipBoxPreferencesStore.save(preferences) }
        catch { errorMessage = text("작업은 끝났지만 선택한 로그인 정보를 이 Mac에 기억하지 못했습니다.", "The work finished, but ClipBox couldn't remember your selected sign-in on this Mac.") }
    }

    private var validationMessage: String {
        if !hasSelectedCollections {
            return text("좋아요나 북마크를 하나 이상 선택해 주세요.", "Select at least one X collection.")
        }
        if !hasSelectedMediaTypes {
            return text("다운로드할 파일 종류를 하나 이상 선택해 주세요.", "Select at least one file type.")
        }
        if !hasRequiredXAccountName {
            return text("좋아요를 가져오려면 X 사용자 이름을 입력해 주세요.", "Enter your X handle (1–15 letters, digits or underscores), or turn Likes off.")
        }
        return text("진행 중인 작업이 끝난 뒤 다시 시도해 주세요.", "Try again after the current task finishes.")
    }

    private func scanSummary(_ result: CollectionBatchScanResult) -> String {
        let overlap = result.duplicateOccurrencesCollapsed
        if overlap > 0 {
            return text(
                "항목 \(result.uniqueMediaCount)개를 찾았습니다. 새 항목 \(result.unarchivedCount)개 · 중복 \(overlap)개 제외.",
                "Found \(result.uniqueMediaCount) items. \(result.unarchivedCount) are new; \(overlap) duplicates were skipped."
            )
        }
        return text(
            "항목 \(result.uniqueMediaCount)개를 찾았습니다. 새 항목은 \(result.unarchivedCount)개입니다.",
            "Found \(result.uniqueMediaCount) items. \(result.unarchivedCount) are new."
        )
    }

    private func text(_ korean: String, _ english: String) -> String {
        AppLanguageStore.shared.text(korean, english)
    }

    private func englishExecutionNote(_ note: String) -> String {
        _ = note
        return ""
    }

    private var fullScanStatusSuffix: String {
        guard scanAll else { return "" }
        if isXMode {
            return text(
                " X의 요청 제한이 풀릴 때까지 잠시 기다릴 수 있으며 언제든 중지할 수 있습니다.",
                " Checking everything may pause while X temporarily limits requests; you can stop at any time."
            )
        }
        if isInstagramMode {
            return text(
                " 시간이 오래 걸리거나 Instagram에서 요청을 제한할 수 있으며 언제든 중지할 수 있습니다.",
                " Checking everything can take a long time or be temporarily limited by Instagram; you can stop at any time."
            )
        }
        return text(" 시간이 오래 걸릴 수 있으며 언제든 중지할 수 있습니다.", " Checking everything can take a long time; you can stop at any time.")
    }

    private func friendlyError(_ error: Error) -> String {
        if let coordinatorError = error as? XWorkCoordinatorError {
            switch coordinatorError {
            case .busy:
                return text("다른 X 작업이 진행 중입니다. 완료되면 다시 시도해 주세요.", "Another X task is running. Try again after it finishes.")
            case .cooldown(let until, _):
                let time = until.formatted(date: .abbreviated, time: .shortened)
                return text("X 요청이 일시 중지되었습니다. \(time) 이후 다시 시도해 주세요.", "X requests are paused until \(time). Try again after that time.")
            }
        }
        if let galleryError = error as? GalleryDlError {
            switch galleryError {
            case .unavailable:
                return text(
                    "X와 Instagram에서 저장한 항목을 가져오는 데 필요한 다운로드 구성 요소가 없습니다.",
                    "A download component needed for X and Instagram is missing."
                )
            case .rateLimited(let seconds):
                if let seconds {
                    let minutes = max(1, Int(ceil(seconds / 60)))
                    return text("사이트가 요청을 제한했습니다. 약 \(minutes)분 후 다시 시도해 주세요.", "The site limited requests. Try again in about \(minutes) minutes.")
                }
                return text(
                    "사이트가 잠시 요청을 제한하고 있습니다. 지금까지 받은 항목은 그대로 저장되어 있으니 잠시 후 다시 시도해 주세요.",
                    "The site is temporarily limiting requests. Items already downloaded are safe; try again a little later."
                )
            case .sessionExpired, .authenticationRequired:
                return text(
                    "선택한 브라우저의 로그인을 사용할 수 없습니다. 사이트에 다시 로그인한 뒤 ‘로그인 확인’을 눌러 주세요.",
                    "ClipBox can't use the selected browser sign-in. Sign in to the site again, then use Check Sign-In."
                )
            case .securityChallenge:
                return text(
                    "사이트에서 추가 확인을 요청했습니다. 선택한 브라우저에서 확인을 마친 뒤 다시 시도해 주세요.",
                    "The site needs an extra security check. Complete it in the selected browser, then try again."
                )
            case .accountMismatch:
                return text("브라우저의 X 계정이 선택한 계정과 다릅니다. 올바른 계정을 선택하고 ‘항목 확인’을 다시 눌러 주세요.", "The browser is signed in to a different X account. Choose the correct account and check items again.")
            case .accessDenied:
                return text(
                    "이 목록에 접근할 수 없습니다. 로그인한 계정에서 해당 목록을 볼 수 있는지 확인해 주세요.",
                    "ClipBox can't access this list. Check that the signed-in account can view it."
                )
            case .browserCookieAccessFailed(let browser, _):
                return text(
                    "ClipBox가 \(browser.displayName)의 로그인 정보를 읽을 수 없습니다. macOS 개인정보 보호 권한을 확인한 뒤 다시 시도해 주세요.",
                    "ClipBox can't read the sign-in from \(browser.displayName). Check macOS privacy permissions, then try again."
                )
            case .unsupportedSession:
                return text(
                    "선택한 브라우저 프로필은 현재 이 기능에서 사용할 수 없습니다. 다른 프로필이나 브라우저를 선택해 주세요.",
                    "This browser profile can't be used here right now. Choose another profile or browser."
                )
            case .missingAccountName:
                return text(
                    "좋아요를 가져오려면 로그인한 X 계정의 사용자 이름을 입력해 주세요.",
                    "Enter the username of the signed-in X account to download Likes."
                )
            case .scanFailed, .malformedOutput, .unsupportedCollection:
                return text(
                    "사이트에서 항목을 불러오지 못했습니다. 로그인 상태와 인터넷 연결을 확인한 뒤 다시 시도해 주세요.",
                    "ClipBox couldn't load items from the site. Check your sign-in and internet connection, then try again."
                )
            }
        }
        return text(
            "작업을 완료하지 못했습니다. 잠시 후 다시 시도해 주세요.",
            "ClipBox couldn't finish this task. Please try again."
        )
    }

    private func sourceName(_ source: CollectionSourceMode) -> String {
        switch source {
        case .xCollections: text("X 좋아요 · 북마크", "X Likes & Bookmarks")
        case .instagramSaved: text("Instagram 저장됨 동영상", "Instagram Saved Videos")
        case .youtubeLiked: text("YouTube 좋아요 표시한 동영상", "YouTube Liked Videos")
        case .youtubeWatchLater: text("YouTube 나중에 볼 동영상", "YouTube Watch Later")
        }
    }

    private func collectionName(_ collection: BuiltInCollection) -> String {
        switch collection {
        case .xLikes: text("X 좋아요", "X Likes")
        case .xBookmarks: text("X 북마크", "X Bookmarks")
        case .instagramSaved: text("Instagram 저장됨", "Instagram Saved")
        case .youtubeLiked: text("YouTube 좋아요", "YouTube Likes")
        case .youtubeWatchLater: text("YouTube 나중에 볼 동영상", "YouTube Watch Later")
        }
    }

    private func mediaTypeName(_ type: MediaAssetType) -> String {
        switch type {
        case .video: text("동영상", "Video")
        case .photo: text("사진", "Photo")
        case .animated: text("움직이는 이미지", "Animated")
        }
    }

    private func clearResults() {
        if let service {
            Task { await service.invalidateLoadedXPreview() }
        }
        scanResult = nil
        comparison = nil
        isPagedXPreview = false
        pagedPreviewHasMoreCollections = []
        snapshotWarning = nil
        syncResult = nil
        syncProgress = nil
        statusMessage = ""
        errorMessage = nil
    }
}
