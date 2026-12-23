import Darwin
import Foundation

// The journal accepts only finite, public categories. Never add arbitrary strings
// from URLs, adapters, error messages, browser profiles or subprocess output.
public enum IssueScope: String, Codable, Sendable {
    case youtube, twitter, instagram, privateAdapter, generic

    static func site(_ site: String) -> Self {
        switch site {
        case "youtube": .youtube
        case "twitter", "x": .twitter
        case "instagram": .instagram
        default: site.hasPrefix("custom:") ? .privateAdapter : .generic
        }
    }

    static func sites(_ sites: [String]) -> Self {
        let scopes = Set(sites.map(Self.site))
        return scopes.count == 1 ? (scopes.first ?? .generic) : .generic
    }
}

public enum IssueStage: String, Codable, Sendable {
    case inspect, scan, sync, download, session, doctor
}

public enum IssueComponent: String, Codable, Sendable {
    case ytDlp, galleryDl, directMedia, privateAdapter, archive, process, session, core
}

public enum IssueDisposition: String, Codable, Sendable {
    case investigate, environment, external, userAction
}

public enum IssueKind: String, Codable, Sendable {
    case malformedResponse, protocolMismatch, archiveFailure, missingMediaURL
    case runtimeFailure, timeout, outputLimit, unknownFailure, httpOther
    case redundantAuthentication
    case missingDependency, configuration, permission, authentication, accountMismatch
    case rateLimited, securityChallenge, accessDenied, httpUnavailable, httpServer

    var advisory: Bool { self == .redundantAuthentication }

    public var disposition: IssueDisposition {
        switch self {
        case .missingDependency, .configuration, .permission: .environment
        case .authentication, .accountMismatch, .securityChallenge: .userAction
        case .rateLimited, .accessDenied, .httpUnavailable, .httpServer: .external
        default: .investigate
        }
    }
}

struct IssueKey: Codable, Hashable, Sendable {
    let scope: IssueScope
    let stage: IssueStage
    let component: IssueComponent
    let kind: IssueKind

    var id: String { [scope.rawValue, stage.rawValue, component.rawValue, kind.rawValue].joined(separator: ".") }

    static func classify(_ error: Error, scope: IssueScope, stage: IssueStage) -> Self? {
        // Expected lifecycle outcomes are not defects, nor are unattempted items.
        if error is CancellationError || error is XWorkCoordinatorError
            || error is CollectionWorkCoordinatorError || error is CollectionPreviewError
            || error is CollectionRequestError { return nil }
        let classification: (IssueComponent, IssueKind)
        switch error {
        case let error as GalleryDlError:
            switch error {
            case .unavailable: classification = (.galleryDl, .missingDependency)
            case .missingAccountName, .unsupportedSession: classification = (.galleryDl, .configuration)
            case .authenticationRequired, .signInRequired, .sessionExpired: classification = (.galleryDl, .authentication)
            case .browserCookieAccessFailed(_, let reason):
                classification = (.galleryDl, reason == "permissionDenied" ? .permission : reason == "unsupportedFormat" ? .malformedResponse : .configuration)
            case .rateLimited: classification = (.galleryDl, .rateLimited)
            case .securityChallenge: classification = (.galleryDl, .securityChallenge)
            case .accessDenied: classification = (.galleryDl, .accessDenied)
            case .accountMismatch: classification = (.session, .accountMismatch)
            case .malformedOutput: classification = (.galleryDl, .malformedResponse)
            case .scanFailed: classification = (.galleryDl, .runtimeFailure)
            }
        case let error as YtDlpError:
            switch error {
            case .unavailable, .mergerUnavailable: classification = (.ytDlp, .missingDependency)
            case .malformedMetadata: classification = (.ytDlp, .malformedResponse)
            case .inspectionFailed, .downloadFailed, .outputMissing: classification = (.ytDlp, .runtimeFailure)
            }
        case let error as DirectMediaDownloaderError:
            switch error {
            case .unavailable: classification = (.directMedia, .missingDependency)
            case .missingDirectURL: classification = (.directMedia, .missingMediaURL)
            case .httpStatus(let status):
                let kind: IssueKind
                switch status {
                case 401, 403: kind = .accessDenied
                case 404, 410: kind = .httpUnavailable
                case 429: kind = .rateLimited
                case 500...599: kind = .httpServer
                default: kind = .httpOther
                }
                classification = (.directMedia, kind)
            case .downloadFailed: classification = (.directMedia, .runtimeFailure)
            }
        case let error as PrivateAdapterError:
            switch error {
            case .invalidID, .alreadyExists, .notFound, .invalidManifest, .unsafeExecutablePath,
                 .executableUnavailable, .collectionNotDeclared: classification = (.privateAdapter, .configuration)
            case .unsupportedProtocol: classification = (.privateAdapter, .protocolMismatch)
            case .malformedResponse: classification = (.privateAdapter, .malformedResponse)
            case .runtimeFailed: classification = (.privateAdapter, .runtimeFailure)
            }
        case ArchiveStoreError.unsupportedSchema: classification = (.archive, .configuration)
        case is ArchiveStoreError: classification = (.archive, .archiveFailure)
        case let error as ProcessRunnerError:
            switch error {
            case .launchFailed: classification = (.process, .configuration)
            case .timedOut: classification = (.process, .timeout)
            case .outputLimitExceeded: classification = (.process, .outputLimit)
            }
        default:
            let value = error as NSError
            let permission = (value.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(value.code))
                || (value.domain == NSCocoaErrorDomain && [CocoaError.fileReadNoPermission.rawValue, CocoaError.fileWriteNoPermission.rawValue].contains(value.code))
            classification = (.core, permission ? .permission : .unknownFailure)
        }
        return Self(scope: scope, stage: stage, component: classification.0, kind: classification.1)
    }
}

