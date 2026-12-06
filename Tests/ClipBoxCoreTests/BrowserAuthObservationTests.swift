import Foundation
import XCTest
@testable import ClipBoxCore

final class BrowserAuthObservationTests: XCTestCase {
    func testAuthSampleParserRejectsInvalidOrDuplicateReports() throws {
        let sample = #"CLIPBOX_AUTH {"cookieLoads":1,"cookieLoadSeconds":0.2,"keychainRequests":1,"keychainSeconds":0.1}"#
        XCTAssertEqual(GalleryBridge.authObservation(sample)?.keychainRequests, 1)
        XCTAssertNil(GalleryBridge.authObservation(sample + "\n" + sample))
        XCTAssertNil(GalleryBridge.authObservation(#"CLIPBOX_AUTH {"cookieLoads":-1,"cookieLoadSeconds":0.1}"#))
    }

    func testAuthObservationsDoNotTurnSuccessfulRunIntoFailure() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ClipBoxAuth-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let journal = IssueJournal(directory: temp)
        let sample = BrowserAuthSample(cookieLoads: 1, cookieLoadSeconds: 0.3, keychainRequests: 1, keychainSeconds: 0.2)
        try journal.persist(scope: .twitter, stage: .scan, counts: [:], interrupted: false, seconds: 1, auth: sample)
        try journal.persist(scope: .twitter, stage: .scan, counts: [:], interrupted: false, seconds: 2, auth: sample)
        let report = try journal.report()
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.operations.first?.completedRuns, 2)
        XCTAssertEqual(report.operations.first?.failedRuns, 0)
        XCTAssertEqual(report.operations.first?.browserAuth?.total.keychainRequests, 2)
        XCTAssertEqual(report.operations.first?.browserAuth?.last.cookieLoads, 1)
    }
}
