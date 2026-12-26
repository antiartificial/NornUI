import Foundation
import XCTest
@testable import NornUI

final class LaunchQualificationTests: XCTestCase {
    func testCancelledReviewIsClosedWithoutRecoveryAttention() throws {
        let receipt: NornLaunchReviewReceipt = try decodeFixture("""
        {
          "reviewId":"review-cancelled",
          "digest":"sha256:cancelled",
          "status":"cancelled",
          "requester":"operator-1",
          "updatedAt":"2026-12-24T18:30:00Z"
        }
        """)
        let summary = launchSummary(status: receipt.status.rawValue)

        XCTAssertEqual(receipt.status, .cancelled)
        XCTAssertTrue(NornLaunchReviewAction.cancel.isRequesterAction)
        XCTAssertNil(LaunchAttention(review: summary))
    }

    func testInterruptedRehearsalSurfacesRecoveryWithoutFabricatingEvidence() throws {
        let rehearsal: NornLaunchRehearsal = try decodeFixture(rehearsalJSON(
            mode: "interrupted",
            status: "interrupted",
            activeRevision: "",
            observations: []
        ))
        let attention = try XCTUnwrap(LaunchAttention(review: launchSummary(rehearsal: rehearsal)))
        let diagnostic = diagnosticFields(for: rehearsal)

        XCTAssertEqual(attention, .interrupted)
        XCTAssertFalse(attention.nextAction.isEmpty)
        XCTAssertEqual(diagnostic["status"], rehearsal.status.rawValue)
        XCTAssertEqual(diagnostic["mode"], rehearsal.mode.rawValue)
        XCTAssertEqual(diagnostic["observed_active_revision"], "not-observed")
        XCTAssertEqual(diagnostic["live_health"], "not-observed")
        XCTAssertEqual(diagnostic["checkpoint_scope"], "local-simulation")
    }

    func testFailedCanaryRollbackPreservesRestoredRevisionEvidence() throws {
        let previousRevision = String(repeating: "b", count: 40)
        let rehearsal: NornLaunchRehearsal = try decodeFixture(rehearsalJSON(
            mode: "failed-canary",
            status: "rolled-back",
            activeRevision: previousRevision,
            observations: [
                observation(name: "route ready", signal: "route", result: "pass"),
                observation(name: "canary failed", signal: "canary", result: "fail"),
            ]
        ))
        let diagnostic = diagnosticFields(for: rehearsal)

        XCTAssertEqual(LaunchAttention(review: launchSummary(rehearsal: rehearsal)), .rolledBack)
        XCTAssertEqual(rehearsal.observations.map(\.result), [.pass, .fail])
        XCTAssertEqual(diagnostic["requested_revision"], rehearsal.revision)
        XCTAssertEqual(diagnostic["observed_active_revision"], previousRevision)
        XCTAssertEqual(diagnostic["status"], NornLaunchRehearsal.Status.rolledBack.rawValue)
        XCTAssertEqual(diagnostic["mode"], NornLaunchRehearsal.Mode.failedCanary.rawValue)
    }

    func testHealthyRetryClearsAttentionWhileKeepingLiveHealthUnobserved() throws {
        let revision = String(repeating: "a", count: 40)
        let rehearsal: NornLaunchRehearsal = try decodeFixture(rehearsalJSON(
            mode: "healthy",
            status: "verified",
            activeRevision: revision,
            observations: [
                observation(name: "route ready", signal: "route", result: "pass"),
                observation(name: "canary healthy", signal: "canary", result: "pass"),
            ]
        ))
        let diagnostic = diagnosticFields(for: rehearsal)
        let retryAction = CreateAppSheet.rehearsalNextAction(
            mode: rehearsal.mode,
            status: rehearsal.status,
            hasCheckpoints: !rehearsal.observations.isEmpty
        )

        XCTAssertNil(LaunchAttention(review: launchSummary(rehearsal: rehearsal)))
        XCTAssertEqual(rehearsal.observations.map(\.result), [.pass, .pass])
        XCTAssertFalse(retryAction.isEmpty)
        XCTAssertEqual(diagnostic["status"], NornLaunchRehearsal.Status.verified.rawValue)
        XCTAssertEqual(diagnostic["observed_active_revision"], revision)
        XCTAssertEqual(diagnostic["live_health"], "not-observed")
    }

    func testMissingReceiptAndUnknownVerificationRemainExplicit() throws {
        let missing = NornLaunchReviewStatusLookup.missing
        let review: NornLaunchReview = try decodeFixture("""
        {
          "id":"review-unknown",
          "digest":"sha256:unknown",
          "scenario":{
            "version":"norn.launch/v1",
            "discovery":{"workloads":[]},
            "plan":{"intent":{"name":"orders","source":"acme/orders","environment":"local","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workloads":[]},"specYaml":"name: orders\\n"},
            "readiness":{"status":"ready","findings":[]},
            "verification":{"status":"unknown","findings":[]}
          },
          "candidates":[]
        }
        """)

        XCTAssertNil(missing.receipt)
        XCTAssertTrue(review.isReady)
        XCTAssertEqual(review.scenario.verification.status, "unknown")
        XCTAssertEqual(LaunchAttention(review: launchSummary(status: "unavailable")), .unavailable)
    }

    private func launchSummary(
        status: String = "rehearsed",
        rehearsal: NornLaunchRehearsal? = nil
    ) -> NornLaunchSummary {
        NornLaunchSummary(
            reviewId: rehearsal?.reviewId ?? "review-1",
            app: "orders",
            environment: "local",
            revision: rehearsal?.revision ?? String(repeating: "a", count: 40),
            status: status,
            requester: "operator-1",
            updatedAt: rehearsal?.updatedAt,
            operationId: rehearsal?.operationId,
            rehearsalStatus: rehearsal?.status.rawValue,
            activeRevision: rehearsal?.activeRevision,
            observedAt: rehearsal?.updatedAt
        )
    }

    private func diagnosticFields(for rehearsal: NornLaunchRehearsal) -> [String: String] {
        let diagnostic = CreateAppSheet.safeDiagnostic(
            reviewID: rehearsal.reviewId,
            operationID: rehearsal.operationId,
            requestedRevision: rehearsal.revision,
            activeRevision: rehearsal.activeRevision,
            mode: rehearsal.mode,
            status: rehearsal.status,
            recordedAt: rehearsal.updatedAt
        )
        return diagnostic.split(separator: "\n").dropFirst().reduce(into: [:]) { fields, line in
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return }
            fields[String(pair[0])] = String(pair[1])
        }
    }

    private func rehearsalJSON(
        mode: String,
        status: String,
        activeRevision: String,
        observations: [String]
    ) -> String {
        """
        {
          "reviewId":"review-1",
          "operationId":"operation-1",
          "revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          "mode":"\(mode)",
          "status":"\(status)",
          "activeRevision":"\(activeRevision)",
          "observations":[\(observations.joined(separator: ","))],
          "verification":{"status":"\(status == "verified" ? "verified" : "failed")","findings":[]},
          "events":[],
          "updatedAt":"2026-12-24T18:30:03Z"
        }
        """
    }

    private func observation(name: String, signal: String, result: String) -> String {
        """
        {"name":"\(name)","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","signal":"\(signal)","result":"\(result)","observedAt":"2026-12-24T18:30:02Z"}
        """
    }

    private func decodeFixture<Value: Decodable>(_ json: String) throws -> Value {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NornLaunchQualificationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let fixture = directory.appendingPathComponent("fixture.json")
        try Data(json.utf8).write(to: fixture, options: .atomic)
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: fixture))
    }
}