public struct ImprovementIssue: Codable, Sendable {
    public let id: String
    public let scope: IssueScope
    public let stage: IssueStage
    public let component: IssueComponent
    public let kind: IssueKind
    public let disposition: IssueDisposition
    public let firstSeen: Date
    public var lastSeen: Date
    public var occurrences: Int
    public var affectedRuns: Int
    public var revision: UUID
    public var reviewed: Bool
}

public struct IssueReport: Codable, Sendable {
    public let issues: [ImprovementIssue]
    public let operations: [OperationObservation]
}

/// Counts of extractor function calls, not of macOS dialogs. Keychain duration
/// is included in cookie-load duration; do not sum the two.
public struct BrowserAuthSample: Codable, Sendable {
    public var cookieLoads: Int
    public var cookieLoadSeconds: Double
    public var keychainRequests: Int?
    public var keychainSeconds: Double?
    public var securityCommands: Int? = nil
    public var securityCommandFailures: Int? = nil

    var isValid: Bool {
        cookieLoads >= 0 && cookieLoadSeconds.isFinite && cookieLoadSeconds >= 0
            && (keychainRequests.map { $0 >= 0 } ?? true)
            && (keychainSeconds.map { $0.isFinite && $0 >= 0 } ?? true)
            && (securityCommands.map { $0 >= 0 } ?? true)
            && (securityCommandFailures.map { $0 >= 0 && $0 <= (securityCommands ?? 0) } ?? true)
    }

    mutating func merge(_ sample: Self) {
        cookieLoads += sample.cookieLoads
        cookieLoadSeconds += sample.cookieLoadSeconds
        if let a = keychainRequests, let b = sample.keychainRequests { keychainRequests = a + b }
        else { keychainRequests = nil }
        if let a = keychainSeconds, let b = sample.keychainSeconds { keychainSeconds = a + b }
        else { keychainSeconds = nil }
        if let a = securityCommands, let b = sample.securityCommands { securityCommands = a + b }
        else { securityCommands = nil }
        if let a = securityCommandFailures, let b = sample.securityCommandFailures { securityCommandFailures = a + b }
        else { securityCommandFailures = nil }
    }
}

public struct BrowserAuthObservation: Codable, Sendable {
    public var observedRuns: Int
    public var total: BrowserAuthSample
    public var last: BrowserAuthSample
}

