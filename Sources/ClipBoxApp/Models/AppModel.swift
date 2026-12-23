import AppKit
import ClipBoxCore
import Observation

enum Source: Hashable, Identifiable {
    case x, instagram, youtube
    case adapter(PrivateAdapterManifest)

    static let builtIn: [Source] = [.x, .instagram, .youtube]

    static func == (left: Source, right: Source) -> Bool { left.id == right.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var id: String {
        switch self {
        case .x: "x"
        case .instagram: "instagram"
        case .youtube: "youtube"
        case .adapter(let manifest): "custom:" + manifest.id
        }
    }

    var name: String {
        switch self {
        case .x: "X"
        case .instagram: "Instagram"
        case .youtube: "YouTube"
        case .adapter(let manifest): manifest.displayName
        }
    }

    var symbol: String {
        switch self {
        case .x: "bookmark"
        case .instagram: "camera"
        case .youtube: "play.rectangle"
        case .adapter: "puzzlepiece.extension"
        }
    }

    var collections: [BuiltInCollection] {
        switch self {
        case .x: [.xBookmarks, .xLikes]
        case .instagram: [.instagramSaved]
        case .youtube: [.youtubeLiked, .youtubeWatchLater]
        case .adapter: []
        }
    }

    var signInPage: URL? {
        switch self {
        case .x: URL(string: "https://x.com/login")
        case .instagram: URL(string: "https://www.instagram.com/accounts/login/")
        case .youtube: URL(string: "https://www.youtube.com/account")
        case .adapter: nil
        }
    }
}

/// Everything shared between screens: settings, the archive, installed tools and sign-ins.
@MainActor @Observable
final class AppModel {
    private(set) var preferences: ClipBoxPreferences
    private(set) var settingsError: String?
    private(set) var tools: ToolReport?
    private(set) var adapters: [PrivateAdapterManifest] = []
    private(set) var history: [ArchiveRecord] = []
    private(set) var signIns: BrowserSessionDiscoveryReport?
    var settingsTab = SettingsTab.general

    let archive: ArchiveStore
    let adapterManager = PrivateAdapterManager()
    let link: LinkModel
    private var collectionModels: [Source: CollectionModel] = [:]

    init() throws {
        archive = try ArchiveStore()
        link = try LinkModel(archive: archive)
        do { preferences = try ClipBoxPreferencesStore.load() } catch {
            preferences = ClipBoxPreferences()
            settingsError = error.localizedDescription
        }
        link.app = self
    }

    var session: BrowserSession {
        preferences.browserSession ?? signIns?.sessions.first ?? BrowserSession(browser: .chrome)
    }

    var savedRecords: [ArchiveRecord] { history.filter { $0.status == .downloaded } }

    var outputDirectory: URL { preferences.resolvedOutputDirectory }

    func update(_ change: (inout ClipBoxPreferences) -> Void) {
        do {
            preferences = try ClipBoxPreferencesStore.update(change)
            settingsError = nil
        } catch {
            // Keep the choice for this session even if it could not be stored.
            change(&preferences)
            settingsError = tr("설정을 저장하지 못했습니다: ", "Couldn't save settings: ") + error.localizedDescription
        }
    }

    func reloadPreferences() {
        if let loaded = try? ClipBoxPreferencesStore.load() { preferences = loaded }
    }

    func model(for source: Source) -> CollectionModel? {
        if let model = collectionModels[source] { return model }
        guard let model = try? CollectionModel(source: source, app: self) else { return nil }
        collectionModels[source] = model
        return model
    }

    func label(_ session: BrowserSession) -> String { signIns?.labels[session.id] ?? session.displayName }

    /// Looks for browser profiles. Reading Safari's folder can make macOS ask for permission, so
    /// this runs when a sign-in is about to matter rather than at launch.
    func findSignIns(refresh: Bool = false) async {
        guard refresh || signIns == nil else { return }
        signIns = await Task.detached { BrowserSessionDiscovery.report() }.value
    }

    /// A sign-in only helps in the browser it will be read from, so open the page there.
    func openInSelectedBrowser(_ page: URL) {
        let identifier = switch session.browser {
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .chromium: "org.chromium.Chromium"
        case .firefox: "org.mozilla.firefox"
        case .brave: "com.brave.Browser"
        case .edge: "com.microsoft.edgemac"
        }
        guard let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            NSWorkspace.shared.open(page)
            return
        }
        NSWorkspace.shared.open([page], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }

    func refreshTools() async { tools = await ToolReport.current() }

    func refreshAdapters() async { adapters = (try? await adapterManager.list()) ?? [] }

    func refreshHistory() async {
        if let records = try? await archive.allRecords() {
            history = records.sorted { ($0.downloadedAt ?? $0.firstSeenAt) > ($1.downloadedAt ?? $1.firstSeenAt) }
        }
    }

    // MARK: Quitting

    var isBusy: Bool { link.isBusy || collectionModels.values.contains(where: \.isBusy) }

    /// Stops running downloads and waits for their tools to exit.
    func stopEverything() async {
        await link.stopAndWait()
        for model in collectionModels.values { await model.stopAndWait() }
    }
}
