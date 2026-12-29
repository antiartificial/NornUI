import Foundation
import CryptoKit
import XCTest
@testable import NornUI

@MainActor
final class NornClientTests: XCTestCase {
    override func tearDown() {
        NornURLProtocol.reset()
        super.tearDown()
    }

    func testDraftRevisionPollReadsHistoricalAndRejectsAuthorizingEvidence() async throws {
        let raw = "{\"report\":null,\"recency\":\"never_recorded\",\"readiness\":\"not_checked\",\"authorizesPlan\":false,\"authorizesApply\":false,\"releasesFence\":false}"
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: raw) }
        let client = try await makeClient()
        let empty = try await client.fleetDraftRevisionPoll()
        XCTAssertNil(empty.report); XCTAssertEqual(empty.recency, "never_recorded")
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: raw.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":true")) }
        do { _ = try await client.fleetDraftRevisionPoll(); XCTFail("authorizing evidence accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testDraftRevisionRequestUsesActorAndExactReadback() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let draft = try JSONDecoder().decode(NornFleetTopologyDraft.self, from: JSONSerialization.data(withJSONObject: FleetTopologyDraftTests.report()))
        let successor = "21234567-89ab-4cde-8123-456789abcdef", commit = String(repeating:"c",count:40), actor = String(repeating:"a",count:64)
        let opData = try JSONSerialization.data(withJSONObject: ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":successor, "targetId":draft.targetId, "action":"change", "phase":"requested", "revision":1, "sourceCommit":commit])
        let value: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-draft-revision-request/v1", "predecessorId":operation.id, "draftId":draft.draftId,
            "successorId":successor, "targetId":draft.targetId, "sourceCommit":commit, "documentDigest":draft.resultDigest,
            "requestedBy":"operator", "requestedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        let requestData = try JSONSerialization.data(withJSONObject: value)
        let receipt = try JSONSerialization.data(withJSONObject: ["request":value,"replayed":false])
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.httpMethod == "POST" { XCTAssertEqual(request.value(forHTTPHeaderField: "X-Norn-Lifecycle-Request-Actor"), actor) }
            let data = request.url!.path.hasSuffix("revision-request") ? (request.httpMethod == "POST" ? receipt : requestData) : opData
            return Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self))
        }
        let client = try await makeClient()
        let result = try await client.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: commit, actorBinding: actor)
        XCTAssertEqual(result.documentDigest, draft.resultDigest)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        do { _ = try await client.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: String(repeating:"d",count:40), actorBinding: actor); XCTFail("changed commit accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testDraftRevisionReadsSuccessorAndRejectsMismatchedClaim() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let draft = try JSONDecoder().decode(NornFleetTopologyDraft.self, from: JSONSerialization.data(withJSONObject: FleetTopologyDraftTests.report()))
        let successor = "21234567-89ab-4cde-8123-456789abcdef", commit = String(repeating:"c",count:40)
        let successorData = try JSONSerialization.data(withJSONObject: ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":successor,
            "targetId":operation.targetId, "action":"change", "phase":"requested", "revision":1, "sourceCommit":commit])
        var report: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-draft-revision/v1", "predecessorId":operation.id,
            "draftId":draft.draftId, "successorId":successor, "targetId":draft.targetId, "sourceCommit":commit,
            "sourcePath":"environments/staging/nyc3/cluster.yaml", "documentDigest":draft.resultDigest, "reportedBy":"verifier",
            "recordedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        let reportData = try JSONSerialization.data(withJSONObject: report)
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: String(decoding: request.url!.path.hasSuffix("revision-report") ? reportData : successorData, as: UTF8.self))
        }
        let client = try await makeClient()
        let result = try await client.fleetDraftRevision(operation: operation, draft: draft, successorID: successor)
        XCTAssertEqual(result.documentDigest, draft.resultDigest)
        XCTAssertTrue(recorder.lastRequest?.url?.path.hasSuffix("/successors/" + successor + "/revision-report") == true)
        report["documentDigest"] = "sha256:" + String(repeating:"0",count:64)
        let bad = try JSONSerialization.data(withJSONObject: report)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: request.url!.path.hasSuffix("revision-report") ? bad : successorData, as: UTF8.self)) }
        do { _ = try await client.fleetDraftRevision(operation: operation, draft: draft, successorID: successor); XCTFail("mismatched digest accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testTopologyDirectoryChecksBindingAndCursor() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let cursor = FleetTopologyDraftTests.draftID
        let id = "21234567-89ab-4cde-8123-456789abcdef"
        let item: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-topology-draft-request/v1", "operationId":operation.id,
            "draftId":id, "targetId":operation.targetId, "sourceCommit":operation.sourceCommit, "change":["pool":"app", "desired":3],
            "requestedBy":"operator", "requestedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        var page: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-topology-draft-directory/v1", "operationId":operation.id, "items":[item], "nextCursor":"", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        let recorder = RequestRecorder()
        let data = try JSONSerialization.data(withJSONObject: page)
        NornURLProtocol.setHandler { request in recorder.record(request, body: NornURLProtocol.body(of: request)); return Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self)) }
        let client = try await makeClient()
        let result = try await client.fleetTopologyDirectory(operation: operation, cursor: cursor)
        XCTAssertEqual(result.items.first?.draftId, id)
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(recorder.lastRequest?.url), resolvingAgainstBaseURL: false)?.queryItems?.first?.value, cursor)
        page["authorizesApply"] = true
        let bad = try JSONSerialization.data(withJSONObject: page)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: bad, as: UTF8.self)) }
        do { _ = try await client.fleetTopologyDirectory(operation: operation, cursor: cursor); XCTFail("authorizing page accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testTopologyRequestOnlyRecognizesExactNotFoundProblem() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let client = try await makeClient()
        for (body, expected) in [
            ("{\"type\":\"https://norn.dev/problems/topology_request_not_found\",\"status\":404,\"code\":\"topology_request_not_found\"}", true),
            ("{\"type\":\"https://norn.dev/problems/topology_request_not_found\",\"status\":404,\"code\":\"topology_request_not_found\",\"code\":\"other\"}", false),
            ("{\"type\":\"https://norn.dev/problems/topology_request_not_found\",\"status\":404.5,\"code\":\"topology_request_not_found\"}", false),
            ("{\"error\":\"not found\"}", false)
        ] {
            NornURLProtocol.setHandler { request in Self.response(request, status: 404, body: body) }
            do { _ = try await client.fleetTopologyRequest(operation: operation, draftID: FleetTopologyDraftTests.draftID); XCTFail("unexpected success") }
            catch { XCTAssertEqual((error as? NornClientError) == .topologyRequestNotFound, expected) }
        }
    }

    func testTopologyRequestUsesActorAndConfirmsExactReadback() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let change = NornFleetTopologyRequestChange(pool: "app", size: nil, min: nil, desired: 3, max: nil)
        let binding = String(repeating: "a", count: 64)
        let item: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-topology-draft-request/v1", "operationId":FleetTopologyDraftTests.operationID,
            "draftId":FleetTopologyDraftTests.draftID, "targetId":NornFleetTopologyDraft.stagingTarget, "sourceCommit":String(repeating:"b",count:40),
            "change":["pool":"app", "desired":3], "requestedBy":"operator", "requestedAt":"2026-12-23T12:00:00Z",
            "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        let requestData = try JSONSerialization.data(withJSONObject: item)
        let receiptData = try JSONSerialization.data(withJSONObject: ["request": item, "replayed": false])
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.httpMethod == "POST" { XCTAssertEqual(request.value(forHTTPHeaderField: "X-Norn-Lifecycle-Request-Actor"), binding) }
            return Self.response(request, status: 200, body: String(decoding: request.httpMethod == "POST" ? receiptData : requestData, as: UTF8.self))
        }
        let client = try await makeClient()
        let result = try await client.requestFleetTopologyDraft(operation: operation, draftID: FleetTopologyDraftTests.draftID, change: change, actorBinding: binding)
        XCTAssertEqual(result.change, change)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        var bad = item; bad["change"] = ["pool":"app", "desired":4]
        let badData = try JSONSerialization.data(withJSONObject: bad)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: request.httpMethod == "POST" ? receiptData : badData, as: UTF8.self)) }
        do { _ = try await client.requestFleetTopologyDraft(operation: operation, draftID: FleetTopologyDraftTests.draftID, change: change, actorBinding: binding); XCTFail("mismatched readback accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testTopologyDiagnosticReadsExactHistoricalEvidence() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let payload: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-topology-draft-diagnostic/v1", "operationId": FleetTopologyDraftTests.operationID,
            "draftId": FleetTopologyDraftTests.draftID, "targetId": NornFleetTopologyDraft.stagingTarget, "code":"draft_unconfirmed",
            "reportedBy":"verifier", "recordedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self))
        }
        let client = try await makeClient()
        let value = try await client.fleetTopologyDiagnostic(operation: operation, draftID: FleetTopologyDraftTests.draftID)
        XCTAssertEqual(value.code, "draft_unconfirmed")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertTrue(recorder.lastRequest?.url?.path.hasSuffix("/topology-draft-requests/" + FleetTopologyDraftTests.draftID + "/diagnostic") == true)
        var bad = payload; bad["authorizesPlan"] = true
        let malformed = try JSONSerialization.data(withJSONObject: bad)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: malformed, as: UTF8.self)) }
        do { _ = try await client.fleetTopologyDiagnostic(operation: operation, draftID: FleetTopologyDraftTests.draftID); XCTFail("authorizing diagnostic accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testTopologyDraftReadsBoundHistoricalReportAndRejectsTampering() async throws {
        let operation = try FleetTopologyDraftTests.operation()
        let report = try JSONSerialization.data(withJSONObject: FleetTopologyDraftTests.report())
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: String(decoding: report, as: UTF8.self))
        }
        let client = try await makeClient()
        let value = try await client.fleetTopologyDraft(operation: operation, draftID: FleetTopologyDraftTests.draftID)
        XCTAssertTrue(value.matches(operation: operation, draft: FleetTopologyDraftTests.draftID))
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertTrue(recorder.lastRequest?.url?.path.hasSuffix("/topology-drafts/" + FleetTopologyDraftTests.draftID) == true)
        var bad = FleetTopologyDraftTests.report(); bad["authorizesApply"] = true
        let malformed = try JSONSerialization.data(withJSONObject: bad)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: malformed, as: UTF8.self)) }
        do { _ = try await client.fleetTopologyDraft(operation: operation, draftID: FleetTopologyDraftTests.draftID); XCTFail("authorizing report accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testMarkerCandidateUsesExactIdempotencyAndBoundReview() async throws {
        let recorder = RequestRecorder()
        let operation = "01234567-89ab-4cde-8123-456789abcdef"
        let candidate = "11234567-89ab-4cde-8123-456789abcdef"
        let requestJSON = FleetMarkerCandidateTests.requestJSON
        let reviewJSON = FleetMarkerCandidateTests.reviewJSON
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: request.httpMethod == "POST" ? 201 : 200,
                                 body: request.url?.path.hasSuffix("/review") == true ? reviewJSON : requestJSON)
        }
        let client = try await makeClient()
        let posted = try await client.requestFleetMarker(operation: operation, candidate: candidate)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), candidate)
        XCTAssertEqual(NornURLProtocol.body(of: try XCTUnwrap(recorder.lastRequest))?.count ?? 0, 0)
        let reopened = try await client.fleetMarkerRequest(operation: operation, candidate: candidate)
        let review = try await client.fleetMarkerReview(request: reopened)
        XCTAssertTrue(review.matches(posted))
        XCTAssertEqual(review.evidence.outputs.map(\.name), ["private"])
        do { _ = try await client.requestFleetMarker(operation: operation, candidate: operation); XCTFail("same identity accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testMarkerReviewHandoffReadsExactSelectionAndRejectsReplacementRace() async throws {
        let fixture = try FleetMarkerCandidateTests.handoffFixture()
        let review = try JSONDecoder().decode(NornFleetMarkerReview.self, from: Data(FleetMarkerCandidateTests.reviewJSON.utf8))
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            let path = request.url?.path ?? ""
            let data = path.hasSuffix("/approval-challenge") ? fixture.challenge : path.hasSuffix("/review-selection") ? fixture.selection : fixture.observation
            return Self.response(request, status: request.httpMethod == "POST" ? 201 : 200, body: String(decoding: data, as: UTF8.self))
        }
        let client = try await makeClient()
        let challenge = try await client.fleetMarkerChallenge(review: review, create: true)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        let selection = try await client.selectFleetMarkerReview(challenge: challenge, run: 42, replaces: 0)
        let body = try XCTUnwrap(NornURLProtocol.body(of: try XCTUnwrap(recorder.lastRequest)))
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Int])
        XCTAssertEqual(values, ["reviewRunId":42,"replacesReviewRunId":0])
        let observation = try await client.fleetMarkerApproval(challenge: challenge, selection: selection)
        XCTAssertEqual(observation.evidence.reviewerId, 9)
        XCTAssertFalse(observation.authorizesApply); XCTAssertFalse(observation.releasesFence)
        var changed = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.selection) as? [String: Any])
        changed["reviewRunId"] = 43; changed["replacesReviewRunId"] = 42
        let changedData = try JSONSerialization.data(withJSONObject: changed)
        NornURLProtocol.setHandler { request in
            let data = request.url?.path.hasSuffix("/review-selection") == true ? changedData : fixture.observation
            return Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self))
        }
        do { _ = try await client.fleetMarkerApproval(challenge: challenge, selection: selection); XCTFail("changed review selection accepted") }
        catch { XCTAssertEqual(error as? NornClientError, .invalidResponse) }
    }

    func testTLSFailureExplainsHTTPPortMismatchWithoutRetryingInsecurely() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            throw URLError(.secureConnectionFailed)
        }
        let client = try await makeClient()
        do {
            _ = try await client.capabilities()
            XCTFail("Expected TLS failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("HTTP-only API port"))
            XCTAssertEqual(recorder.lastRequest?.url?.scheme, "https")
        }
    }

    func testUntrustedCertificateExplainsHostnameAndTrust() async throws {
        NornURLProtocol.setHandler { _ in throw URLError(.serverCertificateUntrusted) }
        let client = try await makeClient()
        do {
            _ = try await client.capabilities()
            XCTFail("Expected certificate failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("hostname covered by its certificate"))
        }
    }

    func testServiceManifestFallsBackToAuthenticatedLegacyRouteOnlyAfterVersioned404() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            switch request.url?.path {
            case "/api/v1/services/manifest":
                return Self.response(request, status: 404, body: "{\"error\":\"not found\"}")
            case "/api/services/manifest":
                return Self.response(request, status: 200, body: Self.serviceManifestJSON)
            default:
                throw URLError(.badURL)
            }
        }

        let client = try await makeClient()
        let manifest = try await client.serviceManifest()

        XCTAssertEqual(manifest.version, 1)
        XCTAssertEqual(manifest.services.map(\.name), ["norn-ha-toy-web"])
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/services/manifest")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testServiceManifestDoesNotFallBackAfterVersionedServerFailure() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 500, body: "{\"error\":\"manifest backend unavailable\"}")
        }

        let client = try await makeClient()
        do {
            _ = try await client.serviceManifest()
            XCTFail("Expected the versioned manifest server failure")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .http(status: 500, message: "manifest backend unavailable", requestID: nil))
        }
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/services/manifest")
    }

    func testServiceManifestDoesNotFallBackAfterVersionedAuthenticationFailure() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 401, body: "{\"error\":\"token rejected\"}")
        }

        let client = try await makeClient()
        do {
            _ = try await client.serviceManifest()
            XCTFail("Expected the versioned manifest authentication failure")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .http(status: 401, message: "token rejected", requestID: nil))
        }
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/services/manifest")
    }

    func testHostHistoryUsesBoundedAuthenticatedRangeAndDecodesRetainedSamples() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.host-metrics-history/v1","source":"nomad-prometheus","start":"2026-09-10T12:00:00Z","end":"2026-09-10T13:00:00Z","stepSeconds":15,"retentionSeconds":2592000,"host":[{"observedAt":"2026-09-10T12:00:00Z","cpuPercent":14.5,"memoryUsedBytes":100,"memoryTotalBytes":200}],"services":[]}
            """)
        }
        let client = try await makeClient()
        let start = try Date("2026-09-10T12:00:00Z", strategy: .iso8601)
        let page = try await client.hostMetricsHistory(range: .init(start: start, end: start.addingTimeInterval(3600), step: 15, includesServices: false))
        XCTAssertEqual(page.host.count, 1)
        XCTAssertEqual(page.host.first?.cpuPercent, 14.5)
        XCTAssertEqual(page.host.first?.memoryPercent, 50)
        let request = try XCTUnwrap(recorder.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/v1/host/metrics/history")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "step" }?.value, "15")
        XCTAssertEqual(items.first { $0.name == "includeServices" }?.value, "false")
        XCTAssertEqual(items.first { $0.name == "start" }?.value, "2026-09-10T12:00:00Z")
    }

    func testScaleAppPostsGroupAndAllowsSuspensionAtZero() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: "{\"status\":\"scaled\"}")
        }
        let client = try await makeClient()
        for count in [0, 3] {
            try await client.scaleApp(app: "offer-intake", process: "web", count: count)
            XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/apps/offer-intake/scale")
            XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
            XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
            let body = try XCTUnwrap(recorder.lastBody)
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(payload["group"] as? String, "web")
            XCTAssertEqual(payload["count"] as? Int, count)
            XCTAssertEqual(Set(payload.keys), ["group", "count"])
        }
    }

    func testScaleAppPropagatesSchedulerRejection() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 500, body: "{\"error\":\"group not found\"}")
        }
        let client = try await makeClient()
        do {
            try await client.scaleApp(app: "offer-intake", process: "web", count: 2)
            XCTFail("expected scheduler rejection")
        } catch let error as NornClientError {
            guard case .http(let status, _, _) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertEqual(status, 500)
        }
    }

    func testScaleAppRejectsInvalidInputBeforeSendingRequest() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: "{}")
        }
        let client = try await makeClient()
        for (app, process, count) in [("offer-intake", "web", -1), (" ", "web", 1), ("offer-intake", " ", 1)] {
            do {
                try await client.scaleApp(app: app, process: process, count: count)
                XCTFail("expected invalid input rejection")
            } catch let error as NornClientError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
        XCTAssertNil(recorder.lastRequest)
    }

    func testCapabilitiesUsesBearerHeaderAndV1Route() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(
                request,
                status: 200,
                body: """
                {"protocolVersion":1,"serverVersion":"v2.16.2-control","features":["event-cursor-replay","principal-scope-discovery-v1"],"auth":{"scopes":["api:read","api:write"],"websocketBearerHeader":true,"websocketQueryToken":false,"principal":{"authenticated":true,"subject":"operator","scopes":["api:read","api:write"]}},"endpoints":{"events":"/api/v1/events"}}
                """
            )
        }

        let client = try await makeClient()
        let capabilities = try await client.capabilities()

        XCTAssertEqual(capabilities.protocolVersion, 1)
        XCTAssertEqual(capabilities.auth.principal?.scopes, ["api:read", "api:write"])
        XCTAssertTrue(capabilities.canOperateFleet)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/capabilities")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testSourceDerivedNorn8ASignedCapabilitiesRequireCompleteReleaseContract() throws {
        // Source-derived, configuration-shaped fixture from Norn
        // v2/api/main.go at 8a291142; it is not a captured capabilities
        // response. It models the normal non-read-only staging branch with
        // norn-signed-private trust: release binding, workflow/ref/event/
        // environment allowlists, OIDC audience/default branch, a valid
        // attested admission mode, and a staging signing key.
        // External Fleet admission remains absent because its bridge and
        // verifier have a separate complete-configuration gate. The version
        // is the observed Mini signed-shadow candidate, not a value inferred
        // from this source branch.
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/norn-v2-8a-signed-capabilities.json")
        let capabilities = try JSONDecoder().decode(NornCapabilities.self, from: Data(contentsOf: fixture))

        XCTAssertEqual(capabilities.serverVersion, "v2.20.0-platform-58-g8a291142")
        XCTAssertEqual(capabilities.environment?.id, "staging")
        XCTAssertTrue(capabilities.features.contains("norn-signed-private-v1"))
        XCTAssertTrue(capabilities.supportsReleasePipeline)
        XCTAssertTrue(capabilities.supportsEventStream)

        var missingReleaseRoute = capabilities
        missingReleaseRoute.endpoints.removeValue(forKey: "releasePromotions")
        XCTAssertFalse(missingReleaseRoute.supportsReleasePipeline)
        var missingReleaseFeature = capabilities
        missingReleaseFeature.features.removeAll { $0 == "release-promotions-v1" }
        XCTAssertFalse(missingReleaseFeature.supportsReleasePipeline)
        var missingEventRoute = capabilities
        missingEventRoute.endpoints.removeValue(forKey: "events")
        XCTAssertFalse(missingEventRoute.supportsEventStream)

        let olderCapabilities = try JSONDecoder().decode(NornCapabilities.self, from: Data("""
        {"protocolVersion":1,"serverVersion":"v2.16.2-control","features":["event-cursor-replay"],"auth":{"scopes":["api:read"],"websocketBearerHeader":true,"websocketQueryToken":false},"endpoints":{"events":"/api/v1/events"}}
        """.utf8))
        XCTAssertTrue(olderCapabilities.supportsEventStream, "eventInfo is optional during reconnects for older v2.16.2 control planes")
    }

    func testFleetControlsUseHumanAPIWriteInsteadOfRunnerOperateScope() {
        var capabilities = NornFixtures.snapshot.capabilities
        capabilities.auth.principal?.scopes = ["api:read", "fleet:operate"]
        XCTAssertFalse(capabilities.canOperateFleet)
        capabilities.auth.principal?.scopes = ["api:read", "api:write"]
        XCTAssertTrue(capabilities.canOperateFleet)

        let requested = NornEnrollmentScopes.requested(
            capabilities: capabilities,
            requestsAPIWrite: false,
            requestsPlatformOperations: false,
            requestsHostOperations: false,
            requestsFleetOperations: true,
            requestsTerminalSessions: false
        )
        XCTAssertEqual(requested, ["api:read", "events:read", "api:write"])
        XCTAssertFalse(requested.contains("fleet:operate"), "fleet:operate is reserved for bound CI runner identities")
    }

    func testCompatibilityCapabilitiesWithoutPrincipalDoNotClaimAuthentication() throws {
        let data = Data("""
        {"protocolVersion":1,"serverVersion":"compat","features":[],"auth":{"scopes":["api:read","api:write"],"websocketBearerHeader":true,"websocketQueryToken":false},"endpoints":{}}
        """.utf8)
        let capabilities = try JSONDecoder().decode(NornCapabilities.self, from: data)
        XCTAssertNil(capabilities.authenticatedPrincipal)
        XCTAssertTrue(capabilities.grantedScopes.isEmpty)
        XCTAssertFalse(capabilities.canOperateFleet)
    }

    func testTailscaleURLRequiresHTTPSAndEnrollmentSurfacesCertificateErrors() async throws {
        XCTAssertTrue(NornClient.isAllowedBaseURL(try XCTUnwrap(URL(string: "https://mini.tail1234.ts.net"))))
        XCTAssertFalse(NornClient.isAllowedBaseURL(try XCTUnwrap(URL(string: "http://mini.tail1234.ts.net"))))
        NornURLProtocol.setHandler { _ in throw URLError(.serverCertificateUntrusted) }
        let enrollment = try NornEnrollmentClient(
            baseURL: try XCTUnwrap(URL(string: "https://mini.tail1234.ts.net")),
            session: makeSession()
        )
        do {
            _ = try await enrollment.capabilities()
            XCTFail("expected certificate preflight failure")
        } catch let error as NornEnrollmentClientError {
            guard case .transport(let message) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testHostMetricsUsesAuthenticatedV1RouteAndDecodesContract() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(
                request,
                status: 200,
                body: """
                {"schemaVersion":"norn.host-metrics/v1","observedAt":"2026-08-22T18:20:00.125Z","stale":false,"samplePeriodSeconds":10,"cpu":{"utilizationPercent":18.4,"logicalCores":8},"memory":{"totalBytes":17179869184,"usedBytes":8053063680,"availableBytes":9126805504}}
                """
            )
        }

        let client = try await makeClient()
        let metrics = try await client.hostMetrics()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/host/metrics")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertEqual(metrics.schemaVersion, "norn.host-metrics/v1")
        XCTAssertEqual(metrics.cpu.utilizationPercent, 18.4, accuracy: 0.001)
        XCTAssertEqual(metrics.cpu.logicalCores, 8)
        XCTAssertEqual(metrics.memory.availableBytes, 9_126_805_504)
        XCTAssertFalse(metrics.stale)
    }

    func testPromotionPreservesTheCompleteSignedStagingQualification() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 202, body: Self.operationJSON(timestamp: "2026-08-31T15:00:00Z"))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .nornISO8601
        let qualification = try decoder.decode(NornReleaseQualification.self, from: Data("""
        {"schemaVersion":"norn.release-qualification/v2","id":"qualification-1","app":"api","environment":"staging","deploymentId":"deploy-1","sourceSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifact":"registry.example/api@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","issuedAt":"2026-08-31T14:00:00Z","expiresAt":"2026-09-01T14:00:00Z","keyId":"staging-2026","signature":"signed-receipt","candidate":{"provider":"github-actions","repository":"acme/api","repositoryId":"1","ownerId":"2","runId":"3","runAttempt":"1","workflowRef":"acme/api/.github/workflows/caller.yml@cccccccccccccccccccccccccccccccccccccccc","workflowSha":"cccccccccccccccccccccccccccccccccccccccc","signerWorkflowRef":"acme/norn/.github/workflows/release.yml@dddddddddddddddddddddddddddddddddddddddd","signerWorkflowSha":"dddddddddddddddddddddddddddddddddddddddd","ref":"refs/heads/main","attestation":{"issuer":"https://token.actions.githubusercontent.com","subjectDigest":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","materialSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},"dsse":{"payloadType":"application/vnd.norn.release-qualification.v2+json","payload":"payload","signatures":[{"keyid":"staging-2026","sig":"signed-receipt"}]}}
        """.utf8))

        _ = try await makeClient().promoteRelease(
            app: "api",
            request: .init(qualification: qualification, sourceSHA: qualification.sourceSHA, artifact: qualification.artifact),
            idempotencyKey: "promotion-1"
        )

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/api/promotions")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "promotion-1")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let signed = try XCTUnwrap(payload["qualification"] as? [String: Any])
        XCTAssertEqual(signed["id"] as? String, "qualification-1")
        XCTAssertEqual(signed["keyId"] as? String, "staging-2026")
        XCTAssertEqual(signed["signature"] as? String, "signed-receipt")
        XCTAssertEqual(signed["sourceSha"] as? String, qualification.sourceSHA)
    }

    func testQualificationUsesSuccessfulDeploymentIDAndDecodesSignedReceipt() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"schemaVersion":"norn.release-qualification/v2","id":"qualification-new","app":"api","environment":"staging","deploymentId":"a2719d82-4f6c-4ac3-8c60-3e5a7b4c9d11","sourceSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifact":"registry.example/api@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","issuedAt":"2026-08-31T14:00:00Z","expiresAt":"2026-09-01T14:00:00Z","keyId":"staging-2026","signature":"signed-receipt","candidate":{"provider":"github-actions","repository":"acme/api","repositoryId":"1","ownerId":"2","runId":"3","workflowRef":"acme/api/.github/workflows/caller.yml@cccccccccccccccccccccccccccccccccccccccc","workflowSha":"cccccccccccccccccccccccccccccccccccccccc","signerWorkflowRef":"acme/norn/.github/workflows/release.yml@dddddddddddddddddddddddddddddddddddddddd","signerWorkflowSha":"dddddddddddddddddddddddddddddddddddddddd","ref":"refs/heads/main","attestation":{"issuer":"https://token.actions.githubusercontent.com","subjectDigest":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","materialSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},"dsse":{"payloadType":"application/vnd.norn.release-qualification.v2+json","payload":"payload","signatures":[{"keyid":"staging-2026","sig":"signed-receipt"}]}}
            """)
        }

        let receipt = try await makeClient().qualifyRelease(app: "api", deploymentID: "a2719d82-4f6c-4ac3-8c60-3e5a7b4c9d11", idempotencyKey: "qualification-1")

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/api/qualifications")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "qualification-1")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["deploymentId"] as? String, "a2719d82-4f6c-4ac3-8c60-3e5a7b4c9d11")
        XCTAssertEqual(receipt.id, "qualification-new")
        XCTAssertEqual(receipt.signature, "signed-receipt")
    }

    func testResourceSuggestionsDecodeNomadTenantUsage() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"suggestions":[{"app":"mail-mcp","process":"web","declaredMemoryMB":512,"declaredCpuMHz":300,"usedMemoryMB":256,"peakMemoryMB":320,"cpuPercent":17.5,"status":"right_sized","reason":""}]}
            """)
        }

        let suggestions = try await makeClient().resourceSuggestions()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/resources/suggestions")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertEqual(suggestions.first?.app, "mail-mcp")
        XCTAssertEqual(suggestions.first?.usedMemoryMB, 256)
        XCTAssertEqual(suggestions.first?.cpuPercent, 17.5)
    }

    func testHostStatusUsesVersionedRouteAndDecodesLatestAssurance() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.host-status/v1","status":"ok","services":{"postgres":"up","nomad":"up"},"latestAssurance":{"id":"assure-new","kind":"host.assure","status":"succeeded","startedAt":"2026-08-26T18:20:00Z","updatedAt":"2026-08-26T18:21:00Z"},"observedAt":"2026-08-26T18:22:00Z"}
            """)
        }

        let client = try await makeClient()
        let status = try await client.hostStatus()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/host/status")
        XCTAssertEqual(status.schemaVersion, "norn.host-status/v1")
        XCTAssertEqual(status.latestAssurance?.id, "assure-new")
        XCTAssertEqual(status.services["nomad"], "up")
    }

    func testAppsDecodeWorkloadIntentAndAllocationSummary() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            [{"spec":{"name":"jobs","deploy":true,"processes":{"daily":{"schedule":"17 3 * * *"},"invoke":{"function":{"timeout":"30s"}},"web":{"scaling":{"min":0}}}},"nomadStatus":"running","healthy":false,"allocations":[],"allocationSummary":{"running":0,"active":0,"retained":0,"total":0,"byProcess":{}}}]
            """)
        }

        let apps = try await makeClient().apps()
        let app = try XCTUnwrap(apps.first)

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps")
        XCTAssertEqual(app.spec.processes?["daily"]?.schedule, "17 3 * * *")
        XCTAssertNotNil(app.spec.processes?["invoke"]?.function)
        XCTAssertEqual(app.spec.processes?["web"]?.scaling?.min, 0)
        XCTAssertEqual(app.allocationSummary?.active, 0)
        XCTAssertEqual(app.allocationSummary?.byProcess, [:])
    }

    func testReleasesPreferVersionedRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"current":"/releases/new","releases":[{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","version":"v2.21.0","createdAt":"2026-08-26T19:00:00Z","path":"/releases/new","current":true}]}
            """)
        }

        let client = try await makeClient()
        let releases = try await client.releases()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/releases")
        XCTAssertEqual(releases.releases.first?.version, "v2.21.0")
        XCTAssertNil(releases.releases.first?.displayVersion)
    }

    func testReleasesDecodeServerDisplayVersion() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"releases":[{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","version":"platform-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","displayVersion":"v2.21.0-platform-2-gbbbbbbb","createdAt":"2026-08-26T19:00:00Z","path":"/releases/new","current":true}]}
            """)
        }

        let releases = try await makeClient().releases()

        XCTAssertEqual(releases.releases.first?.displayVersion, "v2.21.0-platform-2-gbbbbbbb")
        XCTAssertEqual(releases.releases.first?.displayLabel(in: releases.releases), "v2.21.0-platform-2-gbbbbbbb")
    }

    func testReleasesCollapseDuplicateArtifactReceiptsAndSortNewestFirst() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"current":"/releases/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","releases":[
              {"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","version":"platform-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","createdAt":"2026-08-26T19:02:00Z","path":"/releases/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","current":false},
              {"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","version":"v2.20.0-platform","createdAt":"2026-08-26T18:00:00Z","path":"/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","current":false},
              {"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","version":"v2.21.0-platform-1-gaaaaaaa","createdAt":"2026-08-26T19:00:00Z","path":"/releases/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","current":true}
            ]}
            """)
        }

        let releases = try await makeClient().releases().releases

        XCTAssertEqual(releases.map(\.sha), [
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        ])
        XCTAssertTrue(releases[0].current)
        XCTAssertEqual(releases[0].version, "v2.21.0-platform-1-gaaaaaaa")
        XCTAssertEqual(releases[0].createdAt, Date(timeIntervalSince1970: 1_787_770_920))
    }

    func testFleetInventoryUsesAuthenticatedV1RouteAndDecodesNodePools() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-inventory/v1","configured":true,"digest":"sha256:test","document":{"apiVersion":"norn.dev/fleet/v1","kind":"Cluster","cluster":{"name":"production-nyc3","provider":"digitalocean","region":"nyc3"}},"validation":{"schemaVersion":"norn.validation-report/v1","documentKind":"fleet","valid":true,"findings":[]},"nodePools":{"app":{"size":"s-4vcpu-8gb","min":2,"desired":3,"max":8}}}
            """)
        }

        let client = try await makeClient()
        let inventory = try await client.fleetInventory()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/node-pools")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertEqual(inventory.nodePools["app"]?.desired, 3)
        XCTAssertTrue(inventory.configured)
    }

    func testFleetPlanUsesRetryKeyAndReconciliationUsesDurablePlanRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.url?.path.hasSuffix("/reconciliations") == true {
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-reconciliation/v1","planId":"plan-1","count":1,"reconciliations":[{"id":"checkpoint-1","kind":"fleet.reconciliation","status":"succeeded","startedAt":"2026-08-07T18:20:00Z","updatedAt":"2026-08-07T18:20:00Z","payload":{"phase":"readiness_verified"}}]}
                """)
            }
            return Self.response(request, status: 201, body: """
            {"id":"plan-1","kind":"fleet.capacity-plan","status":"succeeded","startedAt":"2026-08-07T18:20:00Z","updatedAt":"2026-08-07T18:20:00Z","payload":{"pool":"app","action":"scale","current":{"desired":2},"proposed":{"desired":3}}}
            """)
        }

        let client = try await makeClient()
        let operation = try await client.planFleetCapacity(
            pool: "app",
            request: .init(desired: 3, size: "s-4vcpu-8gb", strategy: nil, reason: "add headroom"),
            idempotencyKey: "fleet-retry-1"
        )
        XCTAssertEqual(operation.id, "plan-1")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/node-pools/app/plan")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "fleet-retry-1")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["desired"] as? Int, 3)
        XCTAssertEqual(payload["reason"] as? String, "add headroom")

        let checkpoints = try await client.fleetReconciliations(planID: operation.id)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/plans/plan-1/reconciliations")
        XCTAssertEqual(checkpoints.reconciliations.first?.payload?["phase"], .string("readiness_verified"))
    }

    func testFleetResourcesDecodeListAndFollowPagination() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            let hasAfter = request.url?.query?.contains("after=staging") == true
            let item = FleetResourceFixture.json(executionMode: "controller")
            let body = hasAfter
                ? "{\"items\":[],\"controller\":{\"state\":\"running\"}}"
                : "{\"items\":[\(item)],\"next\":\"staging\",\"controller\":{\"state\":\"running\"}}"
            return Self.response(request, status: 200, body: body)
        }
        let client = try await makeClient()
        let resources = try await client.fleetResources()
        XCTAssertEqual(resources.map(\.name), ["staging"])
        let resource = try XCTUnwrap(resources.first)
        XCTAssertEqual(resource.status.nextAction, "approve_converge")
        XCTAssertEqual(resource.desired.planID, "plan-1")
        XCTAssertEqual(resource.desired.converge?.requiresApproval, true)
        XCTAssertEqual(resource.executionMode, "controller")
        XCTAssertEqual(resource.controller.state, "running")
        XCTAssertEqual(resource.approvalPolicy.environmentReviewers, "not_enforced")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/resources")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testFleetConvergeApproveSendsIdempotencyKeyAndResumeBody() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"id":"op-1","kind":"fleet.converge.approve","status":"succeeded","startedAt":"2026-10-05T10:00:00Z","updatedAt":"2026-10-05T10:00:00Z"}
            """)
        }
        let client = try await makeClient()
        let sha = String(repeating: "a", count: 40)
        let operation = try await client.approveFleetConverge(
            planID: "plan-1",
            request: .init(commitSha: sha, resume: true, sourceAttemptID: "att-2"),
            idempotencyKey: "approve-1"
        )
        XCTAssertEqual(operation.id, "op-1")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/plans/plan-1/converge/approve")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "approve-1")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["commitSha"] as? String, sha)
        XCTAssertEqual(payload["resume"] as? Bool, true)
        XCTAssertEqual(payload["sourceAttemptId"] as? String, "att-2")

        _ = try await client.approveFleetConverge(planID: "plan-1", request: .init(commitSha: sha, resume: nil, sourceAttemptID: nil), idempotencyKey: "approve-2")
        let plain = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: Any])
        XCTAssertNil(plain["resume"])
        XCTAssertNil(plain["sourceAttemptId"])
    }

    func testFleetActiveDecodesResumeNeededAttemptAndCommit() throws {
        let sha = String(repeating: "e", count: 40)
        let json = #"{"planId":"plan-1","attemptIds":["att-1"],"fenceGeneration":3,"occupancy":"Uncertain","resumeNeededAttemptId":"att-1","commitSha":"\#(sha)"}"#
        let active = try JSONDecoder().decode(NornFleetActive.self, from: Data(json.utf8))
        XCTAssertEqual(active.resumeNeededAttemptID, "att-1")
        XCTAssertEqual(active.commitSha, sha)
        let bare = try JSONDecoder().decode(NornFleetActive.self, from: Data(#"{"planId":"p","attemptIds":[],"fenceGeneration":1,"occupancy":"Held"}"#.utf8))
        XCTAssertNil(bare.resumeNeededAttemptID)
        XCTAssertNil(bare.commitSha)
        let minimal = try JSONDecoder().decode(NornFleetWatchDecision.self, from: Data(#"{"resource":"r","tipSha":"t","action":"noop"}"#.utf8))
        XCTAssertEqual(minimal.summary, "noop")
    }

    func testFleetRescanPostsWithoutBodyAndDecodesWatchDecision() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: #"{"resource":"staging","tipSha":"\#(String(repeating: "a", count: 40))","action":"recorded","pathClass":"converge","planId":"plan-1","code":"ok","reason":"plan recorded"}"#)
        }
        let client = try await makeClient()
        let decision = try await client.rescanFleetResource(name: "staging", idempotencyKey: "rescan-1")
        XCTAssertEqual(decision.resource, "staging")
        XCTAssertEqual(decision.action, "recorded")
        XCTAssertEqual(decision.planID, "plan-1")
        XCTAssertEqual(decision.pathClass, "converge")
        XCTAssertEqual(decision.code, "ok")
        XCTAssertEqual(decision.summary, "plan recorded")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/resources/staging/converge")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "rescan-1")
        XCTAssertTrue(recorder.lastBody?.isEmpty ?? true)

        do {
            _ = try await client.rescanFleetResource(name: "staging", idempotencyKey: " ")
            XCTFail("Expected an invalid idempotency key")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidIdempotencyKey)
        }
    }

    func testFleetReconciliationsRejectsUnexpectedSchema() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-reconciliations/v1","planId":"plan-1","count":0,"reconciliations":[]}
            """)
        }

        let client = try await makeClient()
        do {
            _ = try await client.fleetReconciliations(planID: "plan-1")
            XCTFail("unexpected reconciliation schema was accepted")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testFleetGitHubUsesAuthenticatedStatusReviewAndDispatchRoutes() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            switch request.url?.path {
            case "/api/v1/fleet/github":
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-github-status/v1","configured":true,"connected":true,"repository":"antiartificial/norn-fleet","installationId":42}
                """)
            case "/api/v1/fleet/plans/plan-1/github/pull-request":
                return Self.response(request, status: 201, body: """
                {"id":"review-1","kind":"fleet.github.pull-request","status":"succeeded","startedAt":"2026-08-07T18:20:00Z","updatedAt":"2026-08-07T18:20:00Z","payload":{"url":"https://github.com/antiartificial/norn-fleet/pull/1"}}
                """)
            default:
                return Self.response(request, status: 201, body: """
                {"id":"apply-1","kind":"fleet.github.apply-dispatch","status":"succeeded","startedAt":"2026-08-07T18:20:00Z","updatedAt":"2026-08-07T18:20:00Z","payload":{"url":"https://github.com/antiartificial/norn-fleet/actions/runs/1"}}
                """)
            }
        }

        let client = try await makeClient()
        let status = try await client.fleetGitHubStatus()
        XCTAssertTrue(status.connected)
        XCTAssertEqual(status.installationID, 42)

        let review = try await client.createFleetPullRequest(planID: "plan-1")
        XCTAssertEqual(review.kind, "fleet.github.pull-request")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/plans/plan-1/github/pull-request")

        let apply = try await client.dispatchFleetApply(planID: "plan-1", allowDestructive: true)
        XCTAssertEqual(apply.kind, "fleet.github.apply-dispatch")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/plans/plan-1/github/dispatch")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["allowDestructive"] as? Bool, true)
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testQueueUpgradeEncodesBodyAndIdempotencyKey() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 202, body: Self.operationJSON(timestamp: "2026-08-07T18:20:00.125Z"))
        }

        let client = try await makeClient()
        let operation = try await client.queue(
            .platformUpgrade(ref: "main", mode: "proxy", drainMode: "wait"),
            idempotencyKey: "upgrade-001"
        )

        XCTAssertEqual(operation.status, .queued)
        XCTAssertEqual(operation.payload?["mode"], .string("proxy"))
        XCTAssertEqual(operation.startedAt.timeIntervalSince1970, 1_786_126_800.125, accuracy: 0.001)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/platform/upgrades")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "upgrade-001")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(payload["ref"], "main")
        XCTAssertEqual(payload["mode"], "proxy")
        XCTAssertEqual(payload["drainMode"], "wait")
    }

    func testCreateAppUsesVersionedRouteAndKeepsDeploymentDisabled() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"app":"orders-api","created":true,"spec":{"name":"orders-api","deploy":false}}
            """)
        }

        let client = try await makeClient()
        let receipt = try await client.createApp(.init(name: "orders-api", kind: .endpoint, port: 8080))

        XCTAssertEqual(receipt.app, "orders-api")
        XCTAssertEqual(receipt.spec.deploy, false)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps")
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["name"] as? String, "orders-api")
        XCTAssertEqual(payload["kind"] as? String, "endpoint")
        XCTAssertEqual(payload["port"] as? Int, 8080)
    }

    func testCreateLaunchReviewUsesAuthenticatedSharedContract() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: NornLaunchModelTests.reviewJSON)
        }

        let client = try await makeClient()
        let review = try await client.createLaunchReview(.init(
            intent: .init(name: "orders", source: "acme/orders", environment: "development", revision: nil, workloads: []),
            ref: "main",
            mappings: ["api": "services/api/Dockerfile"]
        ))

        XCTAssertEqual(review.id, "review-1")
        XCTAssertEqual(review.scenario.plan.intent.revision, String(repeating: "a", count: 40))
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: Any])
        XCTAssertNil((payload["intent"] as? [String: Any])?["revision"])
        XCTAssertNil(payload["secrets"])
        XCTAssertNil(payload["checks"])
        XCTAssertNil(payload["observations"])
    }

    func testResumeLaunchReviewUsesEncodedVersionedRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: NornLaunchModelTests.reviewJSON)
        }

        let client = try await makeClient()
        let review = try await client.launchReview(id: "review one")

        XCTAssertEqual(review.digest, "sha256:abc")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/review%20one")
    }

    func testLaunchHistoryUsesAuthenticatedReadOnlyReviewsRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"reviews":[\(NornLaunchModelTests.summaryJSON)]}
            """)
        }

        let reviews = try await makeClient().launchHistory(inbox: false)

        XCTAssertEqual(reviews.map(\.reviewId), ["review-1"])
        XCTAssertEqual(reviews.first?.rehearsalStatus, "rolled-back")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertNil(recorder.lastBody)
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testLaunchInboxUsesSeparatePendingOnlyRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            let pending = NornLaunchModelTests.summaryJSON
                .replacingOccurrences(of: "\"status\":\"rehearsed\"", with: "\"status\":\"pending\"")
            return Self.response(request, status: 200, body: "{\"reviews\":[\(pending)]}")
        }

        let reviews = try await makeClient().launchHistory(inbox: true)

        XCTAssertEqual(reviews.map(\.status), ["pending"])
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/inbox")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertNil(recorder.lastBody)
    }

    func testLaunchHistoryRejectsInvalidScopeAndOrdering() async throws {
        let cases = [
            (true, "{\"reviews\":[\(NornLaunchModelTests.summaryJSON)]}"),
            (true, """
            {"reviews":[
              {"reviewId":"review-1","app":"orders","environment":"local","revision":"a","status":"pending","updatedAt":"2026-12-24T18:30:01Z"},
              {"reviewId":"review-2","app":"billing","environment":"local","revision":"b","status":"pending","updatedAt":"2026-12-24T18:30:02Z"}
            ]}
            """)
        ]

        for (inbox, body) in cases {
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
            do {
                _ = try await makeClient().launchHistory(inbox: inbox)
                XCTFail("Expected invalid scoped launch history")
            } catch let error as NornClientError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }

    func testHistoryAllowsOlderReviewsUpdatedAfterNewerOnes() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"reviews":[
              {"reviewId":"review-2","app":"orders","environment":"local","revision":"b","status":"pending","updatedAt":"2026-12-24T18:30:01Z"},
              {"reviewId":"review-1","app":"orders","environment":"local","revision":"a","status":"approved","updatedAt":"2026-12-24T18:30:02Z"}
            ]}
            """)
        }
        let rows = try await makeClient().launchHistory(inbox: false)
        XCTAssertEqual(rows.map(\.reviewId), ["review-2", "review-1"])
    }

    func testLaunchReviewRejectsUnresolvedRevision() async throws {
        NornURLProtocol.setHandler { request in
            let body = NornLaunchModelTests.reviewJSON.replacingOccurrences(
                of: "\"revision\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"",
                with: "\"revision\":null"
            )
            return Self.response(request, status: 200, body: body)
        }

        let client = try await makeClient()
        do {
            _ = try await client.launchReview(id: "review-1")
            XCTFail("Expected unresolved launch review to be rejected")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testLaunchReviewStatusUsesAuthenticatedStatusRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: Self.launchReceiptJSON(status: "pending", reviewID: "review one"))
        }

        let status = try await makeClient().launchReviewStatus(id: "review one")
        let receipt = try XCTUnwrap(status.receipt)

        XCTAssertEqual(receipt.status, .pending)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/review%20one/status")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testLaunchReviewStatusDistinguishesMissingStatus() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 404, body: #"{"error":"status not found"}"#)
        }

        let status = try await makeClient().launchReviewStatus(id: "review-1")

        XCTAssertEqual(status, .missing)
    }

    func testLaunchReviewStatusDoesNotTreatOfflineAsMissing() async throws {
        NornURLProtocol.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }

        do {
            _ = try await makeClient().launchReviewStatus(id: "review-1")
            XCTFail("Expected the transport failure to remain an error")
        } catch let error as NornClientError {
            guard case .transport = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testLaunchReviewStatusRequiresOperationForRehearsedReceipt() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: Self.launchReceiptJSON(status: "rehearsed"))
        }

        do {
            _ = try await makeClient().launchReviewStatus(id: "review-1")
            XCTFail("Expected a rehearsed receipt without its operation to be rejected")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testLaunchReviewRehearsalUsesAuthenticatedReadOnlyRoute() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: NornLaunchModelTests.rehearsalJSON)
        }

        let rehearsal = try await makeClient().launchReviewRehearsal(id: "review-1")

        XCTAssertEqual(rehearsal.operationId, "operation-1")
        XCTAssertEqual(rehearsal.status, .rolledBack)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/review-1/rehearsals")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertNil(recorder.lastBody)
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testLaunchReviewRehearsalRejectsMismatchedReview() async throws {
        NornURLProtocol.setHandler { request in
            let body = NornLaunchModelTests.rehearsalJSON.replacingOccurrences(
                of: "\"reviewId\":\"review-1\"",
                with: "\"reviewId\":\"other-review\""
            )
            return Self.response(request, status: 200, body: body)
        }

        do {
            _ = try await makeClient().launchReviewRehearsal(id: "review-1")
            XCTFail("Expected a mismatched rehearsal result to be rejected")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testLaunchReviewActionSendsDigestAndIdempotencyKey() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: Self.launchReceiptJSON(status: "approved"))
        }

        let receipt = try await makeClient().performLaunchReviewAction(
            id: "review-1",
            request: .init(action: .request, digest: "sha256:abc"),
            idempotencyKey: "launch-request-1"
        )

        XCTAssertEqual(receipt.status, .approved)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/review-1/actions")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "launch-request-1")
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: String])
        XCTAssertEqual(payload, ["action": "request", "digest": "sha256:abc"])
    }

    func testLaunchReviewActionsAllowSeparateAdminDecisions() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            let body = NornURLProtocol.body(of: request) ?? Data()
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
            return Self.response(request, status: 200, body: Self.launchReceiptJSON(status: payload["action"] == "approve" ? "approved" : "rejected"))
        }
        let client = try await makeClient()

        for action in [NornLaunchReviewAction.approve, .reject] {
            let receipt = try await client.performLaunchReviewAction(
                id: "review-1",
                request: .init(action: action, digest: "sha256:abc"),
                idempotencyKey: "launch-\(action.rawValue)-review-1"
            )
            XCTAssertEqual(receipt.status.rawValue, action == .approve ? "approved" : "rejected")
            XCTAssertEqual(receipt.requester, "operator-1")
            XCTAssertEqual(receipt.decider, "admin-1")
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: String])
            XCTAssertEqual(payload["action"], action.rawValue)
        }
    }

    func testLaunchReviewCancelUsesRequesterActionContract() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: Self.launchReceiptJSON(status: "cancelled"))
        }

        let receipt = try await makeClient().performLaunchReviewAction(
            id: "review-1",
            request: .init(action: .cancel, digest: "sha256:abc"),
            idempotencyKey: "launch-cancel-review-1"
        )

        XCTAssertEqual(receipt.status, .cancelled)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: String])
        XCTAssertEqual(payload, ["action": "cancel", "digest": "sha256:abc"])
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "launch-cancel-review-1")
    }

	func testLocalDeploymentReadsExactAuthenticatedGrantRoute() async throws {
		let recorder = RequestRecorder()
		NornURLProtocol.setHandler { request in
			recorder.record(request, body: NornURLProtocol.body(of: request))
			return Self.response(request, status: 200, body: Self.localDeploymentJSON)
		}

		let deployment = try await makeClient().localDeployment(reviewID: Self.localReviewID)

		XCTAssertEqual(deployment.status, "ready")
		XCTAssertTrue(deployment.canDeploy)
		XCTAssertNil(deployment.timeline)
		XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/\(Self.localReviewID)/deployment")
		XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
		XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"))
		XCTAssertNil(recorder.lastBody)
	}

	func testLocalDeploymentDecodesValidatedNewestFirstTimeline() async throws {
		let timeline = #","timeline":[{"operationId":"local.operation:2","stage":"verified","observedAt":"2026-12-25T18:30:01.125Z","reason":""},{"operationId":"local_operation-1","stage":"starting","observedAt":"2026-12-25T18:30:00Z","reason":"operator-confirmed"}]"#
		let body = String(Self.localDeploymentJSON.dropLast()) + timeline + "}"
		NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }

		let deployment = try await makeClient().localDeployment(reviewID: Self.localReviewID)

		XCTAssertEqual(deployment.timeline?.map(\.operationId), ["local.operation:2", "local_operation-1"])
		XCTAssertEqual(deployment.timeline?.map(\.stage), ["verified", "starting"])
	}

	func testLocalDeploymentDecodesValidatedDiagnostics() async throws {
		let diagnostics = #","diagnostics":{"health":"healthy","checkedAt":"2026-12-25T18:30:01.125Z","repair":"enabled","alert":"none"}"#
		let body = String(Self.localDeploymentJSON.dropLast()) + diagnostics + "}"
		NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }

		let deployment = try await makeClient().localDeployment(reviewID: Self.localReviewID)

		XCTAssertEqual(deployment.diagnostics?.health, "healthy")
		XCTAssertEqual(deployment.diagnostics?.checkedAt, "2026-12-25T18:30:01.125Z")
		XCTAssertEqual(deployment.diagnostics?.repair, "enabled")
		XCTAssertEqual(deployment.diagnostics?.alert, "none")
	}

	func testLocalDeploymentRejectsInvalidDiagnostics() async throws {
		let invalidDiagnostics = [
			#"{"health":"passing","checkedAt":"2026-12-25T18:30:01Z","repair":"enabled","alert":"none"}"#,
			#"{"health":"healthy","checkedAt":"2026-12-25T12:30:01-06:00","repair":"enabled","alert":"none"}"#,
			#"{"health":"healthy","checkedAt":"2026-12-25T18:30:01Z","repair":"automatic","alert":"none"}"#,
			#"{"health":"healthy","checkedAt":"2026-12-25T18:30:01Z","repair":"enabled","alert":"warning"}"#,
			#"{"health":"healthy","checkedAt":"2026-12-25T18:30:01Z","repair":"enabled"}"#
		]

		for diagnostics in invalidDiagnostics {
			let body = String(Self.localDeploymentJSON.dropLast()) + ",\"diagnostics\":\(diagnostics)}"
			NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
			do {
				_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
				XCTFail("Expected invalid local deployment diagnostics")
			} catch let error as NornClientError {
				XCTAssertEqual(error, .invalidResponse)
			}
		}
	}

	func testLocalDeploymentRejectsUnsafeOrMisorderedTimeline() async throws {
		let invalidTimelines = [
			#"[{"operationId":"bad id","stage":"verified","observedAt":"2026-12-25T18:30:01Z","reason":""}]"#,
			#"[{"operationId":"operation-1","stage":"ready","observedAt":"2026-12-25T18:30:01Z","reason":""}]"#,
			#"[{"operationId":"operation-2","stage":"verified","observedAt":"2026-12-25T18:30:00Z","reason":""},{"operationId":"operation-1","stage":"starting","observedAt":"2026-12-25T18:30:01Z","reason":""}]"#,
			#"[{"operationId":"operation-1","stage":"blocked","observedAt":"2026-12-25T12:30:00-06:00","reason":""}]"#,
			#"[{"operationId":"operation-1","stage":"blocked","observedAt":"2026-12-25T18:30:00Z","reason":"raw detail"}]"#
		]

		for timeline in invalidTimelines {
			let body = String(Self.localDeploymentJSON.dropLast()) + ",\"timeline\":\(timeline)}"
			NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
			do {
				_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
				XCTFail("Expected unsafe local deployment timeline")
			} catch let error as NornClientError {
				XCTAssertEqual(error, .invalidResponse)
			}
		}
	}

	func testLocalDeploymentRejectsTimelineOverMaximumHistory() async throws {
		let event = #"{"operationId":"operation-1","stage":"verified","observedAt":"2026-12-25T18:30:00Z","reason":""}"#
		let timeline = Array(repeating: event, count: 33).joined(separator: ",")
		let body = String(Self.localDeploymentJSON.dropLast()) + ",\"timeline\":[\(timeline)]}"
		NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }

		do {
			_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
			XCTFail("Expected oversized local deployment timeline")
		} catch let error as NornClientError {
			XCTAssertEqual(error, .invalidResponse)
		}
	}

	func testLocalDeploymentPostsExactBindingAndIdempotencyKey() async throws {
		let recorder = RequestRecorder()
		NornURLProtocol.setHandler { request in
			recorder.record(request, body: NornURLProtocol.body(of: request))
			return Self.response(request, status: 200, body: Self.localDeploymentJSON.replacingOccurrences(of: "\"status\":\"ready\"", with: "\"status\":\"running\""))
		}
		let request = NornLocalDeploymentRequest(
			action: "deploy",
			digest: Self.localDigest,
			revision: Self.localRevision,
			artifact: Self.localArtifact,
			target: "local-guest"
		)

		let deployment = try await makeClient().performLocalDeployment(
			reviewID: Self.localReviewID,
			request: request,
			idempotencyKey: "local-deploy-attempt-1"
		)

		XCTAssertEqual(deployment.status, "running")
		XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/launch/reviews/\(Self.localReviewID)/deployment")
		XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "local-deploy-attempt-1")
		let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(recorder.lastBody)) as? [String: String])
		XCTAssertEqual(payload, [
			"action": "deploy",
			"digest": Self.localDigest,
			"revision": Self.localRevision,
			"artifact": Self.localArtifact,
			"target": "local-guest"
		])
	}

	func testLocalDeploymentRejectsInvalidRequestBeforeNetwork() async throws {
		let recorder = RequestRecorder()
		NornURLProtocol.setHandler { request in
			recorder.record(request, body: NornURLProtocol.body(of: request))
			return Self.response(request, status: 200, body: Self.localDeploymentJSON)
		}
		let client = try await makeClient()
		let invalidRequests = [
			NornLocalDeploymentRequest(action: "simulate", digest: Self.localDigest, revision: Self.localRevision, artifact: Self.localArtifact, target: "local-guest"),
			NornLocalDeploymentRequest(action: "recover", digest: "sha256:ABC", revision: Self.localRevision, artifact: Self.localArtifact, target: "local-guest"),
			NornLocalDeploymentRequest(action: "recover", digest: Self.localDigest, revision: Self.localRevision, artifact: Self.localArtifact, target: "production")
		]

		for request in invalidRequests {
			do {
				_ = try await client.performLocalDeployment(reviewID: Self.localReviewID, request: request, idempotencyKey: "attempt-1")
				XCTFail("Expected invalid local deployment request")
			} catch let error as NornClientError {
				XCTAssertEqual(error, .invalidResponse)
			}
		}
		XCTAssertNil(recorder.lastRequest)
	}

	func testLocalDeploymentRejectsMismatchedOrUnsafeResponse() async throws {
		let invalidBodies = [
			Self.localDeploymentJSON.replacingOccurrences(of: Self.localReviewID, with: String(repeating: "e", count: 32)),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"status\":\"ready\"", with: "\"status\":\"simulated\""),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"reason\":\"\"", with: "\"reason\":\"raw server error\""),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"observedAt\":\"\"", with: "\"observedAt\":\"2026-12-25T10:00:00-06:00\""),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"reason\":\"\"", with: "\"reason\":\"inventory_clock_skew\""),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"reason\":\"\"", with: "\"reason\":\"inventory_unavailable\""),
			Self.localDeploymentJSON.replacingOccurrences(of: "\"reason\":\"\"", with: "\"reason\":\"admission_hold\"")
		]

		for body in invalidBodies {
			NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
			do {
				_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
				XCTFail("Expected invalid local deployment response")
			} catch let error as NornClientError {
				XCTAssertEqual(error, .invalidResponse)
			}
		}
	}

	func testLocalDeploymentPreservesContractHTTPStatuses() async throws {
		for status in [404, 409, 503] {
			NornURLProtocol.setHandler { request in
				Self.response(request, status: status, body: "{\"error\":\"internal executor detail must not escape\"}")
			}
			do {
				_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
				XCTFail("Expected HTTP \(status)")
			} catch let error as NornClientError {
				guard case let .http(actual, message, _) = error else { return XCTFail("Unexpected error: \(error)") }
				XCTAssertEqual(actual, status)
				XCTAssertFalse(message?.contains("internal executor detail") == true)
			}
		}
	}

	func testLocalDeploymentMapsMalformedJSONToFailClosedError() async throws {
		NornURLProtocol.setHandler { request in
			Self.response(request, status: 200, body: "{\"reviewId\":true}")
		}

		do {
			_ = try await makeClient().localDeployment(reviewID: Self.localReviewID)
			XCTFail("Expected malformed deployment response")
		} catch let error as NornClientError {
			XCTAssertEqual(error, .invalidResponse)
		}
	}

	func testCompatibilityRuntimeObservabilityUsesLogsAndRestartRoutes() async throws {
		let recorder = RequestRecorder()
		NornURLProtocol.setHandler { request in
			recorder.record(request, body: NornURLProtocol.body(of: request))
			if request.url?.path.hasSuffix("/logs") == true {
				return Self.response(request, status: 200, body: "2026-08-28T12:00:00Z ready\\n")
			}
			return Self.response(request, status: 200, body: "{\"status\":\"ok\"}")
		}

		let client = try await makeClient()
		let logs = try await client.appLogs(app: "orders api")
		XCTAssertEqual(logs, "2026-08-28T12:00:00Z ready\\n")
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/apps/orders%20api/logs")
		XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")

		try await client.restartApp(app: "orders-api")
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/apps/orders-api/restart")
		XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
	}

	func testCompatibilityLogsLimitDisplayedOutputToFirst256Kilobytes() async throws {
		let oversized = String(repeating: "a", count: 256 * 1_024 + 32) + "tail"
		NornURLProtocol.setHandler { request in
			Self.response(request, status: 200, body: oversized)
		}

		let client = try await makeClient()
		let logs = try await client.appLogs(app: "orders-api")

		XCTAssertTrue(logs.hasPrefix("[Showing first 256 KB of app output]\n"))
		XCTAssertFalse(logs.contains("tail"))
		XCTAssertLessThanOrEqual(logs.utf8.count, 256 * 1_024 + 64)
	}

	func testDurableAppRecoveryUsesTypedSnapshotAndMigrationRoutes() async throws {
		let recorder = RequestRecorder()
		NornURLProtocol.setHandler { request in
			recorder.record(request, body: NornURLProtocol.body(of: request))
			if request.httpMethod == "GET" {
				return Self.response(request, status: 200, body: """
				[{"filename":"orders_pre-migrate_20260825T140000.dump","database":"orders","timestamp":"20260825T140000","createdAt":"2026-08-25T14:00:00Z","size":4096}]
				""")
			}
			return Self.response(request, status: 202, body: """
			{"id":"migration-1","kind":"app.migrate","app":"orders-api","status":"queued","startedAt":"2026-08-25T14:00:00Z","updatedAt":"2026-08-25T14:00:00Z"}
			""")
	}

		let client = try await makeClient()
		let snapshots = try await client.appSnapshots(app: "orders-api")
		XCTAssertEqual(snapshots.first?.database, "orders")
		XCTAssertEqual(snapshots.first?.size, 4096)
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/orders-api/snapshots")

		let operation = try await client.queueAppOperation(.migrate(app: "orders-api", ref: "main"), idempotencyKey: "migration-retry-1")
		XCTAssertEqual(operation.kind, "app.migrate")
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/orders-api/migrations")
		XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "migration-retry-1")
		let body = try XCTUnwrap(recorder.lastBody)
		let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
		XCTAssertEqual(payload["ref"] as? String, "main")
		XCTAssertEqual(payload["confirm"] as? Bool, true)

		_ = try await client.queueAppOperation(
			.restoreSnapshot(app: "orders-api", snapshot: "orders_pre-migrate_20260825T140000.dump"),
			idempotencyKey: "restore-retry-1"
		)
		XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/orders-api/snapshots/orders_pre-migrate_20260825T140000.dump/restore")
		XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "restore-retry-1")
		}

    func testDeploymentVisibilityDecodesVersionedHistoryAndStageCheckpoints() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.url?.path.hasSuffix("/steps") == true {
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.deployment-steps/v1","deploymentId":"deploy-1","steps":[{"deploymentId":"deploy-1","app":"orders-api","sagaId":"saga-1","step":"submit","status":"running","kind":"mutable","attempt":1,"startedAt":"2026-08-25T14:00:02Z"}],"count":1}
                """)
            }
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.deployments/v1","deployments":[{"id":"deploy-1","app":"orders-api","commitSha":"0123456789012345678901234567890123456789","imageTag":"orders:0123456","sagaId":"saga-1","status":"submitting","startedAt":"2026-08-25T14:00:00Z","regions":[{"region":"nyc3","nomadRegion":"global","status":"submitting","desiredWeight":100,"activeWeight":0,"updatedAt":"2026-08-25T14:00:02Z"}]}],"count":1,"offset":0}
            """)
        }

        let client = try await makeClient()
        let deployments = try await client.deployments()
        XCTAssertEqual(deployments.first?.status, .submitting)
        XCTAssertEqual(deployments.first?.regions?.first?.region, "nyc3")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/deployments")
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(recorder.lastRequest?.url), resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "limit", value: "100")])

        let steps = try await client.deploymentSteps(deploymentID: "deploy-1")
        XCTAssertEqual(steps.first?.step, "submit")
        XCTAssertEqual(steps.first?.kind, .mutable)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/deployments/deploy-1/steps")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testFleetLifecycleReadsExactAuthorityRecord() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"refresh","phase":"uncertain","revision":3,"sourceCommit":"abcdef","attemptId":"attempt-1"}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.phase, "uncertain")
        XCTAssertEqual(record.attemptId, "attempt-1")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/lifecycle/operations/\(id)")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testFleetLifecycleSelectsReviewWithExactPriorRun() async throws {
        let id="01234567-89ab-4cde-8123-456789abcdef"
        let challenge=String(repeating:"a",count:64)
        let recorder=RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request,body:NornURLProtocol.body(of:request))
            return Self.response(request,status:201,body:"""
            {"schemaVersion":"norn.fleet-lifecycle-approval-review-selection/v1","operationId":"\(id)","targetId":"target","challengeSha256":"\(challenge)","reviewRunId":201,"replacesReviewRunId":200,"requestedBy":"operator","requestedAt":"now","authorizesApply":false}
            """)
        }
        let client=try await makeClient()
        let result=try await client.selectLifecycleApprovalReview(operationID:id,challenge:challenge,runID:201,replacesID:200)
        XCTAssertEqual(result.reviewRunId,201)
        let raw=try XCTUnwrap(recorder.lastBody)
        let body=try XCTUnwrap(JSONSerialization.jsonObject(with:raw) as? [String:Int])
        XCTAssertEqual(body["replacesReviewRunId"],200)
        XCTAssertEqual(body["reviewRunId"],201)
    }

    func testFleetLifecycleApprovalChallengeVerifiesBindingDigest() async throws {
        let id="01234567-89ab-4cde-8123-456789abcdef"
        let binding="""
        {"schemaVersion":"norn.fleet-lifecycle-approval-binding/v1","operationId":"\(id)","targetId":"target","target":{"provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state"},"action":"install","sourceCommit":"source","planRunId":123,"verificationAttemptId":"22222222-2222-4222-8222-222222222222","plan":{"digest":"plan","account":"account","sourceCommit":"source","databaseScopeSha256":"scope","resourceReviewSha256":"review","state":{"absent":true,"lineage":"","serial":0,"backendVersion":"","snapshotSha256":""}}}
        """
        let bytes=Data(binding.utf8)
        let digest=SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let bindingObject = try JSONSerialization.jsonObject(with:bytes)
        let response:[String:Any] = ["schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1","binding":bindingObject,"bindingJson":binding,"bindingSha256":digest,"requestedBy":"operator","requestedAt":"now","requiresFreshStateVerification":true,"approved":false,"authorizesApply":false]
        let responseData=try JSONSerialization.data(withJSONObject:response)
        let body=try XCTUnwrap(String(data:responseData,encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:201,body:body) }
        let client=try await makeClient()
        let challenge=try await client.requestLifecycleApprovalChallenge(operationID:id)
        XCTAssertEqual(challenge.bindingSha256,digest)
        XCTAssertFalse(challenge.approved)
        XCTAssertFalse(challenge.authorizesApply)
    }

    func testFleetLifecycleInspectionRequestUsesExactAttemptAndPrior() async throws {
        let operation = "01234567-89ab-4cde-8123-456789abcdef"
        let attempt = "12345678-89ab-4cde-8123-456789abcdef"
        let prior = "23456789-89ab-4cde-8123-456789abcdef"
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.external-removal-inspection-request/v1","operationId":"\(operation)","targetId":"target","attemptId":"\(attempt)","replacesAttemptId":"\(prior)","writerGeneration":5,"requestedBy":"operator","requestedAt":"now","authorizesRelease":false},"status":"queued","authorizesRelease":false}
            """)
        }
        let client = try await makeClient()
        let result = try await client.requestExternalRemovalInspection(operationID:operation,attemptID:attempt,replacesID:prior)
        XCTAssertEqual(result.status,"queued")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField:"Idempotency-Key"),attempt)
        let body = try XCTUnwrap(recorder.lastBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:body) as? [String:String])
        XCTAssertEqual(json["replacesAttemptId"],prior)
    }

    func testFleetLifecycleDirectoryReturnsRequestIdentitiesAndUsesCursor() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let target = "tgt_" + String(repeating: "a", count: 64)
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/lifecycle/operations")
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, id)
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-directory/v1","items":[{"id":"\(id)","targetId":"\(target)","action":"refresh","createdAt":"2026-12-23T12:00:00Z"}],"nextCursor":""}
            """)
        }
        let client = try await makeClient()
        let page = try await client.fleetLifecycleDirectory(cursor: id)
        XCTAssertEqual(page.items.first?.id, id)
        XCTAssertEqual(page.items.first?.action, "refresh")
        XCTAssertTrue(page.nextCursor.isEmpty)
    }

    func testFleetTargetDirectoryAndCurrentReadUseAuthorityRoutes() async throws {
        let target = "tgt_" + String(repeating: "a", count: 64)
        NornURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/fleet/targets" {
                XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "snapshot_cursor")
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-target-directory/v1","items":[{"targetId":"\(target)","provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state","aliases":["environment:staging/nyc3"],"createdAt":"2026-12-23T12:00:00Z"}],"nextCursor":""}
                """)
            }
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/targets/\(target)")
            return Self.response(request, status: 200, body: """
            {"targetId":"\(target)","provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state","aliases":["environment:staging/nyc3"]}
            """)
        }
        let client = try await makeClient()
        let page = try await client.fleetTargetDirectory(cursor: "snapshot_cursor")
        XCTAssertEqual(page.items.first?.targetId, target)
        let current = try await client.fleetRegisteredTarget(id: target)
        XCTAssertEqual(current.aliases, ["environment:staging/nyc3"])
    }

    func testFleetTargetDirectoryRejectsCredentialBearingBackend() async throws {
        let target = "tgt_" + String(repeating: "a", count: 64)
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-target-directory/v1","items":[{"targetId":"\(target)","provider":"digitalocean","providerAccount":"account","stateBackend":"s3://user:secret@bucket/state","aliases":[],"createdAt":"now"}],"nextCursor":""}
            """)
        }
        let client = try await makeClient()
        do { _ = try await client.fleetTargetDirectory(cursor: ""); XCTFail("unsafe backend must be rejected") }
        catch NornClientError.invalidResponse {}
    }

    func testFleetLifecycleDirectoryRejectsMalformedEntries() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-directory/v1","items":[{"id":"bad","targetId":"bad","action":"refresh","createdAt":"now"}],"nextCursor":""}
            """)
        }
        let client = try await makeClient()
        do { _ = try await client.fleetLifecycleDirectory(cursor: ""); XCTFail("invalid directory must be rejected") }
        catch NornClientError.invalidResponse {}
    }

    func testFleetControllerPollDistinguishesEmptyAndRecorded() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: """
            {"report":null,"recency":"never_recorded","readiness":"not_checked","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let empty = try await client.fleetLifecycleControllerPoll()
        XCTAssertNil(empty.report)
        XCTAssertEqual(empty.recency, "never_recorded")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/lifecycle/execution-controller/poll")
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"report":{"schemaVersion":"norn.fleet-lifecycle-controller-poll/v1","status":"poll_failed","reportedBy":"controller","recordedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"recency":"stale","readiness":"not_checked","authorizesApply":false}
            """)
        }
        let report = try await client.fleetLifecycleControllerPoll()
        XCTAssertEqual(report.report?.status, "poll_failed")
        XCTAssertEqual(report.recency, "stale")
        XCTAssertFalse(report.authorizesApply)
    }

    func testFleetControllerPollRejectsMissingReportAndReadinessClaim() async throws {
        let client = try await makeClient()
        for body in [
            """
            {"recency":"never_recorded","readiness":"not_checked","authorizesApply":false}
            """,
            """
            {"report":null,"recency":"never_recorded","readiness":"ready","authorizesApply":false}
            """
        ] {
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
            do { _ = try await client.fleetLifecycleControllerPoll(); XCTFail("Invalid poll accepted") }
            catch { }
        }
    }

    func testFleetControllerPollDoesNotTreatMissingRouteAsEmptyReport() async throws {
        NornURLProtocol.setHandler { request in Self.response(request, status: 404, body: "{\"error\":\"route missing\"}") }
        let client = try await makeClient()
        do { _ = try await client.fleetLifecycleControllerPoll(); XCTFail("Missing route accepted") }
        catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 404) }
    }

    func testFleetLifecycleReadsUnknownEffectStart() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"abcdef","effectStart":{"status":"outcome_unknown","recordedAt":"2026-12-23T12:00:00Z","fenceGeneration":3,"authorityEpoch":2,"preflightSha256":"abc"}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.phase, "planned")
        XCTAssertEqual(record.effectStart?.status, "outcome_unknown")
        XCTAssertEqual(record.effectStart?.fenceGeneration, 3)
    }

    func testFleetLifecycleRejectsScopedTerminalWithoutReviewedAdmission() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"change","phase":"planned","revision":2,"sourceCommit":"abcdef","effectStart":{"status":"scope_verified","recordedAt":"now","fenceGeneration":3,"authorityEpoch":2,"preflightSha256":"abc"},"scopedTerminalObservation":{"recordedAt":"now","postLineage":"lineage","postSerial":2,"postBackendVersionId":"v2","postStateSha256":"state","terminalEvidenceSha256":"evidence","workloadReadiness":"not_checked","releasesFence":false}}
            """)
        }
        let client = try await makeClient()
        do {
            _ = try await client.fleetLifecycleOperation(id:id)
            XCTFail("Scoped terminal evidence without a reviewed admission must be rejected")
        } catch NornClientError.invalidResponse {}
    }

    func testFleetLifecycleReadsHistoricalWorkloadObservationWithoutEstablishingReadiness() async throws {
        let (id, operation) = try workloadObservationOperation()
        let body = String(decoding: try JSONSerialization.data(withJSONObject: operation, options: [.sortedKeys]), as: UTF8.self)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }

        let record = try await makeClient().fleetLifecycleOperation(id: id)

        XCTAssertEqual(record.workloadObservation?.observedAt, "2026-12-23T12:01:30.500Z")
        XCTAssertEqual(record.workloadObservation?.planDigest, record.plan?.digest)
        XCTAssertTrue(record.workloadObservation?.applicationRequestVerified == true)
        XCTAssertFalse(record.workloadObservation?.currentReadinessEstablished ?? true)
        XCTAssertFalse(record.workloadObservation?.authorizesApply ?? true)
        XCTAssertFalse(record.workloadObservation?.releasesFence ?? true)
    }

    func testFleetLifecycleDistinguishesAbsentAndNullWorkloadObservationAtResponseLevel() async throws {
        let (id, base) = try workloadObservationOperation()
        let client = try await makeClient()

        var absent = base
        absent.removeValue(forKey: "workloadObservation")
        let absentData = try JSONSerialization.data(withJSONObject: absent, options: [.sortedKeys])
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: String(decoding: absentData, as: UTF8.self))
        }
        let legacy = try await client.fleetLifecycleOperation(id: id)
        XCTAssertNil(legacy.workloadObservation)

        var explicitNull = base
        explicitNull["workloadObservation"] = NSNull()
        let nullData = try JSONSerialization.data(withJSONObject: explicitNull, options: [.sortedKeys])
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: String(decoding: nullData, as: UTF8.self))
        }
        do {
            _ = try await client.fleetLifecycleOperation(id: id)
            XCTFail("Explicit null workload observation was treated as absence")
        } catch NornClientError.decoding {}
    }

    func testFleetLifecycleRejectsInvalidWorkloadObservationBindingsAndAuthorityClaims() async throws {
        let (id, base) = try workloadObservationOperation()
        let mutations: [(String, Any)] = [
            ("schemaVersion", "norn.fleet-lifecycle-workload-observation/v2"),
            ("operationId", "11234567-89ab-4cde-8123-456789abcdef"),
            ("targetId", "tgt_" + String(repeating: "2", count: 64)),
            ("planDigest", String(repeating: "b", count: 64)),
            ("postStateSha256", String(repeating: "f", count: 64)),
            ("terminalEvidenceSha256", String(repeating: "b", count: 64)),
            ("contractSha256", String(repeating: "A", count: 64)),
            ("observedAt", "2026-12-23T12:00:59Z"),
            ("recordedAt", "2026-12-23T12:03:31Z"),
            ("observedAt", "2026-12-23T12:01:30.5000000001Z"),
            ("applicationRequestVerified", false),
            ("currentReadinessEstablished", true),
            ("authorizesApply", true),
            ("releasesFence", true)
        ]
        let client = try await makeClient()
        for (field, value) in mutations {
            var operation = base
            var observation = operation["workloadObservation"] as! [String: Any]
            observation[field] = value
            operation["workloadObservation"] = observation
            let data = try JSONSerialization.data(withJSONObject: operation, options: [.sortedKeys])
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self)) }
            do {
                _ = try await client.fleetLifecycleOperation(id: id)
                XCTFail("Invalid workload observation field accepted: \(field)")
            } catch NornClientError.invalidResponse {}
        }
    }

    func testFleetLifecycleRejectsMalformedWorkloadObservationShapeAtResponseLevel() async throws {
        let (id, base) = try workloadObservationOperation()
        let client = try await makeClient()
        for malformed in ["extra", "missing"] {
            var operation = base
            var observation = operation["workloadObservation"] as! [String: Any]
            if malformed == "extra" {
                observation["extra"] = false
            } else {
                observation.removeValue(forKey: "contractSha256")
            }
            operation["workloadObservation"] = observation
            let data = try JSONSerialization.data(withJSONObject: operation, options: [.sortedKeys])
            NornURLProtocol.setHandler { request in
                Self.response(request, status: 200, body: String(decoding: data, as: UTF8.self))
            }
            do {
                _ = try await client.fleetLifecycleOperation(id: id)
                XCTFail("Malformed workload observation shape accepted: \(malformed)")
            } catch NornClientError.decoding {}
        }
    }

    func testFleetLifecycleWorkloadObservationFreshnessUsesExactNanosecondBoundary() async throws {
        let (id, base) = try workloadObservationOperation()
        let client = try await makeClient()

        let boundaryData = try JSONSerialization.data(withJSONObject: base, options: [.sortedKeys])
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: String(decoding: boundaryData, as: UTF8.self))
        }
        _ = try await client.fleetLifecycleOperation(id: id)

        var tooLate = base
        var observation = tooLate["workloadObservation"] as! [String: Any]
        observation["recordedAt"] = "2026-12-23T12:03:30.500000001Z"
        tooLate["workloadObservation"] = observation
        let tooLateData = try JSONSerialization.data(withJSONObject: tooLate, options: [.sortedKeys])
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: String(decoding: tooLateData, as: UTF8.self))
        }
        do {
            _ = try await client.fleetLifecycleOperation(id: id)
            XCTFail("Observation recorded 120 seconds plus one nanosecond later was accepted")
        } catch NornClientError.invalidResponse {}
    }

    private func denialFixture() throws -> (String, [String: Any], [String: Any], [String: Any]) {
        var (id, operation) = try workloadObservationOperation()
        for key in ["approvalReview", "effectStart", "admissionObservation", "scopedTerminalObservation", "workloadObservation"] {
            operation.removeValue(forKey: key)
        }
        let selection = try XCTUnwrap(operation["approvalReviewSelection"] as? [String:Any])
        let evidence: [String:Any] = [
            "decision":"deny", "reviewRunId":200, "requestRunId":199, "sourceCommit":"source",
            "challengeSha256":try XCTUnwrap(selection["challengeSha256"]), "repositoryId":1344250967,
            "environmentId":24542354162, "reviewerId":3674118, "observedAt":"2026-12-23T12:00:01Z",
            "transcriptSha256":String(repeating:"d", count:64),
            "workflowSha256":"95971883e5e1904ae6ed00077b279d4e8c08a881a0fbfb785f9242fe45748ad7"
        ]
        let denial: [String:Any] = [
            "schemaVersion":"norn.fleet-lifecycle-approval-denial/v1", "operationId":id,
            "targetId":try XCTUnwrap(operation["targetId"]), "recordedAt":"2026-12-23T12:00:02Z",
            "authorizesApply":false, "releasesFence":false, "evidence":evidence
        ]
        return (id, operation, evidence, denial)
    }

    func testFleetLifecycleApprovalDenialIsTerminalAndBoundToSelection() async throws {
        let (id, base, evidence, denial) = try denialFixture()
        var operation = base
        let client = try await makeClient()
        for run in [200, 201] {
            var changed = denial
            changed["evidence"] = evidence.merging(["reviewRunId":run]) { _, new in new }
            operation["approvalDenial"] = changed
            let body = String(decoding: try JSONSerialization.data(withJSONObject: operation), as: UTF8.self)
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
            do {
                let record = try await client.fleetLifecycleOperation(id: id)
                XCTAssertEqual(run, 200)
                XCTAssertEqual(record.approvalDenial?.evidence.decision, "deny")
            } catch NornClientError.invalidResponse { XCTAssertEqual(run, 201) }
        }
    }

    func testFleetLifecycleDenialAttestationScope() async throws {
        let (id, base, evidence, denial) = try denialFixture()
        let backend = "contained://qualification/11111111-1111-4111-8111-111111111111"
        typealias Target = NornFleetLifecycleRecord.ApprovalChallenge.Binding.Target
        let target = Target(provider: "none", providerAccount: "isolated-loopback", stateBackend: backend)
        let digest = String(repeating: "a", count: 64)
        let signature = String(repeating: "b", count: 128)
        let suffix = ".199." + digest + "." + signature
        func decode(_ fields: [String: Any]) throws -> NornFleetLifecycleRecord.ApprovalDenial {
            let data = try JSONSerialization.data(withJSONObject: denial.merging(fields) { _, new in new })
            return try JSONDecoder().decode(NornFleetLifecycleRecord.ApprovalDenial.self, from: data)
        }
        XCTAssertThrowsError(try decode(["containedAttestation": NSNull()]))
        XCTAssertThrowsError(try decode(["unexpected": true]))
        XCTAssertThrowsError(try decode(["evidence": evidence.merging(["unexpected": true]) { _, new in new }]))
        XCTAssertFalse(try decode([:]).matches(target))
        for version in ["v1", "v2"] {
            let receipt = try decode(["containedAttestation": version + suffix])
            XCTAssertTrue(receipt.matches(target))
            XCTAssertFalse(receipt.matches(Target(provider: "none", providerAccount: "other", stateBackend: backend)))
            XCTAssertFalse(receipt.matches(Target(provider: "other", providerAccount: "isolated-loopback", stateBackend: backend)))
            for invalid in ["contained://qualification/" + id, "s3://bucket/state",
                            backend.replacingOccurrences(of: "-4111-", with: "-3111-")] {
                XCTAssertFalse(receipt.matches(Target(provider: "none", providerAccount: "isolated-loopback", stateBackend: invalid)))
            }
        }
        let valid = "v2" + suffix
        let invalidProofs = ["", "v3" + suffix, valid + ".", valid.uppercased(), String(valid.dropLast()),
                             valid.replacingOccurrences(of: "199", with: "0199"),
                             valid.replacingOccurrences(of: "199", with: "201"),
                             valid.replacingOccurrences(of: digest, with: String(repeating: "0", count: 64))]
        for proof in invalidProofs {
            XCTAssertFalse(try decode(["containedAttestation": proof]).matches(target))
        }
        var operation = base
        operation["approvalDenial"] = denial.merging(["containedAttestation": valid]) { _, new in new }
        let body = String(decoding: try JSONSerialization.data(withJSONObject: operation), as: UTF8.self)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
        let client = try await makeClient()
        do {
            _ = try await client.fleetLifecycleOperation(id: id)
            XCTFail("Generic targets must reject contained attestations")
        } catch NornClientError.invalidResponse {}
    }

    private func workloadObservationOperation() throws -> (String, [String: Any]) {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let target = "tgt_" + String(repeating: "1", count: 64)
        let attempt = "11111111-1111-4111-8111-111111111111"
        let planDigest = String(repeating: "a", count: 64)
        let postState = String(repeating: "b", count: 64)
        let terminalEvidence = String(repeating: "c", count: 64)
        let plan: [String: Any] = [
            "digest": planDigest, "account": "account", "sourceCommit": "source",
            "databaseScopeSha256": String(repeating: "9", count: 64), "resourceReviewSha256": String(repeating: "8", count: 64),
            "state": ["absent": true, "lineage": "", "serial": 0, "backendVersion": "", "snapshotSha256": ""]
        ]
        let binding: [String: Any] = [
            "schemaVersion": "norn.fleet-lifecycle-approval-binding/v1", "operationId": id, "targetId": target,
            "target": ["provider": "digitalocean", "providerAccount": "account", "stateBackend": "s3://bucket/state"],
            "action": "install", "sourceCommit": "source", "planRunId": 123, "verificationAttemptId": attempt, "plan": plan
        ]
        let bindingData = try JSONSerialization.data(withJSONObject: binding, options: [.sortedKeys])
        let bindingJSON = String(decoding: bindingData, as: UTF8.self)
        let challenge = SHA256.hash(data: bindingData).map { String(format: "%02x", $0) }.joined()
        let workload: [String: Any] = [
            "schemaVersion": "norn.fleet-lifecycle-workload-observation/v1", "operationId": id, "targetId": target,
            "planDigest": planDigest, "postStateSha256": postState, "terminalEvidenceSha256": terminalEvidence,
            "contractSha256": String(repeating: "d", count: 64), "observationSha256": String(repeating: "e", count: 64),
            "nonceSha256": String(repeating: "f", count: 64), "responseSha256": String(repeating: "0", count: 64),
            "observedAt": "2026-12-23T12:01:30.500Z", "recordedAt": "2026-12-23T12:03:30.500Z",
            "applicationRequestVerified": true, "currentReadinessEstablished": false, "authorizesApply": false, "releasesFence": false
        ]
        return (id, [
            "schemaVersion": "norn.fleet-lifecycle-operation/v1", "id": id, "targetId": target, "action": "install",
            "phase": "planned", "revision": 2, "sourceCommit": "source", "plan": plan,
            "planSelection": ["schemaVersion": "norn.fleet-lifecycle-plan-selection/v1", "operationId": id, "targetId": target, "action": "install", "sourceCommit": "source", "planRunId": 123, "requestedBy": "operator", "requestedAt": "2026-12-23T11:59:00Z", "authorizesApply": false],
            "planVerification": ["request": ["schemaVersion": "norn.fleet-lifecycle-plan-verification-request/v1", "operationId": id, "targetId": target, "planRunId": 123, "requestedBy": "operator", "requestedAt": "2026-12-23T11:59:01Z", "authorizesApply": false], "claim": ["schemaVersion": "norn.fleet-lifecycle-plan-verification-claim/v1", "operationId": id, "planRunId": 123, "attemptId": attempt, "generation": 1, "claimedBy": "verifier", "claimedAt": "2026-12-23T11:59:02Z", "authorizesApply": false], "status": "review_recorded", "authorizesApply": false],
            "lifecyclePlanReview": ["schemaVersion": "norn.fleet-lifecycle-plan-review/v1", "reviewSha256": String(repeating: "8", count: 64), "action": "install", "planRunId": 123, "verificationAttemptId": attempt, "outcome": "no_changes", "resources": [], "outputs": [], "databaseAddresses": []],
            "approvalChallenge": ["schemaVersion": "norn.fleet-lifecycle-approval-challenge/v1", "binding": binding, "bindingJson": bindingJSON, "bindingSha256": challenge, "requestedBy": "operator", "requestedAt": "2026-12-23T11:59:03Z", "requiresFreshStateVerification": true, "approved": false, "authorizesApply": false],
            "approvalReviewSelection": ["schemaVersion": "norn.fleet-lifecycle-approval-review-selection/v1", "operationId": id, "targetId": target, "challengeSha256": challenge, "reviewRunId": 200, "replacesReviewRunId": 0, "requestedBy": "operator", "requestedAt": "2026-12-23T11:59:04Z", "authorizesApply": false],
            "approvalReview": ["challengeSha256": challenge, "reviewRunId": 200, "githubRunUrl": "https://github.com/antiartificial/norn-fleet/actions/runs/200", "observedAt": "2026-12-23T12:00:00Z", "recordedAt": "2026-12-23T12:00:01Z", "requiresFreshStateVerification": true, "authorizesApply": false],
            "admissionObservation": ["recordedAt": "2026-12-23T12:00:02Z", "journalAdmittedAt": "2026-12-23T12:00:02Z", "journalExpiresAt": "2026-12-23T12:10:00Z", "observedAt": "2026-12-23T12:00:02Z", "writerGeneration": 3, "backendFenceHeldAtObservation": true, "expired": false, "authorizesApply": false],
            "effectStart": ["status": "scope_verified", "recordedAt": "2026-12-23T12:00:03Z", "fenceGeneration": 3, "authorityEpoch": 2, "preflightSha256": "abc"],
            "scopedTerminalObservation": ["recordedAt": "2026-12-23T12:01:00Z", "postLineage": "lineage", "postSerial": 2, "postBackendVersionId": "v2", "postStateSha256": postState, "terminalEvidenceSha256": terminalEvidence, "workloadReadiness": "not_checked", "releasesFence": false],
            "workloadObservation": workload
        ])
    }

    func testFleetLifecycleTerminalEvidenceIsCompleteOrLegacy() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let first = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
        let cases: [(String, Bool)] = [
            ("", true),
            (",\"postVersion\":4,\"firstProviderZeroSha256\":\"\(first)\",\"secondProviderZeroSha256\":\"\(second)\"", true),
            (",\"postVersion\":4", false),
            (",\"postVersion\":4,\"firstProviderZeroSha256\":\"\(first)\",\"secondProviderZeroSha256\":\"\(first)\"", false),
            (",\"postVersion\":0,\"firstProviderZeroSha256\":\"\(first)\",\"secondProviderZeroSha256\":\"\(second)\"", false)
        ]
        let client = try await makeClient()
        for (fields, valid) in cases {
            NornURLProtocol.setHandler { request in
                Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"source","effectStart":{"status":"poststate_verified","recordedAt":"now","fenceGeneration":3,"authorityEpoch":2,"preflightSha256":"abc"},"terminalObservation":{"recordedAt":"now","postLineage":"lineage","postSerial":4,"postBackendVersionId":"v2","postStateSha256":"state","terminalEvidenceSha256":"evidence","receiptReleasesFence":false,"protectedDestroyPerformed":false\(fields)}}
                """)
            }
            do {
                let result = try await client.fleetLifecycleOperation(id: id)
                XCTAssertTrue(valid)
                if !fields.isEmpty { XCTAssertEqual(result.terminalObservation?.firstProviderZeroSha256, first) }
            } catch NornClientError.invalidResponse {
                XCTAssertFalse(valid)
            }
        }
    }

    func testFleetLifecycleReadsVerifiedPoststateWithoutFenceRelease() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"abcdef","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}},"planReview":{"schemaVersion":"norn.external-removal-plan-review/v1","reviewSha256":"review","resources":[{"address":"database.main","type":"digitalocean_database_cluster","id":"db-1","change":"state_forget_external_absence"}],"outputs":[{"name":"password","sensitive":true}],"databaseAddresses":["database.main"]},"reservationObservation":{"status":"held","observedAt":"2026-12-23T12:00:00Z","fenceGeneration":3,"authorityEpoch":2,"authorizesApply":false},"approvalObservation":{"recordedAt":"2026-12-23T12:00:00Z","expiresAt":"2026-12-23T12:01:00Z","githubRunUrl":"https://github.com/antiartificial/norn-fleet/actions/runs/123","ownerApprovalSha256":"owner","githubReviewSha256":"review","expired":true,"authorizesApply":false},"effectStart":{"status":"poststate_verified","recordedAt":"2026-12-23T12:00:00Z","fenceGeneration":3,"authorityEpoch":2,"preflightSha256":"abc"},"terminalObservation":{"recordedAt":"2026-12-23T12:01:00Z","postLineage":"lineage","postSerial":4,"postBackendVersionId":"version","postStateSha256":"state","terminalEvidenceSha256":"evidence","receiptReleasesFence":false,"protectedDestroyPerformed":false},"backendObservation":{"recordedAt":"2026-12-23T12:03:00Z","journalCompletedAt":"2026-12-23T12:02:00Z","writerGeneration":5,"backendFenceHeldAtObservation":true,"receiptReleasesFence":false},"releasePreflightObservation":{"attemptId":"01234567-89ab-4cde-8123-456789abcdef","observedAt":"2026-12-23T12:04:00Z","recordedAt":"2026-12-23T12:04:01Z","writerGeneration":5,"executorIsolatedAtObservation":true,"writerKeyAbsentAtObservation":true,"nativeLockAbsentAtObservation":true,"backendFenceHeldAtObservation":true,"targetFenceHeldAtObservation":true,"credentialsRevoked":false,"authorizesRelease":false},"handoffObservation":{"inspectionAttemptId":"01234567-89ab-4cde-8123-456789abcdef","handoffAttemptId":"11234567-89ab-4cde-8123-456789abcdef","handoffIntentSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","observedAt":"2026-12-23T12:05:00Z","recordedAt":"2026-12-23T12:05:01Z","writerGeneration":5,"backendFenceHeldAtObservation":true,"authorizesRelease":false,"authorizesApply":false}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.effectStart?.status, "poststate_verified")
        XCTAssertEqual(record.terminalObservation?.postSerial, 4)
        XCTAssertEqual(record.terminalObservation?.receiptReleasesFence, false)
        XCTAssertEqual(record.reservationObservation?.status, "held")
        XCTAssertEqual(record.approvalObservation?.expired, true)
        XCTAssertEqual(record.planReview?.resources.first?.id, "db-1")
        XCTAssertEqual(record.planReview?.outputs.first?.sensitive, true)
        XCTAssertEqual(record.backendObservation?.writerGeneration, 5)
        XCTAssertEqual(record.backendObservation?.backendFenceHeldAtObservation, true)
        XCTAssertEqual(record.releasePreflightObservation?.authorizesRelease, false)
        XCTAssertEqual(record.releasePreflightObservation?.writerGeneration, 5)
        XCTAssertEqual(record.handoffObservation?.writerGeneration, 5)
        XCTAssertEqual(record.handoffObservation?.authorizesRelease, false)
        XCTAssertEqual(record.handoffObservation?.authorizesApply, false)
    }

    func testFleetLifecycleReadsRetainedApprovalRequest() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let digest = String(repeating: "a", count: 64)
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}},"planReview":{"schemaVersion":"norn.external-removal-plan-review/v1","reviewSha256":"review","resources":[{"address":"droplet.a","type":"digitalocean_droplet","id":"1","change":"state_forget_external_absence"}],"outputs":[],"databaseAddresses":[]},"approvalRequest":{"schemaVersion":"norn.external-removal-approval-request/v1","operationId":"\(id)","binding":{"operationId":"\(id)","targetId":"target","planBinarySHA256":"plan","hostId":"host","invocationId":"run","spacesWriterKeySHA256":"\(digest)"},"approvalBindingSHA256":"\(digest)","recordedAt":"2026-12-23T12:00:00Z","authorizesApply":false,"requiresFreshVerification":true},"admissionObservation":{"recordedAt":"2026-12-23T12:00:01Z","journalAdmittedAt":"2026-12-23T12:00:00Z","journalExpiresAt":"2026-12-23T12:05:00Z","observedAt":"2026-12-23T12:00:01Z","writerGeneration":3,"backendFenceHeldAtObservation":true,"expired":true,"authorizesApply":false}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.approvalRequest?.approvalBindingSHA256, digest)
        XCTAssertEqual(record.approvalRequest?.binding.spacesWriterKeySHA256, digest)
        XCTAssertEqual(record.approvalRequest?.requiresFreshVerification, true)
        XCTAssertEqual(record.admissionObservation?.expired, true)
        XCTAssertEqual(record.admissionObservation?.backendFenceHeldAtObservation, true)
    }

    func testFleetLifecycleTopologyDetailsRejectUnsafeFields() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        for field in ["size", "user_data"] {
            let resource: [String: Any] = ["address": "node.main", "type": "digitalocean_droplet", "change": "update", "beforeId": "1", "afterId": "1", "topologyDetails": [["field": field, "beforeJson": "\"small\"", "afterJson": "\"large\""]]]
            let payload: [String: Any] = ["schemaVersion": "norn.fleet-lifecycle-operation/v1", "id": id, "targetId": "target", "action": "change", "phase": "planned", "revision": 2, "sourceCommit": "source",
                "plan": ["digest": "plan", "account": "account", "resourceReviewSha256": "review", "state": ["lineage": "lineage", "serial": 1, "backendVersion": "v1"]],
                "planSelection": ["schemaVersion": "norn.fleet-lifecycle-plan-selection/v1", "operationId": id, "targetId": "target", "action": "change", "sourceCommit": "source", "planRunId": 123, "requestedBy": "operator", "requestedAt": "now", "authorizesApply": false],
                "lifecyclePlanReview": ["schemaVersion": "norn.fleet-lifecycle-plan-review/v1", "reviewSha256": "review", "action": "change", "planRunId": 123, "outcome": "changes", "resources": [resource], "outputs": [], "databaseAddresses": []]]
            let body = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
            let client = try await makeClient()
            do {
                let record = try await client.fleetLifecycleOperation(id: id)
                XCTAssertEqual(field, "size")
                XCTAssertEqual(record.lifecyclePlanReview?.resources.first?.topologyDetails?.first?.afterJson, "\"large\"")
            } catch {
                XCTAssertEqual(field, "user_data")
                XCTAssertEqual(error as? NornClientError, .invalidResponse)
            }
        }
    }

    func testFleetLifecycleReadsReviewedNoOpRefresh() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let manifest = String(repeating: "c", count: 64)
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"refresh","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","sourceManifestSha256":"\(manifest)","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}},"planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"refresh","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"lifecyclePlanReview":{"schemaVersion":"norn.fleet-lifecycle-plan-review/v1","reviewSha256":"review","action":"refresh","planRunId":123,"outcome":"no_changes","resources":[],"outputs":[],"databaseAddresses":[]}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.plan?.sourceManifestSha256, manifest)
        XCTAssertEqual(record.lifecyclePlanReview?.outcome, "no_changes")
        XCTAssertNil(record.effectStart)
    }

    func testFleetLifecycleTeardownOverlayIsReadableButCannotRequestExecution() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let digest = String(repeating: "d", count: 64)
        let operationJSON = """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"teardown","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","sourceManifestSha256":"\(digest)","teardownOverlaySha256":"\(digest)","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}}}
        """
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            return Self.response(request, status: 200, body: operationJSON)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.plan?.teardownOverlaySha256, digest)
        do { _ = try await client.requestLifecycleExecution(operation: record); XCTFail("unqualified overlay accepted") }
        catch { XCTAssertEqual(recorder.requestCount, 1) }
    }

    func testFleetLifecyclePlanLaunchRequiresCanonicalRunID() {
        for text in ["", "0", "00123", "+1", " 123", "9007199254740992"] {
            XCTAssertNil(LifecycleRunDraftKey.runID(text))
        }
        XCTAssertEqual(LifecycleRunDraftKey.runID("123"), 123)
    }

    func testFleetLifecycleReadsUnconfirmedPlanLaunch() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let attempt = "11111111-1111-4111-8111-111111111111"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"refresh","phase":"requested","revision":1,"sourceCommit":"source","planLaunch":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-request/v1","operationId":"\(id)","targetId":"target","action":"refresh","sourceCommit":"source","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-claim/v1","operationId":"\(id)","attemptId":"\(attempt)","claimedBy":"controller","claimedAt":"now","authorizesApply":false},"status":"dispatch_unconfirmed","authorizesApply":false}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertNil(LifecycleRunDraftKey(record, authority: "local", context: nil).reported)
        XCTAssertEqual(record.planLaunch?.status, "dispatch_unconfirmed")
        XCTAssertEqual(record.planLaunch?.claim?.attemptId, attempt)
        XCTAssertEqual(record.planLaunch?.authorizesApply, false)
    }

    func testFleetLifecycleReadsUnverifiedLauncherReport() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let attempt = "11111111-1111-4111-8111-111111111111"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"refresh","phase":"requested","revision":1,"sourceCommit":"source","planLaunch":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-request/v1","operationId":"\(id)","targetId":"target","action":"refresh","sourceCommit":"source","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-claim/v1","operationId":"\(id)","attemptId":"\(attempt)","claimedBy":"controller","claimedAt":"now","authorizesApply":false},"report":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-report/v1","operationId":"\(id)","attemptId":"\(attempt)","runId":123,"reportedBy":"controller","reportedAt":"now","independentlyVerified":false,"authorizesApply":false},"status":"dispatch_reported","authorizesApply":false}}
            """)
        }
        let record = try await makeClient().fleetLifecycleOperation(id: id)
        let key = LifecycleRunDraftKey(record, authority: "local", context: nil)
        XCTAssertEqual(key.reported, 123)
        XCTAssertEqual(key.attempt, attempt)
        XCTAssertNotEqual(key, LifecycleRunDraftKey(record, authority: "different", context: nil))
        XCTAssertNil(record.planSelection)
        XCTAssertEqual(record.planLaunch?.report?.runId, 123)
        XCTAssertEqual(record.planLaunch?.report?.independentlyVerified, false)
    }

    func testFleetLifecycleExecutionRequestIsBoundAndNonAuthorizing() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let challenge = String(repeating: "a", count: 64)
        let plan = """
        {"digest":"plan","account":"account","sourceManifestSha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}}
        """
        let operationJSON = """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"refresh","phase":"planned","revision":2,"sourceCommit":"source","plan":\(plan),"approvalChallenge":{"schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1","binding":{"schemaVersion":"norn.fleet-lifecycle-approval-binding/v1","operationId":"\(id)","targetId":"target","target":{"provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state"},"action":"refresh","sourceCommit":"source","planRunId":123,"verificationAttemptId":"11111111-1111-4111-8111-111111111111","plan":\(plan)},"bindingJson":"{}","bindingSha256":"\(challenge)","requestedBy":"operator","requestedAt":"now","requiresFreshStateVerification":true,"approved":false,"authorizesApply":false},"approvalReviewSelection":{"schemaVersion":"norn.fleet-lifecycle-approval-review-selection/v1","operationId":"\(id)","targetId":"target","challengeSha256":"\(challenge)","reviewRunId":200,"replacesReviewRunId":0,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"approvalReview":{"challengeSha256":"\(challenge)","reviewRunId":200,"githubRunUrl":"https://github.com/antiartificial/norn-fleet/actions/runs/200","observedAt":"now","recordedAt":"now","requiresFreshStateVerification":true,"authorizesApply":false}}
        """
        let operation = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(operationJSON.utf8))
        let result = """
        {"request":{"schemaVersion":"norn.fleet-lifecycle-execution-request/v1","operationId":"\(id)","targetId":"target","action":"refresh","planDigest":"plan","challengeSha256":"\(challenge)","reviewRunId":200,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"queued","reviewCurrent":true,"authorizesApply":false}
        """
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/lifecycle/operations/\(id)/execution-request")
            return Self.response(request, status: 201, body: result)
        }
        let client = try await makeClient()
        let request = try await client.requestLifecycleExecution(operation: operation)
        XCTAssertEqual(request.status, "queued")
        XCTAssertFalse(request.authorizesApply)
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 201, body: result.replacingOccurrences(of: "\"planDigest\":\"plan\"", with: "\"planDigest\":\"different\""))
        }
        do { _ = try await client.requestLifecycleExecution(operation: operation); XCTFail("different plan accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 201, body: result.replacingOccurrences(of: "\"authorizesApply\":false}", with: "\"authorizesApply\":true}"))
        }
        do { _ = try await client.requestLifecycleExecution(operation: operation); XCTFail("authorizing response accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        NornURLProtocol.setHandler { request in
            let stale = result.replacingOccurrences(of: "\"reviewRunId\":200", with: "\"reviewRunId\":201")
                .replacingOccurrences(of: "\"status\":\"queued\",\"reviewCurrent\":true", with: "\"status\":\"review_superseded\",\"reviewCurrent\":false")
            return Self.response(request, status: 201, body: stale)
        }
        do { _ = try await client.requestLifecycleExecution(operation: operation); XCTFail("different review accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            throw URLError(.timedOut)
        }
        do { _ = try await client.requestLifecycleExecution(operation: operation); XCTFail("lost response accepted") }
        catch { XCTAssertEqual(recorder.requestCount, 1) }
        let overlayJSON = operationJSON.replacingOccurrences(of: #""action":"refresh""#, with: #""action":"teardown""#)
            .replacingOccurrences(of: #""sourceManifestSha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc""#, with: #""sourceManifestSha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","teardownOverlaySha256":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd""#)
        let overlay = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(overlayJSON.utf8))
        let overlayRecorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            overlayRecorder.record(request, body: nil)
            return Self.response(request, status: 201, body: result)
        }
        do { _ = try await client.requestLifecycleExecution(operation: overlay); XCTFail("unqualified overlay accepted") }
        catch { XCTAssertEqual(overlayRecorder.requestCount, 0) }
        let legacyJSON = operationJSON.replacingOccurrences(of: #","sourceManifestSha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc""#, with: "")
        let legacy = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(legacyJSON.utf8))
        let legacyRecorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            legacyRecorder.record(request, body: nil)
            return Self.response(request, status: 201, body: result)
        }
        do { _ = try await client.requestLifecycleExecution(operation: legacy); XCTFail("legacy review accepted") }
        catch { XCTAssertEqual(legacyRecorder.requestCount, 0) }
    }

    func testExternalRemovalExecutionRequestAndDispatchStayNonAuthorizing() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef", holder = "12345678-89ab-4cde-8123-456789abcdef"
        let digest = String(repeating: "a", count: 64)
        let operationJSON = """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}},"planReview":{"schemaVersion":"norn.external-removal-plan-review/v1","reviewSha256":"review","resources":[{"address":"droplet.a","type":"digitalocean_droplet","id":"1","change":"state_forget_external_absence"}],"outputs":[],"databaseAddresses":[]},"approvalRequest":{"schemaVersion":"norn.external-removal-approval-request/v1","operationId":"\(id)","binding":{"operationId":"\(id)","targetId":"target","planBinarySHA256":"plan","hostId":"host","invocationId":"run","sourceManifestSHA256":"\(digest)"},"approvalBindingSHA256":"\(digest)","recordedAt":"now","authorizesApply":false,"requiresFreshVerification":true},"admissionObservation":{"recordedAt":"now","journalAdmittedAt":"now","journalExpiresAt":"later","observedAt":"now","writerGeneration":5,"backendFenceHeldAtObservation":true,"expired":false,"authorizesApply":false},"reservationObservation":{"status":"held","observedAt":"now","fenceGeneration":3,"authorityEpoch":2,"authorizesApply":false}}
        """
        let operation = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(operationJSON.utf8))
        let result = """
        {"schemaVersion":"norn.external-removal-execution-request/v1","operationId":"\(id)","targetId":"target","planDigest":"plan","bindingSha256":"\(digest)","writerGeneration":5,"writerHolder":"\(holder)","requestedBy":"operator","requestedAt":"now","authorizesApply":false}
        """
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/lifecycle/operations/\(id)/external-removal-execution-request")
            return Self.response(request, status: 201, body: result)
        }
        let client = try await makeClient()
        let request = try await client.requestExternalRemovalExecution(operation: operation)
        XCTAssertEqual(request.writerGeneration, 5)
        XCTAssertFalse(request.authorizesApply)
        let queuedJSON = String(operationJSON.dropLast()) + ",\"externalRemovalExecutionRequest\":\(result)}"
        let queued = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(queuedJSON.utf8))
        let withdrawal = """
        {"schemaVersion":"norn.external-removal-execution-withdrawal/v1","operationId":"\(id)","targetId":"target","planDigest":"plan","bindingSha256":"\(digest)","writerGeneration":5,"writerHolder":"\(holder)","withdrawnBy":"operator","withdrawnAt":"now","authorizesApply":false,"releasesFence":false}
        """
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/external-removal-execution-request/withdraw") == true)
            return Self.response(request,status:201,body:withdrawal)
        }
        let withdrawn = try await client.withdrawExternalRemovalExecution(operation:queued)
        XCTAssertFalse(withdrawn.releasesFence)
        NornURLProtocol.setHandler { request in Self.response(request,status:201,body:withdrawal.replacingOccurrences(of:"\"writerGeneration\":5",with:"\"writerGeneration\":6")) }
        do { _ = try await client.withdrawExternalRemovalExecution(operation:queued); XCTFail("different writer accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        let legacyJSON = operationJSON.replacingOccurrences(of: ",\"sourceManifestSHA256\":\"\(digest)\"", with: "")
        let legacy = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(legacyJSON.utf8))
        let legacyRecorder = RequestRecorder()
        NornURLProtocol.setHandler { request in legacyRecorder.record(request, body: nil); return Self.response(request, status: 201, body: result) }
        do { _ = try await client.requestExternalRemovalExecution(operation: legacy); XCTFail("historical review sent without manifest") }
        catch { XCTAssertEqual(legacyRecorder.requestCount, 0) }
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 201, body: result.replacingOccurrences(of: "\"writerGeneration\":5", with: "\"writerGeneration\":6"))
        }
        do { _ = try await client.requestExternalRemovalExecution(operation: operation); XCTFail("different generation accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in recorder.record(request, body: nil); throw URLError(.timedOut) }
        do { _ = try await client.requestExternalRemovalExecution(operation: operation); XCTFail("lost response accepted") }
        catch { XCTAssertEqual(recorder.requestCount, 1) }
        let dispatch = """
        {"schemaVersion":"norn.external-removal-execution-dispatch/v1","operationId":"\(id)","targetId":"target","planDigest":"plan","bindingSha256":"\(digest)","writerGeneration":5,"writerHolder":"\(holder)","dispatchId":"\(id)","recordedBy":"verifier","recordedAt":"now","deliveryConfirmed":false,"authorizesApply":false}
        """
        let preflight = """
        {"schemaVersion":"norn.external-removal-execution-preflight/v1","operationId":"\(id)","targetId":"target","bindingSha256":"\(digest)","writerGeneration":5,"code":"containment_unavailable","reportedBy":"verifier","recordedAt":"now","authorizesApply":false}
        """
        let reopened = String(operationJSON.dropLast()) + ",\"externalRemovalExecutionRequest\":\(result),\"externalRemovalExecutionDispatch\":\(dispatch),\"externalRemovalExecutionPreflight\":\(preflight)}"
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: reopened) }
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.externalRemovalExecutionDispatch?.deliveryConfirmed, false)
        XCTAssertEqual(record.externalRemovalExecutionPreflight?.code, "containment_unavailable")
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: reopened.replacingOccurrences(of: "\"deliveryConfirmed\":false", with: "\"deliveryConfirmed\":true"))
        }
        do { _ = try await client.fleetLifecycleOperation(id: id); XCTFail("claimed delivery accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: reopened.replacingOccurrences(of: "\"code\":\"containment_unavailable\"", with: "\"code\":\"unknown\""))
        }
        do { _ = try await client.fleetLifecycleOperation(id: id); XCTFail("unknown diagnostic accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
    }

    func testFleetLifecycleReadsBoundHistoricalExecutionPreflight() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef", attempt = "11111111-1111-4111-8111-111111111111"
        let plan: [String: Any] = ["digest":"plan", "account":"account", "sourceCommit":"source", "databaseScopeSha256":"scope", "resourceReviewSha256":"review", "state":["lineage":"lineage", "serial":1, "backendVersion":"v1", "snapshotSha256":"state"]]
        let binding: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-approval-binding/v1", "operationId":id, "targetId":"target", "target":["provider":"digitalocean", "providerAccount":"account", "stateBackend":"s3://bucket/state"], "action":"refresh", "sourceCommit":"source", "planRunId":123, "verificationAttemptId":attempt, "plan":plan]
        let bytes = try JSONSerialization.data(withJSONObject:binding,options:[.sortedKeys])
        let digest = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let bindingJSON = try XCTUnwrap(String(data:bytes,encoding:.utf8))
        let request: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-execution-request/v1", "operationId":id, "targetId":"target", "action":"refresh", "planDigest":"plan", "challengeSha256":digest, "reviewRunId":200, "requestedBy":"operator", "requestedAt":"now", "authorizesApply":false]
        let verification: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1", "operationId":id, "targetId":"target", "planRunId":123, "requestedBy":"operator", "requestedAt":"now", "authorizesApply":false]
        var operation: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":id, "targetId":"target", "action":"refresh", "phase":"planned", "revision":2, "sourceCommit":"source", "plan":plan,
            "planSelection":["schemaVersion":"norn.fleet-lifecycle-plan-selection/v1", "operationId":id, "targetId":"target", "action":"refresh", "sourceCommit":"source", "planRunId":123, "requestedBy":"operator", "requestedAt":"now", "authorizesApply":false],
            "planVerification":["request":verification, "claim":["schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1", "operationId":id, "planRunId":123, "attemptId":attempt, "generation":1, "claimedBy":"verifier", "claimedAt":"now", "authorizesApply":false], "status":"review_recorded", "authorizesApply":false],
            "lifecyclePlanReview":["schemaVersion":"norn.fleet-lifecycle-plan-review/v1", "reviewSha256":"review", "action":"refresh", "planRunId":123, "verificationAttemptId":attempt, "outcome":"no_changes", "resources":[], "outputs":[], "databaseAddresses":[]],
            "approvalChallenge":["schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1", "binding":binding, "bindingJson":bindingJSON, "bindingSha256":digest, "requestedBy":"operator", "requestedAt":"now", "requiresFreshStateVerification":true, "approved":false, "authorizesApply":false],
            "approvalReviewSelection":["schemaVersion":"norn.fleet-lifecycle-approval-review-selection/v1", "operationId":id, "targetId":"target", "challengeSha256":digest, "reviewRunId":200, "replacesReviewRunId":0, "requestedBy":"operator", "requestedAt":"now", "authorizesApply":false],
            "approvalReview":["challengeSha256":digest, "reviewRunId":200, "githubRunUrl":"https://github.com/antiartificial/norn-fleet/actions/runs/200", "observedAt":"now", "recordedAt":"now", "requiresFreshStateVerification":true, "authorizesApply":false],
            "executionRequest":["request":request, "status":"queued", "reviewCurrent":true, "authorizesApply":false]]
        let diagnostic: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-execution-preflight/v1", "operationId":id, "targetId":"target", "challengeSha256":digest, "reviewRunId":200, "code":"state_unconfirmed", "reportedBy":"controller", "recordedAt":"now", "authorizesApply":false]
        operation["executionPreflight"] = diagnostic
        operation["progress"] = ["schemaVersion":"norn.fleet-lifecycle-progress/v1", "code":"execution_queued", "message":"The execution request is queued. Current controller readiness is unconfirmed.", "authorizesApply":false, "releasesFence":false]
        let body = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:body) }
        let client = try await makeClient()
        let read = try await client.fleetLifecycleOperation(id:id)
        XCTAssertEqual(read.executionPreflight?.code,"state_unconfirmed")
        XCTAssertEqual(read.progress?.code,"execution_queued")
        var invalidProgress = operation
        invalidProgress["progress"] = ["schemaVersion":"norn.fleet-lifecycle-progress/v1", "code":"execution_queued", "message":"unsafe", "authorizesApply":true, "releasesFence":false]
        let invalidProgressBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:invalidProgress),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:invalidProgressBody) }
        do { _ = try await client.fleetLifecycleOperation(id:id); XCTFail("authorizing progress accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        invalidProgress["progress"] = ["schemaVersion":"norn.fleet-lifecycle-progress/v1", "code":"execution_queued", "message":"unsafe", "authorizesApply":false, "releasesFence":true]
        let releaseProgressBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:invalidProgress),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:releaseProgressBody) }
        do { _ = try await client.fleetLifecycleOperation(id:id); XCTFail("fence-releasing progress accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        let withdrawal: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-execution-withdrawal/v1", "operationId":id, "targetId":"target", "challengeSha256":digest, "reviewRunId":200, "withdrawnBy":"operator", "withdrawnAt":"now", "authorizesApply":false]
        let withdrawn: [String: Any] = ["request":request, "withdrawal":withdrawal, "status":"withdrawn", "reviewCurrent":true, "authorizesApply":false]
        let withdrawnBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:withdrawn),encoding:.utf8))
        NornURLProtocol.setHandler { req in
            XCTAssertEqual(req.httpMethod,"POST")
            XCTAssertTrue(req.url?.path.hasSuffix("/execution-request/withdraw") == true)
            return Self.response(req,status:201,body:withdrawnBody)
        }
        let receipt = try await client.withdrawLifecycleExecution(operation:read)
        XCTAssertEqual(receipt.status,"withdrawn")
        var forged = withdrawal; forged["targetId"] = "different"
        let forgedBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:["request":request,"withdrawal":forged,"status":"withdrawn","reviewCurrent":true,"authorizesApply":false]),encoding:.utf8))
        NornURLProtocol.setHandler { req in Self.response(req,status:201,body:forgedBody) }
        do { _ = try await client.withdrawLifecycleExecution(operation:read); XCTFail("different withdrawal target accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        let claim: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-execution-claim/v1", "operationId":id, "attemptId":attempt, "claimedBy":"verifier", "claimedAt":"now", "authorizesApply":false]
        operation["executionRequest"] = ["request":request, "claim":claim, "status":"dispatch_unconfirmed", "reviewCurrent":true, "authorizesApply":false]
        let claimedBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { req in Self.response(req,status:200,body:claimedBody) }
        let claimed = try await client.fleetLifecycleOperation(id:id)
        var retirement = withdrawal; retirement["retiredClaimSha256"] = String(repeating:"d",count:64)
        let retired: [String: Any] = ["request":request,"retiredClaim":claim,"withdrawal":retirement,"status":"withdrawn","reviewCurrent":true,"authorizesApply":false]
        let retiredBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:retired),encoding:.utf8))
        NornURLProtocol.setHandler { req in
            XCTAssertEqual(req.httpMethod,"POST")
            XCTAssertTrue(req.url?.path.hasSuffix("/execution-request/retire-claim") == true)
            return Self.response(req,status:201,body:retiredBody)
        }
        let retiredReceipt = try await client.retireLifecycleExecutionClaim(operation:claimed)
        XCTAssertEqual(retiredReceipt.retiredClaim?.attemptId,attempt)
        var forgedClaim = claim; forgedClaim["attemptId"] = "22222222-2222-4222-8222-222222222222"
        let forgedRetirement = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:["request":request,"retiredClaim":forgedClaim,"withdrawal":retirement,"status":"withdrawn","reviewCurrent":true,"authorizesApply":false]),encoding:.utf8))
        NornURLProtocol.setHandler { req in Self.response(req,status:201,body:forgedRetirement) }
        do { _ = try await client.retireLifecycleExecutionClaim(operation:claimed); XCTFail("different retired claim accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        operation["executionRequest"] = ["request":request, "status":"queued", "reviewCurrent":true, "authorizesApply":false]
        var isolation = diagnostic; isolation["code"] = "isolation_unconfirmed"; operation["executionPreflight"] = isolation
        let isolationBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:isolationBody) }
        let isolated = try await client.fleetLifecycleOperation(id:id)
        XCTAssertEqual(isolated.executionPreflight?.code,"isolation_unconfirmed")
        for code in ["containment_unavailable", "containment_unconfirmed"] {
            var containment = diagnostic; containment["code"] = "isolation_unconfirmed"; containment["detail"] = code; operation["executionPreflight"] = containment
            let containmentBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
            NornURLProtocol.setHandler { request in Self.response(request,status:200,body:containmentBody) }
            let containmentRead = try await client.fleetLifecycleOperation(id:id)
            XCTAssertEqual(containmentRead.executionPreflight?.code,"isolation_unconfirmed")
            XCTAssertEqual(containmentRead.executionPreflight?.detail,code)
        }
        var mismatched = diagnostic; mismatched["detail"] = "containment_unavailable"; operation["executionPreflight"] = mismatched
        let mismatchedBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:mismatchedBody) }
        do { _ = try await client.fleetLifecycleOperation(id:id); XCTFail("mismatched containment detail accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
        var protected = diagnostic; protected["code"] = "protected_scope_unconfirmed"; operation["executionPreflight"] = protected
        let protectedBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:protectedBody) }
        let protectedRead = try await client.fleetLifecycleOperation(id:id)
        XCTAssertEqual(protectedRead.executionPreflight?.code,"protected_scope_unconfirmed")
        for detail in ["load_balancer_vpc_unknown", "load_balancer_vpc_protected"] {
            protected["detail"] = detail; operation["executionPreflight"] = protected
            let detailBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
            NornURLProtocol.setHandler { request in Self.response(request,status:200,body:detailBody) }
            let detailRead = try await client.fleetLifecycleOperation(id:id)
            XCTAssertEqual(detailRead.executionPreflight?.detail,detail)
        }
        var notReady = diagnostic; notReady["code"] = "executor_not_ready"; operation["executionPreflight"] = notReady
        let notReadyBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:notReadyBody) }
        let notReadyRead = try await client.fleetLifecycleOperation(id:id)
        XCTAssertEqual(notReadyRead.executionPreflight?.code,"executor_not_ready")
        var invalid = diagnostic; invalid["code"] = "raw-secret"; operation["executionPreflight"] = invalid
        let invalidBody = try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:operation),encoding:.utf8))
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:invalidBody) }
        do { _ = try await client.fleetLifecycleOperation(id:id); XCTFail("unbounded diagnostic accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
    }

    func testInterruptionInspectionRequestUsesExactAttempt() async throws {
        let id="01234567-89ab-4cde-8123-456789abcdef", attempt="12345678-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Idempotency-Key"),attempt)
            XCTAssertTrue(request.url?.path.hasSuffix("/external-removal-interruption-inspection") == true)
            return Self.response(request,status:201,body:"""
            {"request":{"schemaVersion":"norn.external-removal-interruption-inspection-request/v1","operationId":"\(id)","targetId":"target","attemptId":"\(attempt)","replacesAttemptId":"","writerGeneration":5,"requestedBy":"operator","requestedAt":"now","authorizesRelease":false},"status":"queued","authorizesRelease":false}
            """)
        }
        let client=try await makeClient()
        let result=try await client.requestExternalRemovalInterruptionInspection(operationID:id,attemptID:attempt,replacesID:"")
        XCTAssertEqual(result.status,"queued"); XCTAssertFalse(result.authorizesRelease)
    }


    func testLifecycleInterruptionInspectionRequestUsesExactAttempt() async throws {
        let id="01234567-89ab-4cde-8123-456789abcdef", attempt="12345678-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Idempotency-Key"),attempt)
            XCTAssertTrue(request.url?.path.hasSuffix("/interruption-inspection") == true)
            return Self.response(request,status:201,body:"""
            {"request":{"schemaVersion":"norn.reviewed-lifecycle-interruption-inspection-request/v1","operationId":"\(id)","targetId":"target","attemptId":"\(attempt)","replacesAttemptId":"","writerGeneration":5,"requestedBy":"operator","requestedAt":"now","authorizesRelease":false},"status":"queued","authorizesRelease":false}
            """)
        }
        let client=try await makeClient()
        let result=try await client.requestLifecycleInterruptionInspection(operationID:id,attemptID:attempt,replacesID:"")
        XCTAssertEqual(result.status,"queued"); XCTAssertFalse(result.authorizesRelease)
    }

    func testInterruptionObservationIsHistoricalAndNonAuthorizing() async throws {
        let id="01234567-89ab-4cde-8123-456789abcdef", attempt="12345678-89ab-4cde-8123-456789abcdef"
        let hash=String(repeating:"a",count:64)
        let body="""
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"lineage":"lineage","serial":1,"backendVersion":"v1"}},"planReview":{"schemaVersion":"norn.external-removal-plan-review/v1","reviewSha256":"review","resources":[{"address":"droplet.a","type":"digitalocean_droplet","id":"1","change":"state_forget_external_absence"}],"outputs":[],"databaseAddresses":[]},"approvalRequest":{"schemaVersion":"norn.external-removal-approval-request/v1","operationId":"\(id)","binding":{"operationId":"\(id)","targetId":"target","planBinarySHA256":"plan","hostId":"host","invocationId":"run"},"approvalBindingSHA256":"\(hash)","recordedAt":"now","authorizesApply":false,"requiresFreshVerification":true},"admissionObservation":{"recordedAt":"now","journalAdmittedAt":"now","journalExpiresAt":"later","observedAt":"now","writerGeneration":5,"backendFenceHeldAtObservation":true,"expired":false,"authorizesApply":false},"interruptionInspection":{"request":{"schemaVersion":"norn.external-removal-interruption-inspection-request/v1","operationId":"\(id)","targetId":"target","attemptId":"\(attempt)","replacesAttemptId":"","writerGeneration":5,"requestedBy":"operator","requestedAt":"now","authorizesRelease":false},"claim":{"schemaVersion":"norn.external-removal-interruption-inspection-claim/v1","operationId":"\(id)","attemptId":"\(attempt)","claimedBy":"inspector","claimedAt":"now","authorizesRelease":false},"status":"observed","authorizesRelease":false},"interruptionObservation":{"schemaVersion":"norn.external-removal-interruption-observation/v1","operationId":"\(id)","targetId":"target","fenceGeneration":3,"authorityEpoch":2,"planDigest":"plan","inspectedBy":"inspector","recordedAt":"now","authorizesApply":false,"authorizesRetry":false,"releasesFence":false,"providerAbsenceEstablished":false,"protectedDestroyPerformed":false,"evidence":{"attemptId":"\(attempt)","bindingSha256":"\(hash)","writerGeneration":5,"writerHolder":"holder","authorityStartObserved":false,"journalStartObserved":false,"authorityTerminalObserved":false,"journalCompletionObserved":false,"observationsConsistent":true,"stateRelation":"matches_reviewed_state","observedStateSha256":"\(hash)","observedBackendVersionId":"v1","nextAction":"inspect_unconfirmed_start","targetFenceHeld":true,"backendFenceHeld":true,"observedAt":"now"}}}
        """
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:body) }
        let client=try await makeClient()
        let result=try await client.fleetLifecycleOperation(id:id)
        XCTAssertEqual(result.interruptionObservation?.evidence.nextAction,"inspect_unconfirmed_start")
        XCTAssertEqual(result.interruptionObservation?.authorizesRetry,false)
        NornURLProtocol.setHandler { request in Self.response(request,status:200,body:body.replacingOccurrences(of:"\"authorizesRetry\":false",with:"\"authorizesRetry\":true")) }
        do { _ = try await client.fleetLifecycleOperation(id:id); XCTFail("retry grant accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
    }

    func testFleetLifecycleRequestsPlanLaunchWithoutApprovingPlan() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/plan-launch") == true)
            return Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-request/v1","operationId":"\(id)","targetId":"target","action":"refresh","sourceCommit":"source","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"queued","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let launch = try await client.requestLifecyclePlanLaunch(operationID: id)
        XCTAssertEqual(launch.status, "queued")
        XCTAssertFalse(launch.authorizesApply)
    }

    func testFleetLifecycleRejectsAuthorizingPlanLaunchResponse() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.fleet-lifecycle-plan-launch-request/v1","operationId":"\(id)","targetId":"target","action":"refresh","sourceCommit":"source","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"queued","authorizesApply":true}
            """)
        }
        let client = try await makeClient()
        do { _ = try await client.requestLifecyclePlanLaunch(operationID: id); XCTFail("authorizing response accepted") }
        catch { XCTAssertTrue(error is NornClientError) }
    }

    func testFleetLifecycleSelectsProtectedPlanRun() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/plan-selection") == true)
            return Self.response(request, status: 201, body: """
            {"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let selection = try await client.selectLifecyclePlan(operationID: id, runID: 123)
        XCTAssertEqual(selection.planRunId, 123)
        XCTAssertFalse(selection.authorizesApply)
    }

    func testFleetLifecycleReadsPlanCheckDiagnostic() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let attempt = "11111111-1111-4111-8111-111111111111"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"requested","revision":1,"sourceCommit":"source","planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"planVerification":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(attempt)","generation":1,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"diagnostic":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-diagnostic/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(attempt)","generation":1,"code":"plan_checks_unqualified","reportedBy":"verifier","recordedAt":"now","authorizesApply":false},"status":"dispatch_unconfirmed","authorizesApply":false}}
            """)
        }
        let record = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.planVerification?.diagnostic?.code, "plan_checks_unqualified")
        XCTAssertEqual(record.planVerification?.status, "dispatch_unconfirmed")
        let stateBody = """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"requested","revision":1,"sourceCommit":"source","planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"planVerification":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(attempt)","generation":1,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"diagnostic":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-diagnostic/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(attempt)","generation":1,"code":"plan_state_review_required","reportedBy":"verifier","recordedAt":"now","authorizesApply":false},"status":"dispatch_unconfirmed","authorizesApply":false}}
            """
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: stateBody) }
        let stateReview = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(stateReview.planVerification?.diagnostic?.code, "plan_state_review_required")
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: stateBody.replacingOccurrences(of: "plan_state_review_required", with: "plan_inputs_changed"))
        }
        let changed = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(changed.planVerification?.diagnostic?.code, "plan_inputs_changed")
    }

    func testFleetLifecycleReadsAndValidatesClaimedRetry() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let previous = "11111111-1111-4111-8111-111111111111"
        let current = "22222222-2222-4222-8222-222222222222"
        func body(previousAttempt: String, generation: Int, authorizes: Bool) -> String {
            """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"requested","revision":1,"sourceCommit":"source","planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"planVerification":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(current)","generation":2,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"claimedRetry":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-retry/v1","operationId":"\(id)","planRunId":123,"generation":\(generation),"previousAttemptId":"\(previousAttempt)","requestedBy":"operator","requestedAt":"now","authorizesApply":\(authorizes)},"status":"dispatch_unconfirmed","authorizesApply":false}}
            """
        }
        let valid = body(previousAttempt: previous, generation: 2, authorizes: false)
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: valid) }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.planVerification?.claimedRetry?.previousAttemptId, previous)
        for invalid in [body(previousAttempt: current, generation: 2, authorizes: false),
                        body(previousAttempt: previous, generation: 3, authorizes: false),
                        body(previousAttempt: previous, generation: 2, authorizes: true)] {
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: invalid) }
            do { _ = try await client.fleetLifecycleOperation(id: id); XCTFail("Invalid claimed retry was accepted") }
            catch NornClientError.invalidResponse { }
        }
    }

    func testFleetLifecycleRequestsPlanVerification() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/plan-verification") == true)
            return Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"queued","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let verification = try await client.requestLifecyclePlanVerification(operationID: id, runID: 123)
        XCTAssertEqual(verification.status, "queued")
        XCTAssertFalse(verification.authorizesApply)
    }

    func testFleetLifecycleRegistersAndReadsTarget() async throws {
        let id = "tgt_" + String(repeating: "a", count: 64)
        let request = try XCTUnwrap(NornFleetTargetRegistration.make(account: "ACCOUNT", backend: "s3://BUCKET/state/", alias: "environment:staging/nyc3"))
        NornURLProtocol.setHandler { incoming in
            if incoming.httpMethod == "POST" {
                XCTAssertEqual(incoming.url?.path, "/api/v1/fleet/targets")
                XCTAssertEqual(incoming.value(forHTTPHeaderField: "Idempotency-Key"), "retry-key")
                let body = try! XCTUnwrap(NornURLProtocol.body(of: incoming))
                let value = try! JSONDecoder().decode(NornFleetTargetRegistration.self, from: body)
                XCTAssertEqual(value, request)
                return Self.response(incoming, status: 201, body: """
                {"id":"registration","kind":"fleet.target.register","status":"succeeded","ref":"\(id)"}
                """)
            }
            XCTAssertEqual(incoming.url?.path, "/api/v1/fleet/targets/\(id)")
            return Self.response(incoming, status: 200, body: """
            {"targetId":"\(id)","provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state","aliases":["environment:staging/nyc3"]}
            """)
        }
        let client = try await makeClient()
        let target = try await client.registerFleetLifecycleTarget(request, idempotencyKey: "retry-key")
        XCTAssertEqual(target.targetId, id)
        XCTAssertNil(NornFleetTargetRegistration.make(account: "account", backend: "s3://key:secret@bucket/state", alias: "cluster:staging"))
    }

    func testFleetLifecycleRejectsMismatchedRegisteredTarget() async throws {
        let id = "tgt_" + String(repeating: "a", count: 64)
        let request = try XCTUnwrap(NornFleetTargetRegistration.make(account: "account", backend: "s3://bucket/state", alias: "cluster:staging"))
        NornURLProtocol.setHandler { incoming in
            if incoming.httpMethod == "POST" { return Self.response(incoming, status: 201, body: """
                {"id":"registration","kind":"fleet.target.register","status":"succeeded","ref":"\(id)"}
                """) }
            return Self.response(incoming, status: 200, body: """
            {"targetId":"\(id)","provider":"digitalocean","providerAccount":"other","stateBackend":"s3://bucket/state","aliases":["cluster:staging"]}
            """)
        }
        let client = try await makeClient()
        do {
            _ = try await client.registerFleetLifecycleTarget(request, idempotencyKey: "retry-key")
            XCTFail("The readback must match the submitted target")
        } catch NornClientError.invalidResponse {}
    }

    func testFleetLifecycleRetriesExactPlanVerificationAttempt() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let attempt = "11111111-1111-4111-8111-111111111111"
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(attempt)","generation":1,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"retry":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-retry/v1","operationId":"\(id)","planRunId":123,"generation":2,"previousAttemptId":"\(attempt)","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"retry_queued","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let verification = try await client.retryLifecyclePlanVerification(operationID: id, runID: 123, attemptID: attempt)
        XCTAssertEqual(verification.status, "retry_queued")
        XCTAssertEqual(verification.retry?.previousAttemptId, attempt)
        let captured = try XCTUnwrap(recorder.lastRequest)
        XCTAssertEqual(captured.httpMethod, "POST")
        XCTAssertEqual(captured.url?.path, "/api/v1/fleet/lifecycle/operations/\(id)/plan-verification/retry")
        let body = try XCTUnwrap(recorder.lastBody)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["attemptId": attempt])
    }

    func testFleetLifecycleRejectsRetryForDifferentAttempt() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let requested = "11111111-1111-4111-8111-111111111111"
        let other = "22222222-2222-4222-8222-222222222222"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 201, body: """
            {"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"\(other)","generation":1,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"retry":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-retry/v1","operationId":"\(id)","planRunId":123,"generation":2,"previousAttemptId":"\(other)","requestedBy":"operator","requestedAt":"now","authorizesApply":false},"status":"retry_queued","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        do {
            _ = try await client.retryLifecyclePlanVerification(operationID: id, runID: 123, attemptID: requested)
            XCTFail("A retry receipt for another attempt must not be accepted")
        } catch NornClientError.invalidResponse {
            // The response is valid in isolation but does not match the request.
        }
    }

    func testFleetLifecycleReadsUnknownInstallOutput() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"absent":true,"lineage":"","serial":0,"backendVersion":"","snapshotSha256":""}},"planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"lifecyclePlanReview":{"schemaVersion":"norn.fleet-lifecycle-plan-review/v1","reviewSha256":"review","action":"install","planRunId":123,"outcome":"unknown","resources":[],"outputs":[{"name":"endpoint","sensitive":false,"beforeJson":"null","afterUnknown":true}],"databaseAddresses":[]}}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.plan?.state.absent, true)
        XCTAssertEqual(record.lifecyclePlanReview?.outputs.first?.afterUnknown, true)
        XCTAssertNil(record.lifecyclePlanReview?.outputs.first?.afterJson)
    }

    func testFleetLifecycleRejectsReviewForDifferentVerificationAttempt() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"planned","revision":2,"sourceCommit":"source","plan":{"digest":"plan","account":"account","resourceReviewSha256":"review","state":{"absent":true,"lineage":"","serial":0,"backendVersion":"","snapshotSha256":""}},"planSelection":{"schemaVersion":"norn.fleet-lifecycle-plan-selection/v1","operationId":"\(id)","targetId":"target","action":"install","sourceCommit":"source","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"planVerification":{"request":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-request/v1","operationId":"\(id)","targetId":"target","planRunId":123,"requestedBy":"operator","requestedAt":"now","authorizesApply":false},"claim":{"schemaVersion":"norn.fleet-lifecycle-plan-verification-claim/v1","operationId":"\(id)","planRunId":123,"attemptId":"11111111-1111-4111-8111-111111111111","generation":1,"claimedBy":"verifier","claimedAt":"now","authorizesApply":false},"status":"review_recorded","authorizesApply":false},"lifecyclePlanReview":{"schemaVersion":"norn.fleet-lifecycle-plan-review/v1","reviewSha256":"review","action":"install","planRunId":123,"verificationAttemptId":"22222222-2222-4222-8222-222222222222","outcome":"no_changes","resources":[],"outputs":[],"databaseAddresses":[]}}
            """)
        }
        let client = try await makeClient()
        do {
            _ = try await client.fleetLifecycleOperation(id: id)
            XCTFail("A review from a different attempt must not be displayed")
        } catch NornClientError.invalidResponse {}
    }

    func testFleetLifecycleReadsBoundedStageDiagnostic() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(id)","targetId":"target","stage":"plan","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"claim":{"operationId":"\(id)","stage":"plan","claimedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"observation":{"operationId":"\(id)","stage":"plan","code":"broker_auth_rejected","recordedAt":"2026-12-23T12:00:02Z","authorizesApply":false},"status":"dispatch_unconfirmed","authorizesApply":false}]}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.stageRequests?.first?.observation?.code, "broker_auth_rejected")
        XCTAssertEqual(record.stageRequests?.first?.status, "dispatch_unconfirmed")
    }

    func testFleetLifecycleReadsHistoricalAdmissionWait() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(id)","targetId":"target","stage":"admit","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"waitObservation":{"schemaVersion":"norn.external-removal-stage-wait/v1","operationId":"\(id)","stage":"admit","code":"implementation_unavailable","reportedBy":"verifier","recordedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"status":"queued","authorizesApply":false}]}
            """)
        }
        let client = try await makeClient()
        let record = try await client.fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.stageRequests?.first?.waitObservation?.code, "implementation_unavailable")
        XCTAssertEqual(record.stageRequests?.first?.status, "queued")
    }

    func testFleetLifecycleReadsPlanControllerProgress() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(id)","targetId":"target","stage":"plan","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"claim":{"operationId":"\(id)","stage":"plan","claimedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"progress":{"schemaVersion":"norn.external-removal-stage-progress/v1","operationId":"\(id)","stage":"plan","reportedBy":"verifier","recordedAt":"2026-12-23T12:00:02Z","authorizesApply":false},"progressRecent":true,"status":"dispatch_unconfirmed","authorizesApply":false}]}
            """)
        }
        let record = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.stageRequests?.first?.progress?.reportedBy, "verifier")
        XCTAssertEqual(record.stageRequests?.first?.progressRecent, true)
        XCTAssertEqual(record.stageRequests?.first?.status, "dispatch_unconfirmed")
    }

    func testFleetLifecycleReadsHistoricalPlanWait() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(id)","targetId":"target","stage":"plan","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"waitObservation":{"schemaVersion":"norn.external-removal-stage-wait/v1","operationId":"\(id)","stage":"plan","code":"broker_auth_rejected","reportedBy":"verifier","recordedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"status":"queued","authorizesApply":false}]}
            """)
        }
        let record = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.stageRequests?.first?.waitObservation?.code, "broker_auth_rejected")
        XCTAssertEqual(record.stageRequests?.first?.status, "queued")
    }

    func testFleetLifecycleReadsRefreshInputReport() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(id)","targetId":"target","stage":"refresh-inputs","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"claim":{"operationId":"\(id)","stage":"refresh-inputs","claimedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"observation":{"operationId":"\(id)","stage":"refresh-inputs","code":"refresh_inputs_reported","recordedAt":"2026-12-23T12:00:02Z","authorizesApply":false},"status":"evidence_recorded","authorizesApply":false}]}
            """)
        }
        let record = try await makeClient().fleetLifecycleOperation(id: id)
        XCTAssertEqual(record.stageRequests?.first?.observation?.code, "refresh_inputs_reported")
        XCTAssertEqual(record.stageRequests?.first?.status, "evidence_recorded")
        XCTAssertFalse(record.stageRequests?.first?.authorizesApply ?? true)
    }

    func testFleetLifecycleStageRequestsAnInertVerifierCheck() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"request":{"operationId":"\(id)","targetId":"target","stage":"plan","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"status":"queued","authorizesApply":false}
            """)
        }
        let client = try await makeClient()
        let result = try await client.requestExternalRemovalStage(operationID: id, stage: "plan")
        XCTAssertEqual(result.status, "queued")
        XCTAssertFalse(result.authorizesApply)
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/lifecycle/operations/\(id)/external-removal-stages/plan")
        XCTAssertTrue((recorder.lastBody ?? Data()).isEmpty)
    }

    func testFleetTargetRegistrationActorAndReceiptAreBound() async throws {
        let actor = String(repeating: "a", count: 64)
        let id = "tgt_" + String(repeating: "b", count: 64)
        let input = try XCTUnwrap(NornFleetTargetRegistration.make(account: "account", backend: "s3://bucket/state", alias: "environment:staging"))
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.url?.path.hasSuffix("/target-registration-actor") == true {
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-target-registration-actor/v1","actorSha256":"\(actor)","authorizesApply":false}
                """)
            }
            if request.httpMethod == "POST" {
                return Self.response(request, status: 201, body: """
                {"id":"registration","kind":"fleet.target.register","status":"succeeded","ref":"\(id)","targetActorSha256":"\(actor)"}
                """)
            }
            return Self.response(request, status: 200, body: """
            {"targetId":"\(id)","provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state","aliases":["environment:staging"]}
            """)
        }
        let client = try await makeClient()
        let observed = try await client.fleetTargetRegistrationActor()
        XCTAssertEqual(observed.actorSha256, actor)
        let target = try await client.registerFleetLifecycleTarget(input, idempotencyKey: "retry-key", actorBinding: actor)
        XCTAssertEqual(target.targetId, id)
        do {
            _ = try await client.registerFleetLifecycleTarget(input, idempotencyKey: "retry-key", actorBinding: String(repeating: "c", count: 64))
            XCTFail("An unacknowledged actor must remain unconfirmed")
        } catch { }
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "X-Norn-Target-Registration-Actor"), String(repeating: "c", count: 64))
    }

    func testFleetLifecycleRequestUsesRetryKeyAndChecksResponseIdentity() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let target = "tgt_" + String(repeating: "a", count: 64)
        let commit = String(repeating: "b", count: 40)
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 201, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"\(target)","action":"refresh","phase":"requested","revision":1,"sourceCommit":"\(commit)"}
            """)
        }
        let client = try await makeClient()
        let input = NornFleetLifecycleRequest(targetId: target, action: "refresh", sourceCommit: commit)
        let record = try await client.requestFleetLifecycle(input, idempotencyKey: "retained-key")
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/lifecycle/requests")
        XCTAssertEqual(recorder.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Idempotency-Key"), "retained-key")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        do {
            _ = try await client.requestFleetLifecycle(.init(targetId: target, action: "teardown", sourceCommit: commit), idempotencyKey: "retained-key")
            XCTFail("A response for another request must remain unconfirmed")
        } catch { }
    }

    func testFleetLifecycleRequestActorAndEchoAreRequiredForBoundRetry() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let target = "tgt_" + String(repeating: "a", count: 64)
        let commit = String(repeating: "b", count: 40)
        let binding = String(repeating: "c", count: 64)
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.url?.path.hasSuffix("/request-actor") == true {
                return Self.response(request, status: 200, body: """
                {"schemaVersion":"norn.fleet-lifecycle-request-actor/v1","actorSha256":"\(binding)","authorizesApply":false}
                """)
            }
            return Self.response(request, status: 201, body: """
            {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"\(target)","action":"refresh","phase":"requested","revision":1,"sourceCommit":"\(commit)","requestActorSha256":"\(binding)"}
            """)
        }
        let client = try await makeClient()
        let actor = try await client.fleetLifecycleRequestActor()
        XCTAssertEqual(actor.actorSha256, binding)
        let request = NornFleetLifecycleRequest(targetId: target, action: "refresh", sourceCommit: commit)
        let record = try await client.requestFleetLifecycle(request, idempotencyKey: "retained-key", actorBinding: binding)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "X-Norn-Lifecycle-Request-Actor"), binding)
        do {
            _ = try await client.requestFleetLifecycle(request, idempotencyKey: "retained-key", actorBinding: String(repeating: "d", count: 64))
            XCTFail("A missing or different echoed binding must remain unconfirmed")
        } catch { }
    }

    func testFleetLifecycleRequestActorRejectsAuthorizingOrMalformedReadback() async throws {
        let client = try await makeClient()
        for body in [
            """
            {"schemaVersion":"norn.fleet-lifecycle-request-actor/v1","actorSha256":"invalid","authorizesApply":false}
            """,
            """
            {"schemaVersion":"norn.fleet-lifecycle-request-actor/v1","actorSha256":"\(String(repeating: "a", count: 64))","authorizesApply":true}
            """
        ] {
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: body) }
            do {
                _ = try await client.fleetLifecycleRequestActor()
                XCTFail("Invalid or authorizing actor readback must fail")
            } catch { }
        }
    }

    func testLoopbackLifecycleActorBoundRetry() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_ACTOR_ORIGIN"],
              let primaryToken = env["NORN_TEST_NATIVE_ACTOR_PRIMARY"],
              let otherToken = env["NORN_TEST_NATIVE_ACTOR_OTHER"],
              let target = env["NORN_TEST_NATIVE_ACTOR_TARGET"] else { throw XCTSkip("Loopback authority fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let original = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: primaryToken), session: URLSession(configuration: .ephemeral))
        let other = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: otherToken), session: URLSession(configuration: .ephemeral))
        let actor = try await original.fleetLifecycleRequestActor()
        let request = NornFleetLifecycleRequest(targetId: target, action: "refresh", sourceCommit: String(repeating: "f", count: 40))
        let pending = LifecyclePendingRequest(authority: origin, request: request, key: UUID().uuidString.lowercased(), actorBinding: actor.actorSha256)
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        let restored = try XCTUnwrap(LifecyclePendingRequest.decodeStored(encoded))
        do {
            _ = try await original.requestFleetLifecycle(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
            XCTFail("An error response after acceptance must remain unconfirmed")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        do {
            _ = try await other.requestFleetLifecycle(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
            XCTFail("A changed actor must be refused")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 409) }
        let record = try await original.requestFleetLifecycle(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
        XCTAssertEqual(record.targetId, target)
        XCTAssertEqual(record.requestActorSha256, actor.actorSha256)
        let reopened = try await original.fleetLifecycleOperation(id: record.id)
        XCTAssertEqual(reopened.id, record.id)
        XCTAssertEqual(reopened.phase, "requested")
    }

    func testLoopbackMarkerCandidateReadback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_MARKER_ORIGIN"], let primaryToken = env["NORN_TEST_NATIVE_MARKER_PRIMARY"],
              let otherToken = env["NORN_TEST_NATIVE_MARKER_OTHER"], let readToken = env["NORN_TEST_NATIVE_MARKER_READER"],
              let operation = env["NORN_TEST_NATIVE_MARKER_OPERATION"], let candidate = env["NORN_TEST_NATIVE_MARKER_CANDIDATE"]
        else { throw XCTSkip("Loopback marker authority fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let original = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: primaryToken), session: URLSession(configuration: .ephemeral))
        let other = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: otherToken), session: URLSession(configuration: .ephemeral))
        let reader = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: readToken), session: URLSession(configuration: .ephemeral))
        let identity = FleetMarkerIdentity(authority: origin, operation: operation, candidate: candidate)
        let saved = try FleetMarkerIdentity.encodeStored([identity])
        let restored = try XCTUnwrap(FleetMarkerIdentity.decodeStored(saved).first)
        do {
            _ = try await original.requestFleetMarker(operation: restored.operation, candidate: restored.candidate)
            XCTFail("An error response after acceptance must remain unconfirmed")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        let reopened = try await reader.fleetMarkerRequest(operation: restored.operation, candidate: restored.candidate)
        let review = try await reader.fleetMarkerReview(request: reopened)
        XCTAssertTrue(review.matches(reopened))
        XCTAssertFalse(review.authorizesApply); XCTAssertFalse(review.releasesFence)
        let challenge = try await reader.fleetMarkerChallenge(review: review, create: false)
        let selection = try await reader.fleetMarkerSelection(challenge: challenge)
        let observation = try await reader.fleetMarkerApproval(challenge: challenge, selection: selection)
        XCTAssertEqual(selection.reviewRunId, 124)
        XCTAssertEqual(observation.evidence.reviewRunId, selection.reviewRunId)
        XCTAssertTrue(observation.requiresFreshStateVerification); XCTAssertTrue(observation.requiresFreshContainmentVerification)
        XCTAssertFalse(observation.authorizesApply); XCTAssertFalse(observation.releasesFence)
        do {
            _ = try await other.requestFleetMarker(operation: restored.operation, candidate: restored.candidate)
            XCTFail("A different actor must not replay the candidate")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 409) }
        let replay = try await original.requestFleetMarker(operation: restored.operation, candidate: restored.candidate)
        XCTAssertEqual(replay.candidateId, restored.candidate)
        XCTAssertEqual(replay.postStateSha256, reopened.postStateSha256)
        let pending = FleetMarkerPendingSelection(authority: origin, operation: operation, candidate: candidate, challengeSha256: challenge.bindingSha256, reviewRunId: 125, replacesReviewRunId: 124)
        let retained = try FleetMarkerPendingSelection.encodeStored([pending])
        do {
            _ = try await original.selectFleetMarkerReview(challenge: challenge, run: pending.reviewRunId, replaces: pending.replacesReviewRunId)
            XCTFail("An error response after selection acceptance must remain unconfirmed")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        let recovered = try await reader.fleetMarkerSelection(challenge: challenge)
        let savedSelection = try XCTUnwrap(FleetMarkerPendingSelection.decodeStored(retained).first)
        XCTAssertEqual(recovered.reviewRunId, savedSelection.reviewRunId)
        XCTAssertEqual(recovered.replacesReviewRunId, savedSelection.replacesReviewRunId)
        do {
            _ = try await reader.fleetMarkerApproval(challenge: challenge, selection: recovered)
            XCTFail("The prior run's observation must not appear for the replacement")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 404) }
        let unsent = FleetMarkerPendingSelection(authority: origin, operation: operation, candidate: candidate, challengeSha256: challenge.bindingSha256, reviewRunId: 126, replacesReviewRunId: 125)
        let retainedUnsent = try FleetMarkerPendingSelection.encodeStored([unsent])
        do {
            _ = try await original.selectFleetMarkerReview(challenge: challenge, run: unsent.reviewRunId, replaces: unsent.replacesReviewRunId)
            XCTFail("The synthetic failed delivery must remain unconfirmed")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        let stillCurrent = try await reader.fleetMarkerSelection(challenge: challenge)
        let exact = try XCTUnwrap(FleetMarkerPendingSelection.decodeStored(retainedUnsent).first)
        XCTAssertTrue(exact.canRetry(challenge: challenge.bindingSha256, currentRun: stillCurrent.reviewRunId))
        let retried = try await original.selectFleetMarkerReview(challenge: challenge, run: exact.reviewRunId, replaces: exact.replacesReviewRunId)
        XCTAssertEqual(retried.reviewRunId, 126); XCTAssertEqual(retried.replacesReviewRunId, 125)
    }

    func testLoopbackRetiredClaimReadback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_RETIRE_ORIGIN"], let token = env["NORN_TEST_NATIVE_RETIRE_TOKEN"],
              let operationID = env["NORN_TEST_NATIVE_RETIRE_OPERATION"], let attempt = env["NORN_TEST_NATIVE_RETIRE_ATTEMPT"] else {
            throw XCTSkip("Loopback claim retirement fixture not configured")
        }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let client = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: token), session: URLSession(configuration: .ephemeral))
        let operation = try await client.fleetLifecycleOperation(id: operationID)
        XCTAssertEqual(operation.executionRequest?.status, "withdrawn")
        XCTAssertEqual(operation.executionRequest?.retiredClaim?.attemptId, attempt)
        XCTAssertNil(operation.reservationObservation)
        XCTAssertNil(operation.admissionObservation)
        XCTAssertNil(operation.effectStart)
    }

    func testLoopbackTopologyRequestRecovery() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_DRAFT_ORIGIN"], let primary = env["NORN_TEST_NATIVE_DRAFT_PRIMARY"],
              let otherToken = env["NORN_TEST_NATIVE_DRAFT_OTHER"], let operationID = env["NORN_TEST_NATIVE_DRAFT_OPERATION"],
              let draftID = env["NORN_TEST_NATIVE_DRAFT_REQUEST_ID"] else { throw XCTSkip("Loopback request fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let original = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: primary), session: URLSession(configuration: .ephemeral))
        let other = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: otherToken), session: URLSession(configuration: .ephemeral))
        let operation = try await original.fleetLifecycleOperation(id: operationID)
        let actor = try await original.fleetLifecycleRequestActor()
        do { _ = try await original.fleetTopologyRequest(operation: operation, draftID: draftID); XCTFail("new request unexpectedly exists") }
        catch { XCTAssertEqual(error as? NornClientError, .topologyRequestNotFound) }
        let change = NornFleetTopologyRequestChange(pool: "app", size: nil, min: nil, desired: 3, max: nil)
        let pending = PendingTopologyRequest(authority: origin, operationID: operation.id, draftID: draftID, targetID: operation.targetId, sourceCommit: operation.sourceCommit, actor: actor.actorSha256, change: change)
        let retained = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        let restored = try XCTUnwrap(PendingTopologyRequest.decode(retained))
        do { _ = try await original.requestFleetTopologyDraft(operation: operation, draftID: restored.draftID, change: restored.change, actorBinding: restored.actor); XCTFail("lost response treated as success") }
        catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        let reopened = try await original.fleetTopologyRequest(operation: operation, draftID: restored.draftID)
        XCTAssertTrue(reopened.matches(operation: operation, draft: draftID, expected: change))
        do { _ = try await other.requestFleetTopologyDraft(operation: operation, draftID: restored.draftID, change: restored.change, actorBinding: restored.actor); XCTFail("different operator accepted") }
        catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 409) }
        let retried = try await original.requestFleetTopologyDraft(operation: operation, draftID: restored.draftID, change: restored.change, actorBinding: restored.actor)
        XCTAssertTrue(retried.matches(operation: operation, draft: draftID, expected: change))
        let directory = try await original.fleetTopologyDirectory(operation: operation, cursor: "")
        XCTAssertTrue(directory.items.contains { $0.draftId == draftID })
        XCTAssertFalse(directory.authorizesPlan); XCTAssertFalse(directory.authorizesApply); XCTAssertFalse(directory.releasesFence)
        XCTAssertFalse(retried.authorizesPlan); XCTAssertFalse(retried.authorizesApply); XCTAssertFalse(retried.releasesFence)
    }

    func testLoopbackTopologyDraftReadback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_DRAFT_ORIGIN"], let token = env["NORN_TEST_NATIVE_DRAFT_READER"],
              let operationID = env["NORN_TEST_NATIVE_DRAFT_OPERATION"], let draftID = env["NORN_TEST_NATIVE_DRAFT_ID"]
        else { throw XCTSkip("Loopback draft authority fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let client = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: token), session: URLSession(configuration: .ephemeral))
        let operation = try await client.fleetLifecycleOperation(id: operationID)
        let report = try await client.fleetTopologyDraft(operation: operation, draftID: draftID)
        XCTAssertTrue(report.matches(operation: operation, draft: draftID))
        XCTAssertEqual(report.changes.first?.field, "desired")
        XCTAssertEqual(report.changes.first?.before, .number(2))
        XCTAssertEqual(report.changes.first?.after, .number(3))
        XCTAssertFalse(report.authorizesPlan); XCTAssertFalse(report.authorizesApply); XCTAssertFalse(report.releasesFence)
    }

    func testLoopbackDraftRevisionRequestRecovery() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_REVISION_ORIGIN"], let primary = env["NORN_TEST_NATIVE_REVISION_PRIMARY"],
              let other = env["NORN_TEST_NATIVE_REVISION_OTHER"], let predecessor = env["NORN_TEST_NATIVE_REVISION_OPERATION"],
              let draftID = env["NORN_TEST_NATIVE_REVISION_DRAFT"], let successor = env["NORN_TEST_NATIVE_REVISION_SUCCESSOR"],
              let commit = env["NORN_TEST_NATIVE_REVISION_COMMIT"] else { throw XCTSkip("Loopback revision request fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let client = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: primary), session: URLSession(configuration: .ephemeral))
        let different = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: other), session: URLSession(configuration: .ephemeral))
        let operation = try await client.fleetLifecycleOperation(id: predecessor)
        let draft = try await client.fleetTopologyDraft(operation: operation, draftID: draftID)
        let actor = try await client.fleetLifecycleRequestActor()
        do { _ = try await client.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: commit, actorBinding: actor.actorSha256); XCTFail("lost response treated as success") }
        catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        let inspected = try await client.fleetDraftRevisionRequest(operation: operation, draft: draft, successorID: successor)
        XCTAssertEqual(inspected.documentDigest, draft.resultDigest)
        do { _ = try await different.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: commit, actorBinding: actor.actorSha256); XCTFail("different operator accepted") }
        catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 409) }
        let retried = try await client.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: commit, actorBinding: actor.actorSha256)
        XCTAssertEqual(inspected, retried)
        XCTAssertFalse(retried.authorizesPlan); XCTAssertFalse(retried.authorizesApply); XCTAssertFalse(retried.releasesFence)
    }

    func testLoopbackDraftRevisionReadback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_REVISION_ORIGIN"], let token = env["NORN_TEST_NATIVE_REVISION_TOKEN"],
              let predecessor = env["NORN_TEST_NATIVE_REVISION_OPERATION"], let draftID = env["NORN_TEST_NATIVE_REVISION_DRAFT"],
              let successor = env["NORN_TEST_NATIVE_REVISION_SUCCESSOR"], let commit = env["NORN_TEST_NATIVE_REVISION_COMMIT"]
        else { throw XCTSkip("Loopback revision authority fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let client = try NornClient(profile: NornServerProfile(name: "Disposable loopback", baseURL: url),
                                    credentialVault: TestCredentialVault(token: token), session: URLSession(configuration: .ephemeral))
        let operation = try await client.fleetLifecycleOperation(id: predecessor)
        let draft = try await client.fleetTopologyDraft(operation: operation, draftID: draftID)
        let report = try await client.fleetDraftRevision(operation: operation, draft: draft, successorID: successor)
        XCTAssertEqual(report.sourceCommit, commit)
        XCTAssertEqual(report.documentDigest, draft.resultDigest)
        XCTAssertFalse(report.authorizesPlan); XCTAssertFalse(report.authorizesApply); XCTAssertFalse(report.releasesFence)
        let poll = try await client.fleetDraftRevisionPoll()
        XCTAssertEqual(poll.report?.status, "poll_completed")
        XCTAssertEqual(poll.readiness, "not_checked")
    }

    func testLoopbackTargetRegistrationActorBoundRetry() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_NATIVE_TARGET_ACTOR_ORIGIN"],
              let primaryToken = env["NORN_TEST_NATIVE_TARGET_ACTOR_PRIMARY"],
              let otherToken = env["NORN_TEST_NATIVE_TARGET_ACTOR_OTHER"] else { throw XCTSkip("Loopback registration fixture not configured") }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw NornClientError.invalidBaseURL }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let original = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: primaryToken), session: URLSession(configuration: .ephemeral))
        let other = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: otherToken), session: URLSession(configuration: .ephemeral))
        let actor = try await original.fleetTargetRegistrationActor()
        let request = try XCTUnwrap(NornFleetTargetRegistration.make(account: "native-registration-fixture", backend: "s3://native-registration-fixture/state", alias: "environment:native-registration-fixture"))
        let pending = LifecyclePendingTargetRegistration(authority: origin, request: request, key: UUID().uuidString.lowercased(), actorBinding: actor.actorSha256)
        let raw = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        let restored = try XCTUnwrap(LifecyclePendingTargetRegistration.decodeStored(raw))
        do {
            _ = try await original.registerFleetLifecycleTarget(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
            XCTFail("An error response after acceptance must remain unconfirmed")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 503) }
        do {
            _ = try await other.registerFleetLifecycleTarget(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
            XCTFail("A changed registration token must be refused")
        } catch let NornClientError.http(status, _, _) { XCTAssertEqual(status, 409) }
        let target = try await original.registerFleetLifecycleTarget(restored.request, idempotencyKey: restored.key, actorBinding: restored.actorBinding)
        XCTAssertEqual(target.providerAccount, request.providerAccount)
        XCTAssertEqual(target.stateBackend, request.stateBackend)
        XCTAssertTrue(target.aliases.contains(request.aliases[0]))
    }

    func testFleetRunnerAttemptListUsesReadOnlyV1Route() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            let attempt = """
            {"schemaVersion":"norn.fleet-runner-attempt/v1","id":"attempt-1","planId":"plan-1","attempt":2,"runnerAttemptId":"github-42","status":"running","currentPhase":"nodes_configured","commitSha":"0123456789012345678901234567890123456789","planSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workflowUrl":"https://github.com/acme/fleet/actions/runs/42","heartbeatSequence":4,"heartbeatTimeoutSeconds":120,"revision":5,"startedAt":"2026-08-25T14:00:00Z","phaseStartedAt":"2026-08-25T14:08:00Z","heartbeatAt":"2026-08-25T14:01:00Z","heartbeatExpiresAt":"2026-08-25T14:03:00Z","updatedAt":"2026-08-25T14:01:00Z","timing":{"schemaVersion":"norn.fleet-timing/v1","scope":"runner_attempt","asOf":"2026-08-25T14:10:00Z","availability":"available","operationClass":"cold_start","elapsedMs":600000,"estimatedRemaining":{"lowMs":120000,"highMs":300000},"estimatedTotal":{"lowMs":480000,"highMs":840000},"estimatedCompletion":{"earliestAt":"2026-08-25T14:12:00Z","latestAt":"2026-08-25T14:15:00Z"},"confidence":"low","provenance":{"method":"configured_range","configuredRange":{"lowMs":480000,"highMs":840000},"sampleCount":4,"successfulSampleCount":3,"exclusions":["github_queue"]},"phases":[{"name":"nodes_configured","state":"active","elapsedMs":120000}]}}
            """
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.fleet-runner-attempt/v1","planId":"plan-1","attempts":[\(attempt)],"count":1,"serverTime":"2026-08-25T14:01:01Z"}
            """)
        }

        let client = try await makeClient()
        let list = try await client.fleetRunnerAttempts(planID: "plan-1")
        XCTAssertEqual(list.attempts.first?.currentPhase, "nodes_configured")
        XCTAssertEqual(list.attempts.first?.phaseStartedAt, Date(timeIntervalSince1970: 1_787_666_880))
        XCTAssertEqual(list.attempts.first?.timing?.schemaVersion, "norn.fleet-timing/v1")
        XCTAssertEqual(list.attempts.first?.timing?.elapsedMs, 600_000)
        XCTAssertEqual(list.attempts.first?.timing?.estimatedRemaining, .init(lowMs: 120_000, highMs: 300_000))
        XCTAssertEqual(list.attempts.first?.timing?.provenance.successfulSampleCount, 3)
        XCTAssertEqual(list.attempts.first?.timing?.phases.first?.name, "nodes_configured")
        XCTAssertEqual(list.attempts.first?.timing?.phases.first?.state, .active)
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/fleet/plans/plan-1/attempts")
    }

    func testReleaseQualificationDecodesPrivateAttestationModeAndSafeVerifierLabel() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.release-qualifications/v2","count":1,"qualifications":[{"schemaVersion":"norn.release-qualification/v2","id":"qualification-1","app":"api","environment":"staging","deploymentId":"deploy-1","sourceSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifact":"registry.example/api@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","issuedAt":"2026-08-31T14:00:00Z","expiresAt":"2026-12-01T14:00:00Z","keyId":"staging-2026","signature":"signed-receipt","candidate":{"provider":"github-actions","repository":"acme/api","repositoryId":"1","ownerId":"2","repositoryVisibility":"private","runId":"3","workflowRef":"acme/api/.github/workflows/caller.yml@cccccccccccccccccccccccccccccccccccccccc","workflowSha":"cccccccccccccccccccccccccccccccccccccccc","signerWorkflowRef":"acme/norn/.github/workflows/release.yml@dddddddddddddddddddddddddddddddddddddddd","signerWorkflowSha":"dddddddddddddddddddddddddddddddddddddddd","ref":"refs/heads/main","attestation":{"mode":"github-private","verifier":"GitHub private attestation verifier","issuer":"https://token.actions.githubusercontent.com","subjectDigest":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","materialSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},"dsse":{"payloadType":"application/vnd.norn.release-qualification.v2+json","payload":"payload","signatures":[{"keyid":"staging-2026","sig":"signed-receipt"}]}}]}
            """)
        }

        let qualification = try await makeClient().releaseQualifications(app: "api").first

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/apps/api/qualifications")
        XCTAssertEqual(qualification?.candidate.repositoryVisibility, "private")
        XCTAssertEqual(qualification?.candidate.attestation.displayMode, "GitHub Enterprise private")
        XCTAssertEqual(qualification?.candidate.attestation.displayVerifier, "GitHub private attestation verifier")
        let encoded = try XCTUnwrap(try JSONEncoder().encode(qualification))
        let roundTrip = try JSONDecoder().decode(NornReleaseQualification.self, from: encoded)
        XCTAssertEqual(roundTrip.candidate.repositoryVisibility, "private")
        XCTAssertEqual(roundTrip.candidate.attestation.mode, "github-private")
        XCTAssertEqual(roundTrip.candidate.attestation.verifier, "GitHub private attestation verifier")
        XCTAssertNil(roundTrip.candidate.attestation.bundle)
    }

    func testReleaseQualificationDecodesAndRoundTripsNornSignedPrivateEvidence() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 200, body: """
            {"schemaVersion":"norn.release-qualifications/v2","count":1,"qualifications":[{"schemaVersion":"norn.release-qualification/v2","id":"qualification-private-1","app":"api","environment":"staging","deploymentId":"deploy-private-1","sourceSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifact":"registry.example/api@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","issuedAt":"2026-08-31T14:00:00Z","expiresAt":"2026-12-01T14:00:00Z","keyId":"norn-private-2026","signature":"signed-receipt","candidate":{"provider":"github-actions","repository":"personal-user/api","repositoryId":"101","ownerId":"202","repositoryVisibility":"private","runId":"303","workflowRef":"personal-user/api/.github/workflows/caller.yml@cccccccccccccccccccccccccccccccccccccccc","workflowSha":"cccccccccccccccccccccccccccccccccccccccc","signerWorkflowRef":"personal-user/norn/.github/workflows/release.yml@dddddddddddddddddddddddddddddddddddddddd","signerWorkflowSha":"dddddddddddddddddddddddddddddddddddddddd","ref":"refs/heads/main","attestation":{"mode":"norn-signed-private","verifier":"Norn private DSSE","issuer":"https://token.actions.githubusercontent.com","subjectDigest":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","materialSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","bundle":{"schemaVersion":"norn.private-release-attestation/v1","keyId":"sha256:private-key","provenance":{"payloadType":"application/vnd.in-toto+json","payload":"provenance-payload","signatures":[{"keyid":"sha256:private-key","sig":"provenance-signature"}]},"sbom":{"payloadType":"application/vnd.in-toto+json","payload":"sbom-payload","signatures":[{"keyid":"sha256:private-key","sig":"sbom-signature"}]}}}},"dsse":{"payloadType":"application/vnd.norn.release-qualification.v2+json","payload":"payload","signatures":[{"keyid":"norn-private-2026","sig":"signed-receipt"}]}}]}
            """)
        }

        let qualifications = try await makeClient().releaseQualifications(app: "api")
        let qualification = try XCTUnwrap(qualifications.first)
        XCTAssertEqual(qualification.candidate.repository, "personal-user/api")
        XCTAssertEqual(qualification.candidate.ownerID, "202")
        XCTAssertEqual(qualification.candidate.repositoryID, "101")
        XCTAssertEqual(qualification.candidate.attestation.mode, "norn-signed-private")
        XCTAssertEqual(qualification.candidate.attestation.displayMode, "Norn-signed private")
        XCTAssertEqual(qualification.candidate.attestation.displayVerifier, "Norn private DSSE")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.schemaVersion, "norn.private-release-attestation/v1")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.keyID, "sha256:private-key")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.provenance.payload, "provenance-payload")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.provenance.signatures.first?.keyID, "sha256:private-key")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.sbom.payload, "sbom-payload")
        XCTAssertEqual(qualification.candidate.attestation.bundle?.sbom.signatures.first?.sig, "sbom-signature")

        let encoded = try JSONEncoder().encode(qualification)
        let roundTrip = try JSONDecoder().decode(NornReleaseQualification.self, from: encoded)
        XCTAssertEqual(roundTrip.candidate.attestation.mode, "norn-signed-private")
        XCTAssertEqual(roundTrip.candidate.attestation.bundle, qualification.candidate.attestation.bundle)
    }

    func testOperationsBuildsBoundedActiveQueryAndDecodesNonFractionalDate() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(
                request,
                status: 200,
                body: "{\"operations\":[\(Self.operationJSON(timestamp: "2026-08-07T18:20:00Z"))],\"count\":1}"
            )
        }

        let client = try await makeClient()
        let operations = try await client.operations(activeOnly: true, limit: 999)

        XCTAssertEqual(operations.count, 1)
        XCTAssertEqual(operations[0].updatedAt.timeIntervalSince1970, 1_786_126_800, accuracy: 0.001)
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(recorder.lastRequest?.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "active" })?.value, "true")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "limit" })?.value, "200")
    }

    func testServerErrorPreservesSafeProblemDetails() async throws {
        NornURLProtocol.setHandler { request in
            Self.response(request, status: 403, headers: ["X-Request-ID": "req-42"], body: "{\"error\":\"scope apps:exec is required\"}")
        }

        let client = try await makeClient()
        do {
            _ = try await client.releases()
            XCTFail("Expected an HTTP error")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .http(status: 403, message: "scope apps:exec is required", requestID: "req-42"))
        }
    }

    func testEventRequestUsesWSSBearerHeaderAndCursorWithoutTokenQuery() async throws {
        let client = try await makeClient()
        let request = try await client.eventRequest(after: 42)
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "wss")
        XCTAssertEqual(components.path, "/api/v1/events")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "after", value: "42")])
        XCTAssertNil(components.queryItems?.first(where: { $0.name == "token" }))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
    }

    func testEventStreamInfoUsesAuthenticatedV1RouteAndDecodesBounds() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"protocolVersion":1,"bounds":{"oldestCursor":80,"latestCursor":120,"retainedEvents":41,"prunedThroughCursor":79},"retentionPolicy":"database-retained","retention":{"mode":"unbounded","automaticPruning":false,"replayPageSize":500},"gapDetection":true,"heartbeatMinimumSeconds":10,"heartbeatMaximumSeconds":120,"filters":["types","apps"]}
            """)
        }

        let info = try await makeClient().eventStreamInfo()

        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/events/info")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-test-token")
        XCTAssertEqual(info.bounds.oldestCursor, 80)
        XCTAssertEqual(info.bounds.latestCursor, 120)
        XCTAssertEqual(info.bounds.prunedThroughCursor, 79)
        XCTAssertTrue(info.gapDetection)
    }

    func testEnrollmentStartsWithoutBearerAndMapsPendingExchangeByStableCode() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            if request.url?.path.hasSuffix("/exchange") == true {
                return Self.response(request, status: 409, body: """
                {"code":"enrollment_not_approved","detail":"enrollment is not approved"}
                """)
            }
            return Self.response(request, status: 201, body: """
            {"id":"ca761232-ed42-11ce-bacd-00aa0057b223","userCode":"ABCD-EFGH","verifier":"device-only-verifier","expiresAt":"2099-08-26T20:10:00Z","verificationPath":"/api/v1/enrollments/approve","pollPath":"/api/v1/enrollments/ca761232-ed42-11ce-bacd-00aa0057b223/exchange"}
            """)
        }

        let client = try NornEnrollmentClient(
            baseURL: try XCTUnwrap(URL(string: "https://norn.example")),
            session: makeSession()
        )
        let enrollment = try await client.start(.init(
            deviceName: "Studio Mac",
            platform: "macOS",
            model: "Mac14,3",
            appVersion: "2.22.0",
            publicKey: "base64url-x963-public-key",
            requestedScopes: ["api:read", "events:read"]
        ))

        XCTAssertEqual(enrollment.userCode, "ABCD-EFGH")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/enrollments")
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(recorder.lastBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["deviceName"] as? String, "Studio Mac")
        XCTAssertEqual(payload["requestedScopes"] as? [String], ["api:read", "events:read"])

        do {
            _ = try await client.exchange(enrollment)
            XCTFail("Expected enrollment to remain pending")
        } catch let error as NornEnrollmentClientError {
            XCTAssertEqual(error, .awaitingApproval)
        }
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/enrollments/ca761232-ed42-11ce-bacd-00aa0057b223/exchange")
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"))
    }

    func testEnrollmentDiscoversAuthorityCapabilitiesWithoutBearerBeforePairing() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"protocolVersion":1,"serverVersion":"fleet-authority","features":["fleet-authority-only-v1"],"auth":{"scopes":["api:read","api:write"],"websocketBearerHeader":false,"websocketQueryToken":false},"endpoints":{},"authority":"fleet-only"}
            """)
        }
        let client = try NornEnrollmentClient(
            baseURL: try XCTUnwrap(URL(string: "https://norn.example")),
            session: makeSession()
        )

        let capabilities = try await client.capabilities()

        XCTAssertEqual(recorder.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/capabilities")
        XCTAssertNil(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(capabilities.isFleetAuthorityOnly)
    }

    func testManagedCredentialRotationReplacesKeychainToken() async throws {
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in
            recorder.record(request, body: NornURLProtocol.body(of: request))
            return Self.response(request, status: 200, body: """
            {"token":"replacement-token","tokenId":"token-2","deviceId":"device-1","scopes":["api:read","events:read"],"expiresAt":"2099-09-25T20:10:00Z"}
            """)
        }
        let vault = TestCredentialVault(token: "old-token")
        let profile = NornServerProfile(name: "Test server", baseURL: try XCTUnwrap(URL(string: "https://norn.example")))
        let client = try NornClient(profile: profile, credentialVault: vault, session: makeSession())

        let issued = try await client.rotateCredential()

        XCTAssertEqual(issued.tokenID, "token-2")
        XCTAssertEqual(recorder.lastRequest?.url?.path, "/api/v1/auth/rotate")
        XCTAssertEqual(recorder.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer old-token")
        let savedToken = await vault.savedToken()
        XCTAssertEqual(savedToken, "replacement-token")
    }

    func testRejectsInsecureNonLoopbackProfile() async throws {
        let vault = TestCredentialVault(token: "scoped-test-token")
        let profile = NornServerProfile(name: "Remote", baseURL: try XCTUnwrap(URL(string: "http://norn.example")))
        do {
            _ = try NornClient(profile: profile, credentialVault: vault, session: makeSession())
            XCTFail("Expected insecure remote HTTP to be rejected")
        } catch let error as NornClientError {
            XCTAssertEqual(error, .invalidBaseURL)
        }
    }

    // Explicit lab run only. Never use the saved application profile or vault.
    func testSharedLocalExecutor() async throws {
        guard let file = ProcessInfo.processInfo.environment["NORN_LAB_SESSION"] else {
            throw XCTSkip("Requires the disposable shared launch fixture")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let info = try JSONDecoder().decode([String: String].self, from: data)
        let url = try XCTUnwrap(URL(string: info["url"] ?? ""))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil else {
            return XCTFail("Expected local test server")
        }
        let profile = NornServerProfile(name: "Disposable guest", baseURL: url)
        let client = try NornClient(profile: profile, credentialVault: TestCredentialVault(token: try XCTUnwrap(info["token"])), session: URLSession(configuration: .ephemeral))
        let caps = try await client.capabilities()
        XCTAssertTrue(caps.features.contains("launch-executor-local-v1"))
        XCTAssertEqual(caps.authenticatedPrincipal?.launchOperator, "author")
        let id = try XCTUnwrap(info["candidate"])
        let state = try await client.localDeployment(reviewID: id)
        XCTAssertEqual(state.revision, info["candidateRevision"])
        XCTAssertEqual(state.digest, info["candidateDigest"])
		let stateDiagnostics = try XCTUnwrap(state.diagnostics)
		XCTAssertTrue(["healthy", "unhealthy", "unknown", "idle"].contains(stateDiagnostics.health))
		XCTAssertTrue(stateDiagnostics.checkedAt.hasSuffix("Z"))
		XCTAssertTrue(["manual", "enabled", "paused", "unknown"].contains(stateDiagnostics.repair))
		XCTAssertTrue(["none", "verified", "rollback", "attention", "blocked", "unhealthy", "repair-paused", "unavailable"].contains(stateDiagnostics.alert))
        if ProcessInfo.processInfo.environment["NORN_LAB_VERIFY"] == "paused" {
            XCTAssertFalse(state.canDeploy)
            XCTAssertEqual(stateDiagnostics.health, "unhealthy")
            XCTAssertEqual(stateDiagnostics.alert, "unhealthy")
            XCTAssertEqual(state.activeRevision, info["combinedRevision"])
            return
        }
        if ProcessInfo.processInfo.environment["NORN_LAB_VERIFY"] == "paused-verified" {
            XCTAssertEqual(state.status, "verified")
            XCTAssertEqual(stateDiagnostics.health, "unhealthy")
            XCTAssertEqual(state.activeRevision, state.revision)
            XCTAssertFalse(state.canDeploy)
            XCTAssertFalse(state.canRecover)
            return
        }
        if ProcessInfo.processInfo.environment["NORN_LAB_VERIFY"] == "repair-paused" {
            XCTAssertEqual(state.status, "ready")
            XCTAssertEqual(state.activeRevision, info["combinedRevision"])
            XCTAssertEqual(stateDiagnostics.health, "healthy")
            XCTAssertEqual(stateDiagnostics.repair, "paused")
            XCTAssertEqual(stateDiagnostics.alert, "repair-paused")
            XCTAssertFalse(state.canDeploy)
            XCTAssertFalse(state.canRecover)
            return
        }
        if ProcessInfo.processInfo.environment["NORN_LAB_VERIFY"] == "interrupted" {
            XCTAssertEqual(state.status, "attention")
            XCTAssertTrue(state.canRecover)
            XCTAssertFalse(state.canDeploy)
            XCTAssertEqual(state.timeline?.first?.stage, "verifying")
            XCTAssertEqual(state.activeRevision, info["combinedRevision"])
            return
        }
        if ProcessInfo.processInfo.environment["NORN_LAB_VERIFY"] == "1" {
            XCTAssertEqual(stateDiagnostics.health, "healthy")
            XCTAssertEqual(stateDiagnostics.alert, "verified")
            XCTAssertEqual(state.timeline?.first?.stage, "verified")
            XCTAssertTrue(state.timeline?.contains(where: { $0.reason == "worker_canary_failed" }) == true)
            if ProcessInfo.processInfo.environment["NORN_LAB_INTERRUPTED"] == "1" {
                let startingIDs = state.timeline?.filter { $0.stage == "starting" }.map(\.operationId) ?? []
                XCTAssertEqual(startingIDs.count, 3)
                XCTAssertEqual(Set(startingIDs).count, 3)
                let rolledBackReasons = state.timeline?.filter { $0.stage == "rolled-back" }.map(\.reason) ?? []
                XCTAssertEqual(rolledBackReasons, ["interrupted_attempt", "worker_canary_failed"])
            }
            XCTAssertEqual(state.status, "verified")
            XCTAssertEqual(state.activeRevision, state.revision)
            XCTAssertFalse(state.canDeploy)
            return
        }
        guard state.canDeploy, state.status == "ready", state.activeRevision == info["combinedRevision"],
              state.revision == info["candidateRevision"], state.digest == info["candidateDigest"] else {
            return XCTFail("Unexpected baseline or grant")
        }
        let request = NornLocalDeploymentRequest(action: "deploy", digest: state.digest, revision: state.revision, artifact: state.artifact, target: state.target)
        let key = UUID().uuidString.lowercased()
        let result = try await client.performLocalDeployment(reviewID: id, request: request, idempotencyKey: key)
        XCTAssertEqual(result.status, "rolled-back")
        XCTAssertEqual(result.reason, "worker_canary_failed")
        XCTAssertEqual(result.activeRevision, info["combinedRevision"])
		let resultDiagnostics = try XCTUnwrap(result.diagnostics)
		XCTAssertEqual(resultDiagnostics.health, "healthy")
		XCTAssertEqual(resultDiagnostics.repair, stateDiagnostics.repair)
		XCTAssertEqual(resultDiagnostics.alert, "rollback")
		XCTAssertTrue(resultDiagnostics.checkedAt.hasSuffix("Z"))
        let replay = try await client.performLocalDeployment(reviewID: id, request: request, idempotencyKey: key)
		let replayDiagnostics = try XCTUnwrap(replay.diagnostics)
		XCTAssertEqual(replayDiagnostics.health, resultDiagnostics.health)
		XCTAssertEqual(replayDiagnostics.repair, resultDiagnostics.repair)
		XCTAssertEqual(replayDiagnostics.alert, resultDiagnostics.alert)
		XCTAssertTrue(replayDiagnostics.checkedAt.hasSuffix("Z"))
		var stableReplay = replay
		stableReplay.diagnostics = nil
		var stableResult = result
		stableResult.diagnostics = nil
		XCTAssertEqual(stableReplay, stableResult)
    }

    func testContainedLifecycleStartHistoryReadsExactHistoricalPrefix() async throws {
        let (operation, id, challenge) = try approvedContainedOperation()
        let body = containedStartHistoryJSON(id: id, challenge: challenge)
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/lifecycle/contained/operations/\(id)/start-history")
            return Self.response(request, status: 200, body: body)
        }

        let history = try await makeClient().containedLifecycleStartHistory(operation: operation)
        XCTAssertEqual(history.schemaVersion, NornContainedStartHistory.schema)
        XCTAssertNotNil(history.start)
        XCTAssertNil(history.observed)
        XCTAssertFalse(history.authorizesApply)
        XCTAssertFalse(history.releasesFence)
    }

    func testContainedLifecycleStartHistoryRejectsStaleDeniedAndNoncontiguousResults() async throws {
        let (operation, id, challenge) = try approvedContainedOperation()
        let valid = containedStartHistoryJSON(id: id, challenge: challenge)
        for invalid in [
            valid.replacingOccurrences(of: "11:02:00Z", with: "10:02:04Z"),
            valid.replacingOccurrences(of: "contained://target", with: "contained://wrong"),
            valid.replacingOccurrences(of: "\"operationId\":\"\(id)\"", with: "\"operationId\":\"stale\""),
            valid.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":true"),
            valid.replacingOccurrences(of: "\"start\":", with: "\"extra\":false,\"start\":"),
            valid.replacingOccurrences(of: ",\"start\":{\"gateway\"", with: ",\"observed\":{\"gateway\"")
        ] {
            NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: invalid) }
            do { _ = try await makeClient().containedLifecycleStartHistory(operation: operation); XCTFail("invalid start history accepted") }
            catch NornClientError.invalidResponse { }
        }

        let recorder = RequestRecorder()
        let ineligible = try JSONDecoder().decode(
            NornFleetLifecycleRecord.self,
            from: Data(Self.approvedContainedOperationJSON(id: id, challenge: challenge).replacingOccurrences(of: "\"action\":\"install\"", with: "\"action\":\"change\"").utf8)
        )
        NornURLProtocol.setHandler { request in recorder.record(request, body: nil); return Self.response(request, status: 200, body: valid) }
        do { _ = try await makeClient().containedLifecycleStartHistory(operation: ineligible); XCTFail("ineligible operation requested") }
        catch NornClientError.invalidResponse { }
        let approvedJSON = Self.approvedContainedOperationJSON(id: id, challenge: challenge)
        let deniedJSON = String(approvedJSON.dropLast()) + """
        ,"approvalDenial":{"schemaVersion":"norn.fleet-lifecycle-approval-denial/v1","operationId":"\(id)","targetId":"target","recordedAt":"2026-12-25T10:03:00Z","evidence":{"decision":"deny","challengeSha256":"\(challenge)","workflowSha256":"sha","sourceCommit":"source","transcriptSha256":"sha","observedAt":"2026-12-25T10:03:00Z","reviewRunId":42,"requestRunId":1,"repositoryId":1,"environmentId":1,"reviewerId":1},"authorizesApply":false,"releasesFence":false}}
        """
        let denied = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(deniedJSON.utf8))
        do { _ = try await makeClient().containedLifecycleStartHistory(operation: denied); XCTFail("denied operation requested") }
        catch NornClientError.invalidResponse { }
        XCTAssertEqual(recorder.requestCount, 0)
    }

    private func approvedContainedOperation() throws -> (NornFleetLifecycleRecord, String, String) {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let challenge = String(repeating: "a", count: 64)
        return (try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(Self.approvedContainedOperationJSON(id: id, challenge: challenge).utf8)), id, challenge)
    }

    private static func approvedContainedOperationJSON(id: String, challenge: String) -> String {
        """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"executing","revision":2,"sourceCommit":"source","approvalChallenge":{"schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1","binding":{"schemaVersion":"norn.fleet-lifecycle-approval-binding/v1","operationId":"\(id)","targetId":"target","target":{"provider":"none","providerAccount":"isolated-loopback","stateBackend":"contained://qualification/11111111-1111-4111-8111-111111111111"},"action":"install","sourceCommit":"source","planRunId":1,"verificationAttemptId":"22222222-2222-4222-8222-222222222222","plan":{"digest":"plan","account":"isolated-loopback","state":{"lineage":"contained","serial":1,"backendVersion":"v1"}}},"bindingJson":"{}","bindingSha256":"\(challenge)","requestedBy":"operator","requestedAt":"2026-12-25T10:00:00Z","requiresFreshStateVerification":true,"approved":true,"authorizesApply":false},"approvalReview":{"challengeSha256":"\(challenge)","reviewRunId":42,"githubRunUrl":"local-review://approval","observedAt":"2026-12-25T10:01:00Z","recordedAt":"2026-12-25T10:01:00Z","requiresFreshStateVerification":true,"authorizesApply":false}}
        """
    }

    private func containedStartHistoryJSON(id: String, challenge: String) -> String {
        let digest = String(repeating: "b", count: 64)
        let grant = String(repeating: "c", count: 64)
        func phase(_ schema: String, recordedAt: String) -> String {
            """
            {"gateway":{"grant":{"targetId":"target","operationId":"\(id)","generation":7,"holder":"local-operator","grantSha256":"\(grant)"},"revision":0,"admittedAt":"2026-12-25T10:02:00Z","expiresAt":"2026-12-25T11:02:00Z","observedAt":"2026-12-25T10:02:01Z","startedAt":"2026-12-25T10:02:02Z"},"grantSha256":"\(grant)","schemaVersion":"\(schema)","attempt":{"binding":{"operationId":"\(id)","targetId":"target","backend":"contained://target","stateBackend":"contained://qualification/11111111-1111-4111-8111-111111111111","sourceCommit":"source","planDigest":"plan","challengeSha256":"\(challenge)","reviewRunId":42,"fenceGeneration":9,"authorityEpoch":11},"invocationId":"invocation","executorId":"executor","gatewayGeneration":7,"gatewayHolder":"local-operator","preflightSha256":"\(digest)","gatewaySha256":"\(digest)","expiresAt":"2026-12-25T10:02:45Z"},"bindingSha256":"\(digest)","recordedAt":"\(recordedAt)","authorizesApply":false,"releasesFence":false}
            """
        }
        return """
        {"schemaVersion":"norn.contained-lifecycle-start-history/v1","operationId":"\(id)","admission":\(phase("norn.contained-lifecycle-admission/v1", recordedAt: "2026-12-25T10:02:00Z")),"start":\(phase("norn.contained-lifecycle-start/v1", recordedAt: "2026-12-25T10:02:02Z")),"authorizesApply":false,"releasesFence":false}
        """
    }

    func testContainedLifecycleBotRequestReadsExactVerifiedShapeWithoutExposingSignature() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let challenge = String(repeating: "a", count: 64)
        let operationJSON = """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"planned","revision":1,"sourceCommit":"source","approvalChallenge":{"schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1","binding":{"schemaVersion":"norn.fleet-lifecycle-approval-binding/v1","operationId":"\(id)","targetId":"target","target":{"provider":"none","providerAccount":"isolated-loopback","stateBackend":"contained://qualification/11111111-1111-4111-8111-111111111111"},"action":"install","sourceCommit":"source","planRunId":1,"verificationAttemptId":"22222222-2222-4222-8222-222222222222","plan":{"digest":"plan","account":"isolated-loopback","state":{"lineage":"contained","serial":1,"backendVersion":"v1"}}},"bindingJson":"{}","bindingSha256":"\(challenge)","requestedBy":"operator","requestedAt":"now","requiresFreshStateVerification":true,"approved":false,"authorizesApply":false}}
        """
        let operation = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(operationJSON.utf8))
        let body = """
        {"operationId":"\(id)","targetId":"target","challengeSha256":"\(challenge)","requestRunId":42,"observedUnixMicros":1770000000000000,"signature":"\(String(repeating: "b", count: 128))"}
        """
        NornURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/fleet/lifecycle/contained/operations/\(id)/bot-request")
            return Self.response(request, status: 200, body: body)
        }
        let value = try await makeClient().containedLifecycleBotRequest(operation: operation)
        XCTAssertEqual(value.requestRunId, 42)
        XCTAssertEqual(value.observedUnixMicros, 1_770_000_000_000_000)
    }

    func testContainedLifecycleBotRequestRejectsChangedIdentityShapeAndIneligibleOperations() async throws {
        let id = "01234567-89ab-4cde-8123-456789abcdef"
        let challenge = String(repeating: "a", count: 64)
        let template = """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(id)","targetId":"target","action":"install","phase":"planned","revision":1,"sourceCommit":"source","approvalChallenge":{"schemaVersion":"norn.fleet-lifecycle-approval-challenge/v1","binding":{"schemaVersion":"norn.fleet-lifecycle-approval-binding/v1","operationId":"\(id)","targetId":"target","target":{"provider":"none","providerAccount":"isolated-loopback","stateBackend":"contained://qualification/11111111-1111-4111-8111-111111111111"},"action":"install","sourceCommit":"source","planRunId":1,"verificationAttemptId":"22222222-2222-4222-8222-222222222222","plan":{"digest":"plan","account":"isolated-loopback","state":{"lineage":"contained","serial":1,"backendVersion":"v1"}}},"bindingJson":"{}","bindingSha256":"\(challenge)","requestedBy":"operator","requestedAt":"now","requiresFreshStateVerification":true,"approved":false,"authorizesApply":false}}
        """
        let operation = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(template.utf8))
        let invalid = """
        {"operationId":"\(id)","targetId":"different","challengeSha256":"\(challenge)","requestRunId":42,"observedUnixMicros":1,"signature":"\(String(repeating: "b", count: 128))","extra":false}
        """
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: invalid) }
        do { _ = try await makeClient().containedLifecycleBotRequest(operation: operation); XCTFail("changed bot request accepted") }
        catch NornClientError.invalidResponse { }

        let extraOnly = invalid.replacingOccurrences(of: "different", with: "target")
        NornURLProtocol.setHandler { request in Self.response(request, status: 200, body: extraOnly) }
        do { _ = try await makeClient().containedLifecycleBotRequest(operation: operation); XCTFail("unexpected field accepted") }
        catch NornClientError.invalidResponse { }

        let ineligible = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: Data(template.replacingOccurrences(of: "\"action\":\"install\"", with: "\"action\":\"change\"").utf8))
        let recorder = RequestRecorder()
        NornURLProtocol.setHandler { request in recorder.record(request, body: nil); return Self.response(request, status: 200, body: invalid) }
        do { _ = try await makeClient().containedLifecycleBotRequest(operation: ineligible); XCTFail("ineligible operation requested") }
        catch NornClientError.invalidResponse { }
        XCTAssertEqual(recorder.requestCount, 0)
    }

    func testDisposableContainedHandoff() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["NORN_TEST_HANDOFF_PORT"] else { throw XCTSkip("Requires a disposable local review installation") }
        let port = try XCTUnwrap(UInt16(raw))
        let id = try XCTUnwrap(env["NORN_TEST_HANDOFF_OPERATION"])
        let phase = try XCTUnwrap(env["NORN_TEST_HANDOFF_PHASE"])
        let file = try XCTUnwrap(env["NORN_TEST_HANDOFF_TOKEN_FILE"])
        let token = try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try NornClient(profile: NornServerProfile(name: "Disposable review", baseURL: url),
                                    credentialVault: TestCredentialVault(token: token), session: session)
        let caps = try await client.capabilities()
        XCTAssertTrue(caps.features.contains("fleet-lifecycle-contained-bot-request-v1"))
        let directory = try await client.fleetLifecycleDirectory(cursor: "")
        let item = try XCTUnwrap(directory.items.first { $0.id == id })
        let operation = try await client.fleetLifecycleOperation(id: item.id)
        XCTAssertNil(operation.effectStart)
        switch phase {
        case "pending":
            let receipt = try await client.containedLifecycleBotRequest(operation: operation)
            XCTAssertEqual(receipt.operationId, id)
            XCTAssertNil(operation.approvalReviewSelection)
        case "history":
            XCTAssertTrue(caps.features.contains("fleet-lifecycle-contained-start-history-v1"))
            let history = try await client.containedLifecycleStartHistory(operation: operation)
            XCTAssertNotNil(history.start)
            XCTAssertNotNil(history.observed)
            XCTAssertFalse(history.authorizesApply)
            XCTAssertFalse(history.releasesFence)
        case "approve":
            XCTAssertNotNil(operation.approvalReview)
            XCTAssertNil(operation.approvalDenial)
        case "deny":
            XCTAssertNotNil(operation.approvalDenial)
            XCTAssertNil(operation.approvalReview)
        default: XCTFail("Unexpected handoff state")
        }
    }

    func testSharedApplicationObservation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawPort = env["NORN_TEST_APP_PORT"] else {
            throw XCTSkip("Requires a disposable local application observation")
        }
        let port = try XCTUnwrap(UInt16(rawPort))
        let tokenFile = try XCTUnwrap(env["NORN_TEST_APP_TOKEN_FILE"])
        let operationID = try XCTUnwrap(env["NORN_TEST_APP_OPERATION"])
        let targetID = try XCTUnwrap(env["NORN_TEST_APP_TARGET"])
        let responseDigest = try XCTUnwrap(env["NORN_TEST_APP_RESPONSE"])
        let observedAt = try XCTUnwrap(env["NORN_TEST_APP_OBSERVED"])
        let token = try String(contentsOfFile: tokenFile, encoding: .utf8)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Norn-Fixture-Client": "mac"]
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try NornClient(
            profile: NornServerProfile(name: "Disposable application observation", baseURL: url),
            credentialVault: TestCredentialVault(token: token),
            session: session
        )

        let operation = try await client.fleetLifecycleOperation(id: operationID)
        let observation = try XCTUnwrap(operation.workloadObservation)
        XCTAssertEqual(operation.id, operationID)
        XCTAssertEqual(operation.targetId, targetID)
        XCTAssertTrue(["install", "change"].contains(operation.action))
        XCTAssertEqual(observation.operationId, operationID)
        XCTAssertEqual(observation.targetId, targetID)
        XCTAssertEqual(observation.responseSha256, responseDigest)
        XCTAssertEqual(observation.observedAt, observedAt)
        XCTAssertTrue(observation.applicationRequestVerified)
        XCTAssertFalse(observation.currentReadinessEstablished)
        XCTAssertEqual(operation.scopedTerminalObservation?.workloadReadiness, "not_checked")
        XCTAssertNil(operation.planVerification?.retry)
        XCTAssertNil(operation.planVerification?.claimedRetry)
        XCTAssertNil(operation.releasePreflightObservation)
        XCTAssertNil(operation.handoffObservation)
        XCTAssertFalse(observation.authorizesApply)
        XCTAssertFalse(observation.releasesFence)
    }

    private func makeClient() async throws -> NornClient {
        let profile = NornServerProfile(name: "Test server", baseURL: try XCTUnwrap(URL(string: "https://norn.example")))
        return try NornClient(profile: profile, credentialVault: TestCredentialVault(token: "scoped-test-token"), session: makeSession())
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NornURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func response(
        _ request: URLRequest,
        status: Int,
        headers: [String: String] = [:],
        body: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://norn.example")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (response, Data(body.utf8))
    }

    private static func operationJSON(timestamp: String) -> String {
        """
        {"id":"op-1","kind":"platform.upgrade","status":"queued","startedAt":"\(timestamp)","updatedAt":"\(timestamp)","payload":{"mode":"proxy","drainMode":"wait"}}
        """
    }

    private static func launchReceiptJSON(status: String, reviewID: String = "review-1") -> String {
        """
        {"reviewId":"\(reviewID)","digest":"sha256:abc","status":"\(status)","requester":"operator-1","decider":"admin-1","updatedAt":"2026-12-24T18:30:00Z"}
        """
    }

    private static let serviceManifestJSON = """
    {"version":1,"generatedAt":"2026-09-18T12:00:00Z","networkMode":"tailnet","services":[{"name":"norn-ha-toy-web","app":"norn-ha-toy","process":"web","type":"web","status":"passing","reachability":{"endpointScope":"tailnet","instanceScope":"private","exposure":"internal","routable":true}}]}
    """

	private static let localReviewID = String(repeating: "a", count: 32)
	private static let localDigest = "sha256:\(String(repeating: "b", count: 64))"
	private static let localRevision = String(repeating: "c", count: 40)
	private static let localArtifact = "sha256:\(String(repeating: "d", count: 64))"
	private static let localDeploymentJSON = """
	{"reviewId":"\(localReviewID)","digest":"\(localDigest)","revision":"\(localRevision)","artifact":"\(localArtifact)","target":"local-guest","status":"ready","operationId":"local-operation-1","activeRevision":"","observedAt":"","reason":"","canDeploy":true,"canRecover":false}
	"""
}