public enum BridgePhase: String, Codable, Sendable {
    case setup, cookieLoad, identity, approval, request, response, extract
}
public enum BridgeFailure: String, Codable, Sendable {
    case keyError = "KeyError", typeError = "TypeError", attributeError = "AttributeError"
    case valueError = "ValueError", indexError = "IndexError", runtimeError = "RuntimeError"
    case importError = "ImportError", moduleNotFoundError = "ModuleNotFoundError"
    case authRequired = "AuthRequired", authorizationError = "AuthorizationError"
    case authenticationError = "AuthenticationError", challengeError = "ChallengeError"
    case extractionError = "ExtractionError", terminateExtraction = "TerminateExtraction"
    case restartExtraction = "RestartExtraction", cookieConflictError = "CookieConflictError"
    case abortExtraction = "AbortExtraction", httpError = "HttpError", connectionError = "ConnectionError"
    case timeout = "Timeout", readTimeout = "ReadTimeout", stopExtraction = "StopExtraction"
    case notFoundError = "NotFoundError", osError = "OSError", other
}
struct BridgeBoundarySample: Codable, Sendable {
    let phase: BridgePhase
    let failure: BridgeFailure?
}
public struct BridgeBoundaryObservation: Codable, Sendable {
    public let phase: BridgePhase
    public let failure: BridgeFailure?
    public let exitCode: Int32
    public var observedAt: Date = Date()
}

public struct OperationObservation: Codable, Sendable {
    public let scope: IssueScope
    public let stage: IssueStage
    public var lastSeen: Date
    public var completedRuns: Int
    public var failedRuns: Int
    public var interruptedRuns: Int
    public var totalCompletedSeconds: Double
    public var browserAuth: BrowserAuthObservation? = nil
    public var lastBridge: BridgeBoundaryObservation? = nil
    public var lastFailedBridge: BridgeBoundaryObservation? = nil
}

private struct JournalContents: Codable {
    var version = 1
    var issues: [ImprovementIssue] = []
    var operations: [OperationObservation] = []
}

public enum IssueJournalError: Error, LocalizedError {
    case inaccessible, unsupportedFormat, notFound, staleRevision

    public var errorDescription: String? {
        switch self {
        case .inaccessible: "ClipBox's local diagnostic journal could not be accessed."
        case .unsupportedFormat: "ClipBox's local diagnostic journal is unreadable or uses an unsupported format."
        case .notFound: "No retained issue has that ID."
        case .staleRevision: "The issue changed since it was read. Review its newest evidence before acknowledging it."
        }
    }
}

private final class IssueRun: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [IssueKey: Int] = [:]
    private var interrupted = false
    private var ignored = false
    private var auth: BrowserAuthSample?
    private var lastBridge: BridgeBoundaryObservation?
    private var lastFailedBridge: BridgeBoundaryObservation?
    func add(_ key: IssueKey) { lock.withLock { counts[key, default: 0] += 1 } }
    func stop() { lock.withLock { interrupted = true } }
    func ignore() { lock.withLock { ignored = true } }
    func addAuth(_ sample: BrowserAuthSample) {
        lock.withLock {
            if auth == nil { auth = sample } else { auth?.merge(sample) }
        }
    }
    func addBridge(_ sample: BridgeBoundaryObservation) {
        lock.withLock {
            lastBridge = sample
            if sample.exitCode != 0 || sample.failure != nil { lastFailedBridge = sample }
        }
    }
    func snapshot() -> ([IssueKey: Int], Bool, Bool, BrowserAuthSample?, BridgeBoundaryObservation?, BridgeBoundaryObservation?) {
        lock.withLock { (counts, interrupted, ignored, auth, lastBridge, lastFailedBridge) }
    }
}

/// Local, bounded aggregate evidence. No raw logs, media identifiers, paths or
/// subprocess messages. A run is the outermost observed core operation; nested
/// services share its collector, so one partial sync can report many failures
/// without storing a row or performing a disk write for every item.
public struct IssueJournal: Sendable {
    public let directory: URL
    static let retention: TimeInterval = 30 * 24 * 60 * 60
    static let maximumIssues = 128
    static let maximumBytes = 256 * 1024
    @TaskLocal private static var active: IssueRun?

