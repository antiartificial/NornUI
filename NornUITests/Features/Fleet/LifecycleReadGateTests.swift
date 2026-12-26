import XCTest
@testable import NornUI

@MainActor
final class LifecycleReadGateTests: XCTestCase {
    func testIncompatibleLifecycleRoutesOnlyWarnForAdvertisedFeatures() {
        let feature = "fleet-lifecycle-read-v1"
        let endpoint = "fleetLifecycleOperation"
        let path = "/api/v1/fleet/lifecycle/operations/{operationID}"
        XCTAssertFalse(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [], endpoints: [:]))
        XCTAssertFalse(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [endpoint: path]))
        XCTAssertTrue(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [:]))
        XCTAssertTrue(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [endpoint: "/wrong"]))
        XCTAssertFalse(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [], endpoints: [endpoint: "/wrong"]))
    }

    func testTopologyRequestAndDiagnosticAdvertisedRoutesAreChecked() {
        let root = "/api/v1/fleet/lifecycle/operations/{operationID}/topology-draft-requests/{draftID}"
        for (feature, endpoint, path) in [
            ("fleet-lifecycle-topology-draft-directory-v1", "fleetLifecycleTopologyDraftDirectory", "/api/v1/fleet/lifecycle/operations/{operationID}/topology-draft-requests"),
            ("fleet-lifecycle-topology-draft-request-v1", "fleetLifecycleTopologyDraftRequest", root),
            ("fleet-lifecycle-topology-draft-diagnostic-v1", "fleetLifecycleTopologyDraftDiagnostic", root + "/diagnostic")
        ] {
            XCTAssertFalse(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [endpoint: path]))
            XCTAssertTrue(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [endpoint: "/wrong"]))
            XCTAssertTrue(LifecycleRouteCompatibility.hasIncompatibleRoute(features: [feature], endpoints: [:]))
        }
    }

    func testRequestActorBindingNeverPromotesAnUnboundPendingRequest() {
        let binding = String(repeating: "a", count: 64)
        XCTAssertTrue(LifecycleRequestActorBinding.canRetry(binding, supported: true))
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry(binding, supported: false))
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry(nil, supported: true))
        XCTAssertTrue(LifecycleRequestActorBinding.canRetry(nil, supported: false))
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry("invalid", supported: true))
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry(binding + "\n", supported: true))
    }

    func testPendingLifecycleRequestSurvivesLegacyRestoreAndRejectsInvalidIdentity() throws {
        let target = "tgt_" + String(repeating: "a", count: 64)
        let source = String(repeating: "b", count: 40)
        let key = UUID().uuidString.lowercased()
        let old = """
        {"authority":"https://authority.example","request":{"targetId":"\(target)","action":"refresh","sourceCommit":"\(source)"},"key":"\(key)"}
        """
        let legacy = try XCTUnwrap(LifecyclePendingRequest.decodeStored(old))
        XCTAssertNil(legacy.actorBinding)
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry(legacy.actorBinding, supported: true))
        let bound = LifecyclePendingRequest(authority: legacy.authority, request: legacy.request, key: key, actorBinding: String(repeating: "c", count: 64))
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(bound), encoding: .utf8))
        XCTAssertEqual(LifecyclePendingRequest.decodeStored(encoded)?.actorBinding, bound.actorBinding)
        XCTAssertNil(LifecyclePendingRequest.decodeStored(old.replacingOccurrences(of: target, with: "invalid")))
        XCTAssertNil(LifecyclePendingRequest.decodeStored(old.replacingOccurrences(of: "refresh", with: "invalid")))
        XCTAssertNil(LifecyclePendingRequest.decodeStored(old.replacingOccurrences(of: "https://authority.example", with: "https://user:secret@authority.example")))
        XCTAssertNil(LifecyclePendingRequest.decodeStored(encoded.replacingOccurrences(of: String(repeating: "c", count: 64), with: "invalid")))
    }

    func testPendingTargetRegistrationKeepsLegacyIdentityAndValidatesBinding() throws {
        let key = UUID().uuidString.lowercased()
        let raw = """
        {"authority":"https://authority.example","request":{"provider":"digitalocean","providerAccount":"account","stateBackend":"s3://bucket/state","aliases":["environment:staging"]},"key":"\(key)"}
        """
        let old = try XCTUnwrap(LifecyclePendingTargetRegistration.decodeStored(raw))
        XCTAssertNil(old.actorBinding)
        XCTAssertFalse(LifecycleRequestActorBinding.canRetry(old.actorBinding, supported: true))
        let value = LifecyclePendingTargetRegistration(authority: old.authority, request: old.request, key: key, actorBinding: String(repeating: "a", count: 64))
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(value), encoding: .utf8))
        XCTAssertEqual(LifecyclePendingTargetRegistration.decodeStored(encoded)?.actorBinding, value.actorBinding)
        XCTAssertNil(LifecyclePendingTargetRegistration.decodeStored(encoded.replacingOccurrences(of: String(repeating: "a", count: 64), with: "invalid")))
        XCTAssertNil(LifecyclePendingTargetRegistration.decodeStored(raw.replacingOccurrences(of: "s3://bucket/state", with: "s3://secret@bucket/state")))
    }

    func testLateSetupResponsesCannotConsumeChangedConnectionOrRetainedRequest() throws {
        let target = "tgt_" + String(repeating: "a", count: 64)
        let request = NornFleetLifecycleRequest(targetId: target, action: "refresh", sourceCommit: String(repeating: "b", count: 40))
        let original = LifecyclePendingRequest(authority: "https://authority.example", request: request, key: UUID().uuidString.lowercased(), actorBinding: nil)
        let replacement = LifecyclePendingRequest(authority: original.authority, request: request, key: UUID().uuidString.lowercased(), actorBinding: nil)
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(original), encoding: .utf8))
        let restored = try XCTUnwrap(LifecyclePendingRequest.decodeStored(encoded))
        XCTAssertTrue(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: original, retained: restored))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 2, original: original, retained: restored))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: nil, original: original, retained: restored))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: original, retained: replacement))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: original, retained: nil))

        let targetRequest = try XCTUnwrap(NornFleetTargetRegistration.make(account: "account", backend: "s3://bucket/state", alias: "environment:staging"))
        let registration = LifecyclePendingTargetRegistration(authority: original.authority, request: targetRequest, key: original.key, actorBinding: nil)
        let different = LifecyclePendingTargetRegistration(authority: "https://other.example", request: targetRequest, key: original.key, actorBinding: nil)
        XCTAssertTrue(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: registration, retained: registration))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 2, original: registration, retained: registration))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: registration, retained: different))

        let inspection = LifecyclePendingInspection(authority: original.authority, operation: UUID().uuidString.lowercased(),
            attempt: UUID().uuidString.lowercased(), replaces: "")
        let replacementInspection = LifecyclePendingInspection(authority: original.authority, operation: inspection.operation,
            attempt: UUID().uuidString.lowercased(), replaces: inspection.attempt)
        let retained = try XCTUnwrap(String(data: JSONEncoder().encode(inspection), encoding: .utf8))
        let decoded = try LifecyclePendingInspection.decodeStored(retained)
        XCTAssertTrue(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: inspection, retained: decoded))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 2, original: inspection, retained: decoded))
        XCTAssertFalse(LifecyclePendingResponseFence.permits(issued: 1, current: 1, original: inspection, retained: replacementInspection))
    }
    func testContainmentDiagnosticsDistinguishUnavailableFromUnconfirmed() {
        XCTAssertTrue(LifecyclePreflightPresentation.description(for: "containment_unavailable").contains("containment is unavailable"))
        XCTAssertTrue(LifecyclePreflightPresentation.description(for: "containment_unconfirmed").contains("could not confirm"))
    }
    func testProtectedScopeDiagnosticDoesNotClaimAnUnreportedCause() {
        XCTAssertTrue(LifecyclePreflightPresentation.description(for: "load_balancer_vpc_unknown").contains("unknown or missing"))
        XCTAssertTrue(LifecyclePreflightPresentation.description(for: "load_balancer_vpc_protected").contains("protected VPC"))
        let message = LifecyclePreflightPresentation.description(for: "protected_scope_unconfirmed")
        XCTAssertTrue(message.contains("management-scope evidence"))
        XCTAssertTrue(message.contains("VPC and tag associations"))
        XCTAssertTrue(message.contains("cause was not reported"))
    }
    func testSetupActivitiesAreExclusiveUntilTheMatchingActionFinishes() {
        for activity in [LifecycleSetupGate.Activity.selection, .registration, .request] {
            var gate = LifecycleSetupGate()
            XCTAssertTrue(gate.begin(activity))
            for other in [LifecycleSetupGate.Activity.selection, .registration, .request] {
                XCTAssertFalse(gate.begin(other))
                if other != activity {
                    gate.finish(other)
                    XCTAssertEqual(gate.active, activity)
                }
            }
            gate.finish(activity)
            XCTAssertNil(gate.active)
            XCTAssertTrue(gate.begin(.request))
        }
    }

    func testReaderIdentityChangesWithAuthorityOrProfile() {
        let profile = UUID()
        let original = LifecycleReaderIdentity(profileID: profile, authority: "https://one.example")
        XCTAssertEqual(original, LifecycleReaderIdentity(profileID: profile, authority: "https://one.example"))
        XCTAssertNotEqual(original, LifecycleReaderIdentity(profileID: profile, authority: "https://two.example"))
        XCTAssertNotEqual(original, LifecycleReaderIdentity(profileID: UUID(), authority: "https://one.example"))
    }

    func testPendingInspectionStorageNeverTreatsCorruptDataAsEmpty() throws {
        XCTAssertNil(try LifecyclePendingInspection.decodeStored(""))
        let pending = LifecyclePendingInspection(authority: "https://authority.example",
            operation: "11111111-1111-4111-8111-111111111111",
            attempt: "22222222-2222-4222-8222-222222222222", replaces: "")
        let raw = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        let restored = try XCTUnwrap(LifecyclePendingInspection.decodeStored(raw))
        XCTAssertEqual(restored.operation, pending.operation)
        XCTAssertEqual(restored.attempt, pending.attempt)
        for invalid in (["{", "{}", String(repeating: "x", count: 8193),
                         raw.replacingOccurrences(of: pending.attempt, with: "invalid"),
                         raw.replacingOccurrences(of: "{", with: "{\"unexpected\":true,"),
                         raw.replacingOccurrences(of: "\"replaces\":\"\"", with: "\"replaces\":\"\(pending.attempt)\"")]) {
            XCTAssertThrowsError(try LifecyclePendingInspection.decodeStored(invalid))
        }
    }

    func testUnconfirmedRequestsSurviveRoundTripAndKeepAuthorityAndKind() throws {
        let operation = "11111111-1111-4111-8111-111111111111"
        let launch = LifecycleUnconfirmedRequest(authority: "https://one.example", operation: operation, kind: .planLaunch)
        let execution = LifecycleUnconfirmedRequest(authority: "https://one.example", operation: operation, kind: .execution)
        let otherAuthority = LifecycleUnconfirmedRequest(authority: "https://two.example", operation: operation, kind: .execution)
        let saved = try LifecycleUnconfirmedRequest.encodeStored([launch, execution, otherAuthority])
        var restored = try LifecycleUnconfirmedRequest.decodeStored(saved)
        XCTAssertEqual(restored, [launch, execution, otherAuthority])
        restored.remove(execution)
        XCTAssertEqual(try LifecycleUnconfirmedRequest.decodeStored(LifecycleUnconfirmedRequest.encodeStored(restored)), [launch, otherAuthority])
        XCTAssertEqual(try LifecycleUnconfirmedRequest.decodeStored(""), [])
    }

    func testUnconfirmedRequestsRejectCorruptOrAmbiguousStorage() throws {
        let operation = "11111111-1111-4111-8111-111111111111"
        let pending = LifecycleUnconfirmedRequest(authority: "https://one.example", operation: operation, kind: .execution)
        let raw = try LifecycleUnconfirmedRequest.encodeStored([pending])
        let object = String(raw.dropFirst().dropLast())
        for invalid in ["{", "{}", String(repeating: "x", count: 65537),
                        "[\(object),\(object)]", raw.replacingOccurrences(of: operation, with: "invalid"),
                        raw.replacingOccurrences(of: "execution", with: "unknown"),
                        raw.replacingOccurrences(of: "{", with: "{\"extra\":true,")] {
            XCTAssertThrowsError(try LifecycleUnconfirmedRequest.decodeStored(invalid))
        }
    }

    func testStageReadbackConfirmsOnlyMatchingOperationAndStage() {
        let pending = LifecyclePendingStage(operationID: "operation-a", stage: "plan")
        XCTAssertTrue(pending.isConfirmed(operationID: "operation-a", stages: ["plan", "admit"]))
        XCTAssertFalse(pending.isConfirmed(operationID: "operation-a", stages: ["admit"]))
        XCTAssertFalse(pending.isConfirmed(operationID: "operation-b", stages: ["plan"]))
        var pendingRequests: Set<LifecyclePendingStage> = [pending, .init(operationID: "operation-b", stage: "plan")]
        pendingRequests = pendingRequests.filter { !$0.isConfirmed(operationID: "operation-a", stages: ["plan"]) }
        XCTAssertEqual(pendingRequests, [.init(operationID: "operation-b", stage: "plan")])
    }

    func testPlanSelectionReadbackRequiresExactOperationAndRun() {
        let pending = LifecyclePendingRun(operationID: "one", runID: 10)
        XCTAssertTrue(pending.isConfirmed(operationID: "one", runID: 10))
        XCTAssertFalse(pending.isConfirmed(operationID: "two", runID: 10))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", runID: 11))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", runID: nil))
    }

    func testStoredPlanSelectionSurvivesReopenAndRequiresExactReadback() throws {
        let pending = LifecycleStoredPlanSelection(authority: "https://one.example",
            operation: "11111111-1111-4111-8111-111111111111", runID: 42)
        let raw = try pending.encoded()
        let restored = try XCTUnwrap(LifecycleStoredPlanSelection.decodeStored(raw))
        XCTAssertEqual(restored, pending)
        XCTAssertTrue(restored.isConfirmed(authority: pending.authority, operation: pending.operation, runID: 42))
        XCTAssertFalse(restored.isConfirmed(authority: "https://two.example", operation: pending.operation, runID: 42))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: "22222222-2222-4222-8222-222222222222", runID: 42))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: pending.operation, runID: 43))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: pending.operation, runID: nil))
        XCTAssertNil(try LifecycleStoredPlanSelection.decodeStored(""))
        for invalid in ["{", "{}", String(repeating: "x", count: 8193),
                        raw.replacingOccurrences(of: pending.operation, with: "invalid"),
                        raw.replacingOccurrences(of: "42", with: "0"),
                        raw.replacingOccurrences(of: "{", with: "{\"unexpected\":true,")] {
            XCTAssertThrowsError(try LifecycleStoredPlanSelection.decodeStored(invalid))
        }
    }

    func testPlanVerificationReadbackRequiresMatchingRunAndRetryPredecessor() {
        let initial = LifecyclePendingVerification(operationID: "one", runID: 10, previousAttemptID: nil)
        let retry = LifecyclePendingVerification(operationID: "one", runID: 10, previousAttemptID: "attempt-a")
        XCTAssertTrue(initial.isConfirmed(operationID: "one", runID: 10, previousAttemptID: nil))
        XCTAssertFalse(initial.isConfirmed(operationID: "two", runID: 10, previousAttemptID: nil))
        XCTAssertFalse(initial.isConfirmed(operationID: "one", runID: 11, previousAttemptID: nil))
        XCTAssertTrue(retry.isConfirmed(operationID: "one", runID: 10, previousAttemptID: "attempt-a"))
        XCTAssertFalse(retry.isConfirmed(operationID: "one", runID: 10, previousAttemptID: nil))
        XCTAssertFalse(retry.isConfirmed(operationID: "one", runID: 10, previousAttemptID: "attempt-b"))
    }

    func testStoredVerificationRequiresMatchingAuthorityAndRetryPredecessor() throws {
        let operation = "11111111-1111-4111-8111-111111111111"
        let attempt = "22222222-2222-4222-8222-222222222222"
        let pending = LifecycleStoredVerification(authority: "https://one.example", operation: operation, runID: 42, previousAttemptID: attempt)
        let raw = try pending.encoded()
        let restored = try XCTUnwrap(LifecycleStoredVerification.decodeStored(raw))
        XCTAssertEqual(restored, pending)
        XCTAssertTrue(restored.isConfirmed(authority: pending.authority, operation: operation, runID: 42, previousAttemptID: attempt))
        XCTAssertFalse(restored.isConfirmed(authority: "https://two.example", operation: operation, runID: 42, previousAttemptID: attempt))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: operation, runID: 42, previousAttemptID: nil))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: operation, runID: 43, previousAttemptID: attempt))
        for invalid in ["{", "{}", raw.replacingOccurrences(of: attempt, with: "bad"), raw.replacingOccurrences(of: "{", with: "{\"extra\":true,")] {
            XCTAssertThrowsError(try LifecycleStoredVerification.decodeStored(invalid))
        }
    }

    func testStoredReviewRequiresExactBindingAndReplacement() throws {
        let operation = "11111111-1111-4111-8111-111111111111"
        let pending = LifecycleStoredReview(authority: "https://one.example", operation: operation, challenge: String(repeating: "a", count: 64), runID: 42, replacesRunID: 41)
        let raw = try pending.encoded()
        let restored = try XCTUnwrap(LifecycleStoredReview.decodeStored(raw))
        XCTAssertEqual(restored, pending)
        XCTAssertTrue(restored.isConfirmed(authority: pending.authority, operation: operation, challenge: pending.challenge, runID: 42, replacesRunID: 41))
        XCTAssertFalse(restored.isConfirmed(authority: "https://two.example", operation: operation, challenge: pending.challenge, runID: 42, replacesRunID: 41))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: operation, challenge: pending.challenge, runID: 42, replacesRunID: 40))
        XCTAssertFalse(restored.isConfirmed(authority: pending.authority, operation: operation, challenge: String(repeating: "b", count: 64), runID: 42, replacesRunID: 41))
        for invalid in ["{", "{}", raw.replacingOccurrences(of: pending.challenge, with: "bad"), raw.replacingOccurrences(of: "{", with: "{\"extra\":true,")] {
            XCTAssertThrowsError(try LifecycleStoredReview.decodeStored(invalid))
        }
    }

    func testReviewReadbackRequiresExactSelectionAndReplacement() {
        let pending = LifecyclePendingReview(operationID: "one", challenge: "challenge", runID: 10, replacesRunID: 9)
        XCTAssertTrue(pending.isConfirmed(operationID: "one", challenge: "challenge", runID: 10, replacesRunID: 9))
        XCTAssertFalse(pending.isConfirmed(operationID: "two", challenge: "challenge", runID: 10, replacesRunID: 9))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", challenge: "other", runID: 10, replacesRunID: 9))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", challenge: "challenge", runID: 11, replacesRunID: 9))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", challenge: "challenge", runID: 10, replacesRunID: 8))
        XCTAssertFalse(pending.isConfirmed(operationID: "one", challenge: nil, runID: nil, replacesRunID: nil))
    }

    func testAttemptReadbackDistinguishesExactPriorAndDifferentAttempt() {
        let attempt = "11111111-1111-4111-8111-111111111111"
        let previous = "22222222-2222-4222-8222-222222222222"
        let other = "33333333-3333-4333-8333-333333333333"
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: nil), .unconfirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: ""), .unconfirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: previous), .unconfirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: attempt), .confirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: other), .superseded)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: "bad", replaces: previous, current: other), .unconfirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: attempt, current: attempt), .unconfirmed)
        XCTAssertEqual(LifecycleAttemptReadback.assess(attempt: attempt, replaces: previous, current: "bad"), .unconfirmed)
    }

    func testActionRequiresSelectedOperationAndCompletedSuccessfulRead() {
        XCTAssertTrue(LifecycleActionEligibility.canSubmit(operationID: "one", selectedID: "one", loading: false, unavailable: false))
        XCTAssertFalse(LifecycleActionEligibility.canSubmit(operationID: "one", selectedID: "two", loading: false, unavailable: false))
        XCTAssertFalse(LifecycleActionEligibility.canSubmit(operationID: "one", selectedID: "one", loading: true, unavailable: false))
        XCTAssertFalse(LifecycleActionEligibility.canSubmit(operationID: "one", selectedID: "one", loading: false, unavailable: true))
        XCTAssertFalse(LifecycleActionEligibility.canSubmit(operationID: "", selectedID: "", loading: false, unavailable: false))
    }

    func testHistoricalTerminalWithoutJournalStartIsPresentedAsConflict() {
        XCTAssertEqual(LifecycleInterruptionPresentation.records(terminal: true, journalStart: false, consistent: true), "conflict: terminal recorded without a journal start")
        XCTAssertEqual(LifecycleInterruptionPresentation.next(terminal: true, journalStart: false, recorded: "inspect_terminal_and_journal", state: "different_state"), "investigate conflicting records by comparing authority and journal evidence")
        XCTAssertEqual(LifecycleInterruptionPresentation.records(terminal: true, journalStart: true, consistent: true), "were consistent")
        XCTAssertEqual(LifecycleInterruptionPresentation.next(terminal: true, journalStart: true, recorded: "inspect_terminal_and_journal", state: "matches_authority_terminal"), "compare terminal evidence with the execution journal")
        XCTAssertEqual(LifecycleInterruptionPresentation.next(terminal: false, journalStart: false, recorded: "inspect_unconfirmed_start", state: "different_state"), "investigate current state and version against the reviewed plan and terminal evidence")
        XCTAssertEqual(LifecycleInterruptionPresentation.next(terminal: false, journalStart: false, recorded: "unknown", state: "matches_reviewed_state"), "inspect the operation and journal; recorded guidance is unrecognized")
    }

    func testManualPlanHandoffRequiresExactRegisteredStagingIdentity() {
        let id = "tgt_" + String(repeating: "a", count: 64)
        let account = "17f40050233d1cd4962b44050e82a0dd01f8dff7"
        let backend = "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate"
        func target(_ id: String, _ provider: String, _ account: String, _ backend: String) -> NornFleetRegisteredTarget {
            .init(targetId: id, provider: provider, providerAccount: account, stateBackend: backend, aliases: [])
        }
        XCTAssertTrue(LifecycleManualPlanTarget.isWorkStaging(target(id, "digitalocean", account, backend), targetID: id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStaging(nil, targetID: id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStaging(target("other", "digitalocean", account, backend), targetID: id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStaging(target(id, "other", account, backend), targetID: id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStaging(target(id, "digitalocean", "other", backend), targetID: id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStaging(target(id, "digitalocean", account, "s3://other/state"), targetID: id))
    }

    func testReviewHandoffRequiresBoundStagingTargetAndSource() throws {
        let id = "tgt_" + String(repeating: "a", count: 64)
        let account = "17f40050233d1cd4962b44050e82a0dd01f8dff7"
        let backend = "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate"
        func binding(_ provider: String, _ account: String, _ backend: String, _ source: String) throws -> NornFleetLifecycleRecord.ApprovalChallenge.Binding {
            let value: [String: Any] = ["schemaVersion":"binding", "operationId":"op", "targetId":id,
                "target":["provider":provider,"providerAccount":account,"stateBackend":backend], "action":"refresh", "sourceCommit":source,
                "planRunId":1, "verificationAttemptId":"attempt", "plan":["digest":"plan","account":account,
                    "state":["lineage":"lineage","serial":1,"backendVersion":"v1"]]]
            return try JSONDecoder().decode(NornFleetLifecycleRecord.ApprovalChallenge.Binding.self, from: JSONSerialization.data(withJSONObject:value))
        }
        let source=String(repeating:"a",count:40)
        XCTAssertTrue(LifecycleManualPlanTarget.isWorkStagingReview(try binding("digitalocean",account,backend,source),targetID:id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingReview(try binding("other",account,backend,source),targetID:id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingReview(try binding("digitalocean","other",backend,source),targetID:id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingReview(try binding("digitalocean",account,"s3://other/state",source),targetID:id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingReview(try binding("digitalocean",account,backend,"bad"),targetID:id))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingReview(try binding("digitalocean",account,backend,source),targetID:"other"))
    }

    func testReconciliationReviewRequiresExactBoundScope() throws {
        let account="17f40050233d1cd4962b44050e82a0dd01f8dff7", source=String(repeating:"a",count:40)
        let backend="norn-work-fleet-state/staging/nyc3/terraform.tfstate"
        func binding(_ account: String, _ backend: String, _ source: String) throws -> NornFleetLifecycleRecord.ApprovalRequest.Binding {
            let value: [String:String] = ["operationId":"op","targetId":"target","accountId":account,"backend":backend,
                "stateBackendURI":"s3://"+backend,"sourceCommit":source,"planBinarySHA256":"plan","hostId":"host","invocationId":"run"]
            return try JSONDecoder().decode(NornFleetLifecycleRecord.ApprovalRequest.Binding.self,from:JSONSerialization.data(withJSONObject:value))
        }
        XCTAssertTrue(LifecycleManualPlanTarget.isWorkStagingExternalReview(try binding(account,backend,source),targetID:"target",account:account,source:source))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingExternalReview(try binding("other",backend,source),targetID:"target",account:account,source:source))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingExternalReview(try binding(account,"other",source),targetID:"target",account:account,source:source))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingExternalReview(try binding(account,backend,"bad"),targetID:"target",account:account,source:source))
        XCTAssertFalse(LifecycleManualPlanTarget.isWorkStagingExternalReview(try binding(account,backend,source),targetID:"other",account:account,source:source))
    }

    func testLateSuccessAndFailureCannotReplaceNewerRead() async {
        let gate = LifecycleReadGate()
        var first: CheckedContinuation<Int, Error>?
        var second: CheckedContinuation<Int, Error>?
        var shown: [String] = []
        let old = Task {
            await gate.perform({ try await withCheckedThrowingContinuation { first = $0 } }) { result in
                shown.append((try? result.get()).map(String.init) ?? "error")
            }
        }
        while first == nil { await Task.yield() }
        let current = Task {
            await gate.perform({ try await withCheckedThrowingContinuation { second = $0 } }) { result in
                shown.append((try? result.get()).map(String.init) ?? "error")
            }
        }
        while second == nil { await Task.yield() }
        second?.resume(returning: 2)
        await current.value
        first?.resume(returning: 1)
        await old.value
        XCTAssertEqual(shown, ["2"])

        first = nil
        let stale = Task {
            await gate.perform({ try await withCheckedThrowingContinuation { first = $0 } }) { result in
                shown.append((try? result.get()).map(String.init) ?? "error")
            }
        }
        while first == nil { await Task.yield() }
        await gate.perform({ 3 }) { result in shown.append((try? result.get()).map(String.init) ?? "error") }
        first?.resume(throwing: CancellationError())
        await stale.value
        XCTAssertEqual(shown, ["2", "3"])
    }

    func testCancelledReaderCannotDeliverLateAuthorityResponse() async {
        let gate = LifecycleReadGate()
        var pending: CheckedContinuation<Int, Error>?
        var delivered = false
        let read = Task {
            await gate.perform({ try await withCheckedThrowingContinuation { pending = $0 } }) { _ in
                delivered = true
            }
        }
        while pending == nil { await Task.yield() }
        read.cancel()
        pending?.resume(returning: 1)
        await read.value
        XCTAssertFalse(delivered)
    }

    func testLatestFailureIsDeliveredAndInvalidatedReadIsDiscarded() async {
        enum ReadError: Error { case unavailable }
        let gate = LifecycleReadGate()
        var pending: CheckedContinuation<Int, Error>?
        var shown: [String] = []
        let read = Task {
            await gate.perform({ try await withCheckedThrowingContinuation { pending = $0 } }) { result in
                shown.append((try? result.get()).map(String.init) ?? "error")
            }
        }
        while pending == nil { await Task.yield() }
        gate.invalidate()
        pending?.resume(returning: 1)
        await read.value
        XCTAssertTrue(shown.isEmpty)
        await gate.perform({ () throws -> Int in throw ReadError.unavailable }) { result in
            shown.append((try? result.get()).map(String.init) ?? "error")
        }
        XCTAssertEqual(shown, ["error"])
    }
}
