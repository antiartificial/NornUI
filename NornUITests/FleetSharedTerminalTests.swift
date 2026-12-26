import Foundation
import XCTest
@testable import NornUI

@MainActor
final class FleetSharedTerminalTests: XCTestCase {
    func testSharedTerminal() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_SHARED_ORIGIN"],
              let operationID = env["NORN_TEST_SHARED_OPERATION"],
              let token = env["NORN_TEST_SHARED_TOKEN"],
              let target = env["NORN_TEST_SHARED_TARGET"] else {
            throw XCTSkip("Shared lifecycle terminal fixture not configured")
        }
        let url = try XCTUnwrap(URL(string: origin))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw NornClientError.invalidBaseURL
        }
        let profile = NornServerProfile(name: "Disposable loopback", baseURL: url)
        let client = try NornClient(
            profile: profile,
            credentialVault: SharedTerminalCredentialVault(token: token),
            session: URLSession(configuration: .ephemeral)
        )

        let operation = try await client.fleetLifecycleOperation(id: operationID)

        XCTAssertEqual(operation.id, operationID)
        XCTAssertEqual(operation.targetId, target)
        if env["NORN_TEST_SHARED_INTERRUPTION"] == "1" {
            XCTAssertEqual(operation.action, "change")
            XCTAssertEqual(operation.effectStart?.status, "outcome_unknown")
            XCTAssertNil(operation.scopedTerminalObservation)
            return
        }
        XCTAssertEqual(operation.action, "refresh")
        XCTAssertEqual(operation.effectStart?.status, "scope_verified")
        let terminal = try XCTUnwrap(operation.scopedTerminalObservation)
        XCTAssertEqual(terminal.workloadReadiness, "not_checked")
        XCTAssertFalse(terminal.releasesFence)
    }
}

private actor SharedTerminalCredentialVault: NornCredentialVault {
    private var credential: NornCredential?

    init(token: String) throws {
        credential = try NornCredential(accessToken: token)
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
}