    public init(directory: URL = ClipBoxPaths.archiveDatabaseURL.deletingLastPathComponent().appendingPathComponent("diagnostics", isDirectory: true)) {
        self.directory = directory
    }

    init(archive: ArchiveStore) {
        self.init(directory: archive.databaseURL.deletingLastPathComponent().appendingPathComponent("diagnostics", isDirectory: true))
    }

    static func record(_ error: Error, scope: IssueScope, stage: IssueStage) {
        if let key = IssueKey.classify(error, scope: scope, stage: stage) { active?.add(key) }
    }

    static func record(scope: IssueScope, stage: IssueStage, component: IssueComponent, kind: IssueKind) {
        active?.add(IssueKey(scope: scope, stage: stage, component: component, kind: kind))
    }

    static func recordAuth(_ sample: BrowserAuthSample?) {
        if let sample { active?.addAuth(sample) }
    }

    static func recordBridge(_ sample: BridgeBoundaryObservation?) {
        if let sample { active?.addBridge(sample) }
    }

    static func interrupt() { active?.stop() }
    static func ignore() { active?.ignore() }

    nonisolated(nonsending) static func observe<T: Sendable>(
        journal: Self, scope: IssueScope, stage: IssueStage,
        authLoadBudget: Int? = nil,
        _ operation: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        if active != nil { return try await operation() }
        let run = IssueRun()
        let start = ContinuousClock.now
        return try await $active.withValue(run, operation: {
            defer {
                let duration = start.duration(to: .now).components
                let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                var (counts, interrupted, ignored, auth, bridge, failedBridge) = run.snapshot()
                // Only explicit one-load boundaries have a budget; a multi-page
                // sync or media refresh may legitimately load multiple times.
                if let budget = authLoadBudget, let auth, auth.cookieLoads > budget {
                    counts[IssueKey(scope: scope, stage: stage, component: .session,
                                    kind: .redundantAuthentication), default: 0] += auth.cookieLoads - budget
                }
                // Diagnosis is auxiliary: a storage problem must not change the
                // download outcome or cause a repeat of a completed side effect.
                if !ignored || !counts.isEmpty {
                    try? journal.persist(scope: scope, stage: stage, counts: counts, interrupted: interrupted, seconds: seconds, auth: auth, bridge: bridge, failedBridge: failedBridge)
                }
            }
            do {
                return try await operation()
            } catch {
                if let key = IssueKey.classify(error, scope: scope, stage: stage) { run.add(key) }
                else { run.stop() }
                throw error
            }
        })
    }

    public func report(now: Date = Date()) throws -> IssueReport {
        try access(now: now) { state in
            IssueReport(issues: Self.sorted(state.issues), operations: state.operations.sorted {
                ($0.scope.rawValue, $0.stage.rawValue) < ($1.scope.rawValue, $1.stage.rawValue)
            })
        }
    }

    public func next(now: Date = Date()) throws -> ImprovementIssue? {
        try report(now: now).issues.first { !$0.reviewed && $0.disposition == .investigate }
    }

    public func acknowledge(id: String, revision: UUID, now: Date = Date()) throws -> ImprovementIssue {
        try access(now: now) { state in
            guard let index = state.issues.firstIndex(where: { $0.id == id }) else { throw IssueJournalError.notFound }
            guard state.issues[index].revision == revision else { throw IssueJournalError.staleRevision }
            state.issues[index].reviewed = true
            return state.issues[index]
        }
    }

