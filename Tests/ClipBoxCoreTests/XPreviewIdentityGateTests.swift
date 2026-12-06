import Foundation
import XCTest
@testable import ClipBoxCore

final class XPreviewIdentityGateTests: XCTestCase {
    func testApprovalKeepsOwnerLeaseAndDeniesMismatchedAccount() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ClipBoxGate-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let session = BrowserSession(browser: .chrome)
        let proof = #"{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"ExampleUser","serverVerified":true}"#
        let wrong = XPreviewIdentityGate(session: session, accountName: "DifferentUser", directory: temp)
        XCTAssertEqual(String(decoding: wrong.reply(proof), as: UTF8.self), "stop\n")
        XCTAssertThrowsError(try wrong.requireApproval())
        let gate = XPreviewIdentityGate(session: session, accountName: "ExampleUser", directory: temp)
        XCTAssertEqual(String(decoding: gate.reply(proof), as: UTF8.self), "proceed\n")
        try gate.requireApproval()
        XCTAssertEqual(gate.ownerID, "424242")
        XCTAssertThrowsError(try XWorkCoordinator.acquire(scope: XWorkScope(ownerID: "424242", session: session), directory: temp))
        withExtendedLifetime(gate) {}
    }

    func testDeniedOrMissingProofCannotAuthorize() throws {
        let session = BrowserSession(browser: .chrome)
        let gate = XPreviewIdentityGate(session: session, accountName: nil, directory: nil)
        XCTAssertThrowsError(try gate.requireApproval())
        XCTAssertEqual(String(decoding: gate.reply("not JSON"), as: UTF8.self), "stop\n")
        XCTAssertThrowsError(try gate.requireApproval())
    }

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
