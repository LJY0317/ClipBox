import ClipBoxCore
import Foundation
import Observation

@MainActor @Observable
final class LinkModel {
    enum Activity: Equatable {
        case idle
        case reading
        case downloading(number: Int, count: Int)
    }

    var address = "" { didSet { if address != oldValue, !isBusy { clear() } } }
    var usesSignIn = false
    var selection = Set<String>()
    private(set) var assets: [MediaAsset] = []
    private(set) var savedIDs = Set<String>()
    private(set) var activity = Activity.idle
    private(set) var transfer: TransferProgress?
    private(set) var message: UserMessage?
    private(set) var summary: String?
    private(set) var lastSavedFile: URL?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let service: ClipBoxService
    @ObservationIgnored private var task: Task<Void, Never>?

    init(archive: ArchiveStore) throws { service = try ClipBoxService(archive: archive) }

    var isBusy: Bool { activity != .idle }
    var chosen: [MediaAsset] { assets.filter { selection.contains($0.id) } }
    private var session: BrowserSession? { usesSignIn ? app?.session : nil }

    private var normalizedAddress: String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.contains(".") == true else { return nil }
        return url.absoluteString
    }

    var canRead: Bool { normalizedAddress != nil && !isBusy }

    func isSaved(_ asset: MediaAsset) -> Bool { asset.alreadyDownloaded || savedIDs.contains(asset.id) }

    func toggle(_ asset: MediaAsset) {
        guard !isBusy else { return }
        if selection.remove(asset.id) == nil { selection.insert(asset.id) }
    }

    func open(_ text: String) {
        guard !isBusy else { return }
        address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        read()
    }

    /// Reads the link. A single new item starts downloading right away; several wait for a choice.
    func read(signIn: Bool? = nil) {
        guard canRead, let url = normalizedAddress else { return }
        if let signIn { usesSignIn = signIn }
        clear()
        activity = .reading
        run { [self] in
            if usesSignIn { await app?.findSignIns() }
            assets = try await service.inspect(url: url, session: session).assets
            selection = Set(assets.filter { !$0.alreadyDownloaded }.map(\.id))
            if assets.count == 1 {
                if selection.isEmpty { summary = tr("이미 보관함에 있는 항목입니다.", "This is already in your library.") }
                else { try await downloadChosen() }
            }
        }
    }

    func download() {
        guard !isBusy, !chosen.isEmpty else { return }
        activity = .downloading(number: 1, count: chosen.count)
        run { [self] in try await downloadChosen() }
    }

    func stop() { task?.cancel() }

    func stopAndWait() async {
        task?.cancel()
        await task?.value
    }

    private func clear() {
        assets = []
        selection = []
        savedIDs = []
        message = nil
        summary = nil
        lastSavedFile = nil
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        message = nil
        summary = nil
        task = Task {
            do { try await work() }
            catch is CancellationError { summary = tr("중지했습니다. 다시 받으면 이어서 진행합니다.", "Stopped. Downloading again continues where it left off.") }
            catch { message = UserMessage(error, usedSignIn: usesSignIn) }
            activity = .idle
            transfer = nil
        }
    }

    private func downloadChosen() async throws {
        let queue = chosen
        var saved = 0
        var firstError: Error?
        defer { Task { await app?.refreshHistory() } }
        for (index, asset) in queue.enumerated() {
            try Task.checkCancellation()
            activity = .downloading(number: index + 1, count: queue.count)
            transfer = nil
            do {
                // An item that is already archived is only in the queue because the user chose it.
                let outcome = try await service.download(
                    asset, session: session, outputDirectory: app?.outputDirectory, force: isSaved(asset),
                    onProgress: { [weak self] progress in Task { @MainActor in self?.show(progress) } }
                )
                if case .downloaded(_, let path) = outcome { lastSavedFile = URL(fileURLWithPath: path) }
                savedIDs.insert(asset.id)
                selection.remove(asset.id)
                saved += 1
            } catch let error as CancellationError {
                throw error
            } catch {
                firstError = firstError ?? error
            }
        }
        if saved > 0 { summary = tr("\(saved)개를 저장했습니다.", "Saved \(saved) item\(saved == 1 ? "" : "s").") }
        if let firstError { message = UserMessage(firstError, usedSignIn: usesSignIn) }
    }

    private func show(_ progress: TransferProgress) {
        if case .downloading = activity { transfer = progress }
    }
}