    // Internal for deterministic tests, including timestamps and cross-instance
    // updates. Counts are bounded by finite keys; the journal is not an event log.
    func persist(scope: IssueScope, stage: IssueStage, counts: [IssueKey: Int],
                 interrupted: Bool, seconds: Double, now: Date = Date(), auth: BrowserAuthSample? = nil,
                 bridge: BridgeBoundaryObservation? = nil, failedBridge: BridgeBoundaryObservation? = nil) throws {
        try access(now: now) { state in
            for (key, count) in counts where count > 0 {
                if let i = state.issues.firstIndex(where: { $0.id == key.id }) {
                    state.issues[i].lastSeen = now
                    state.issues[i].occurrences += count
                    state.issues[i].affectedRuns += 1
                    state.issues[i].revision = UUID()
                    state.issues[i].reviewed = false
                } else {
                    state.issues.append(ImprovementIssue(id: key.id, scope: key.scope, stage: key.stage,
                        component: key.component, kind: key.kind, disposition: key.kind.disposition,
                        firstSeen: now, lastSeen: now, occurrences: count, affectedRuns: 1,
                        revision: UUID(), reviewed: false))
                }
            }
            if state.issues.count > Self.maximumIssues {
                // Retain newest evidence; avoid indefinite growth.
                state.issues = Array(state.issues.sorted { $0.lastSeen > $1.lastSeen }.prefix(Self.maximumIssues))
            }
            let index: Int
            if let existing = state.operations.firstIndex(where: { $0.scope == scope && $0.stage == stage }) {
                index = existing
            } else {
                index = state.operations.count
                state.operations.append(OperationObservation(scope: scope, stage: stage, lastSeen: now,
                    completedRuns: 0, failedRuns: 0, interruptedRuns: 0, totalCompletedSeconds: 0))
            }
            state.operations[index].lastSeen = now
            if let bridge { state.operations[index].lastBridge = bridge }
            if let failedBridge { state.operations[index].lastFailedBridge = failedBridge }
            if let auth {
                if var observation = state.operations[index].browserAuth {
                    observation.observedRuns += 1
                    observation.total.merge(auth)
                    observation.last = auth
                    state.operations[index].browserAuth = observation
                } else {
                    state.operations[index].browserAuth = BrowserAuthObservation(observedRuns: 1, total: auth, last: auth)
                }
            }
            if counts.keys.contains(where: { !$0.kind.advisory }) {
                state.operations[index].failedRuns += 1
            } else if interrupted {
                state.operations[index].interruptedRuns += 1
            } else {
                state.operations[index].completedRuns += 1
                state.operations[index].totalCompletedSeconds += seconds
            }
        }
    }

    private static func sorted(_ issues: [ImprovementIssue]) -> [ImprovementIssue] {
        issues.sorted {
            if $0.reviewed != $1.reviewed { return !$0.reviewed }
            if ($0.disposition == .investigate) != ($1.disposition == .investigate) { return $0.disposition == .investigate }
            if $0.affectedRuns != $1.affectedRuns { return $0.affectedRuns > $1.affectedRuns }
            if $0.lastSeen != $1.lastSeen { return $0.lastSeen > $1.lastSeen }
            return $0.id < $1.id
        }
    }

    private func access<T>(now: Date, _ body: (inout JournalContents) throws -> T) throws -> T {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("issues.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw IssueJournalError.inaccessible }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw IssueJournalError.inaccessible }
        defer { _ = flock(fd, LOCK_UN) }
        let url = directory.appendingPathComponent("issues.json")
        var state = JournalContents()
        let previous: Data?
        if manager.fileExists(atPath: url.path) {
            let attrs = try manager.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.intValue ?? Int.max <= Self.maximumBytes else {
                throw IssueJournalError.unsupportedFormat
            }
            let data = try Data(contentsOf: url)
            guard let decoded = try? JSONDecoder().decode(JournalContents.self, from: data), decoded.version == 1 else {
                throw IssueJournalError.unsupportedFormat
            }
            state = decoded
            previous = data
        } else { previous = nil }
        let cutoff = now.addingTimeInterval(-Self.retention)
        state.issues.removeAll { $0.lastSeen < cutoff }
        state.operations.removeAll { $0.lastSeen < cutoff }
        let result = try body(&state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        guard data.count <= Self.maximumBytes else { throw IssueJournalError.unsupportedFormat }
        if data != previous, previous != nil || !state.issues.isEmpty || !state.operations.isEmpty {
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return result
    }
}