private actor TestCredentialVault: NornCredentialVault {
	private var credential: NornCredential?

    init(token: String) {
		credential = try! NornCredential(accessToken: token)
    }

    func credential(for identifier: String) -> NornCredential? {
        credential
    }

	func store(_ credential: NornCredential, for identifier: String) {
		self.credential = credential
	}

	func removeCredential(for identifier: String) {
		credential = nil
	}

	func savedToken() -> String? {
		credential?.accessToken
	}
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var request: URLRequest?
    private var body: Data?
    private var count = 0

    var requestCount: Int { lock.withLock { count } }

    var lastRequest: URLRequest? {
        lock.withLock { request }
    }

    var lastBody: Data? {
        lock.withLock { body }
    }

    func record(_ request: URLRequest, body: Data?) {
        lock.withLock {
            self.request = request
            self.body = body
            count += 1
        }
    }
}

private final class NornURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerStore = HandlerStore()

    static func setHandler(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        handlerStore.handler = handler
    }

    static func reset() {
        handlerStore.handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handlerStore.handler else {
                throw URLError(.badServerResponse)
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var body = Data()
        let bufferSize = 1_024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            guard count > 0 else { break }
            body.append(buffer, count: count)
        }
        return body
    }

    private final class HandlerStore: @unchecked Sendable {
        private let lock = NSLock()
        private var storedHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
            get { lock.withLock { storedHandler } }
            set { lock.withLock { storedHandler = newValue } }
        }
    }
}
