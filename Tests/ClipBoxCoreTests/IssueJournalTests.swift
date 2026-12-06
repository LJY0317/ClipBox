import Foundation
import XCTest
@testable import ClipBoxCore

final class IssueJournalTests: XCTestCase {
    private func journal() throws -> IssueJournal {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ClipBoxIssues-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return IssueJournal(directory: directory)
    }

    func testAggregateReviewRecurrenceAndExpiry() throws {
        let journal = try journal()
        let secondInstance = IssueJournal(directory: journal.directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let key = try XCTUnwrap(IssueKey.classify(YtDlpError.malformedMetadata("secret.example.invalid?token=synthetic"),
            scope: .privateAdapter, stage: .scan))
        let external = try XCTUnwrap(IssueKey.classify(GalleryDlError.rateLimited(42), scope: .twitter, stage: .scan))
        try journal.persist(scope: .privateAdapter, stage: .sync, counts: [key: 3], interrupted: false, seconds: 4, now: start)
        try secondInstance.persist(scope: .privateAdapter, stage: .sync, counts: [key: 2], interrupted: false, seconds: 5, now: start.addingTimeInterval(1))
        try journal.persist(scope: .twitter, stage: .scan, counts: [external: 20], interrupted: false, seconds: 1, now: start.addingTimeInterval(2))
        let now = start.addingTimeInterval(3)
        let issue = try XCTUnwrap(journal.next(now: now))
        XCTAssertEqual(issue.occurrences, 5)
        XCTAssertEqual(issue.affectedRuns, 2)
        XCTAssertEqual(issue.disposition, .investigate)
        XCTAssertFalse(issue.reviewed)
        let report = try journal.report(now: now)
        XCTAssertEqual(report.issues.count, 2)
        XCTAssertEqual(report.operations.first { $0.scope == .privateAdapter }?.failedRuns, 2)
        XCTAssertEqual(try journal.acknowledge(id: issue.id, revision: issue.revision, now: now).reviewed, true)
        XCTAssertNil(try journal.next(now: now))
        try journal.persist(scope: .privateAdapter, stage: .sync, counts: [key: 1], interrupted: false, seconds: 1, now: now)
        let recurrent = try XCTUnwrap(journal.next(now: now))
        XCTAssertEqual(recurrent.occurrences, 6)
        XCTAssertFalse(recurrent.reviewed)
        XCTAssertNotEqual(recurrent.revision, issue.revision)
        XCTAssertThrowsError(try journal.acknowledge(id: issue.id, revision: issue.revision, now: now))
        let raw = try String(contentsOf: journal.directory.appendingPathComponent("issues.json"), encoding: .utf8)
        XCTAssertFalse(raw.contains("secret.example.invalid"))
        XCTAssertFalse(raw.contains("synthetic"))
        let expired = try journal.report(now: now.addingTimeInterval(IssueJournal.retention + 1))
        XCTAssertTrue(expired.issues.isEmpty)
        XCTAssertTrue(expired.operations.isEmpty)
    }

    func testBoundedRetentionAndConcurrentInstances() async throws {
        let journal = try journal()
        let scope: IssueScope = .generic
        let key = try XCTUnwrap(IssueKey.classify(YtDlpError.downloadFailed("raw value"), scope: scope, stage: .download))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try IssueJournal(directory: journal.directory).persist(scope: scope, stage: .download,
                        counts: [key: 2], interrupted: false, seconds: 1)
                }
            }
            try await group.waitForAll()
        }
        let report = try journal.report()
        XCTAssertEqual(report.issues.first?.occurrences, 24)
        XCTAssertEqual(report.issues.first?.affectedRuns, 12)
        XCTAssertEqual(report.operations.first?.failedRuns, 12)
    }

    func testObservationDoesNotChangeBusinessOutcomeWhenStorageFails() async throws {
        let journal = try journal()
        try Data("not a journal".utf8).write(to: journal.directory.appendingPathComponent("issues.json"))
        let result = await IssueJournal.observe(journal: journal, scope: .generic, stage: .download) { 42 }
        XCTAssertEqual(result, 42)
        XCTAssertThrowsError(try journal.report())
        do {
            let _: Int = try await IssueJournal.observe(journal: journal, scope: .generic, stage: .download) {
                throw YtDlpError.downloadFailed("original error")
            }
            XCTFail("Expected original failure")
        } catch let error as YtDlpError {
            guard case .downloadFailed("original error") = error else { return XCTFail("Unexpected error") }
        }
        XCTAssertEqual(try String(contentsOf: journal.directory.appendingPathComponent("issues.json"), encoding: .utf8), "not a journal")
    }

    func testExcessAuthInKnownOneLoadBoundaryIsAdvisoryNotFailedRun() async throws {
        let journal = try journal()
        let result = await IssueJournal.observe(journal: journal, scope: .twitter, stage: .scan, authLoadBudget: 1) {
            IssueJournal.recordAuth(BrowserAuthSample(cookieLoads: 2, cookieLoadSeconds: 1,
                keychainRequests: 2, keychainSeconds: 0.5))
            return 42
        }
        XCTAssertEqual(result, 42)
        let report = try journal.report()
        XCTAssertEqual(report.operations.first?.completedRuns, 1)
        XCTAssertEqual(report.operations.first?.failedRuns, 0)
        XCTAssertEqual(try journal.next()?.kind, .redundantAuthentication)
        XCTAssertEqual(try journal.next()?.occurrences, 1)
    }

    func testScopeAndExpectedLifecycleOutcomes() {
        XCTAssertEqual(IssueScope.site("custom:synthetic-private"), .privateAdapter)
        XCTAssertEqual(IssueScope.site("secret.example.invalid"), .generic)
        XCTAssertNil(IssueKey.classify(CancellationError(), scope: .generic, stage: .download))
        XCTAssertNil(IssueKey.classify(XWorkCoordinatorError.cooldown(until: Date(), reason: "private"), scope: .twitter, stage: .scan))
        XCTAssertEqual(IssueKey.classify(GalleryDlError.authenticationRequired(.chrome), scope: .twitter, stage: .session)?.kind.disposition, .userAction)
    }
}
