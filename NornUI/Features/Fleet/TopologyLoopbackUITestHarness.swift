#if DEBUG
import Foundation
import SwiftUI

// Test-only fixture: only a literal loopback HTTP authority is accepted.
private actor TopologyLoopbackVault: NornCredentialVault {
    private let token: NornCredential
    init(token: String) throws { self.token = try NornCredential(accessToken: token) }
    func credential(for identifier: String) async throws -> NornCredential? { token }
    func store(_ credential: NornCredential, for identifier: String) async throws { throw NornClientError.invalidResponse }
    func removeCredential(for identifier: String) async throws { throw NornClientError.invalidResponse }
}

struct TopologyLoopbackUITestHarness: View {
    @State private var client: NornClient?
    @State private var operation: NornFleetLifecycleRecord?
    @State private var failed = false
    private let env = ProcessInfo.processInfo.environment

    var body: some View {
        ScrollView {
            Text("Fixture process: \(ProcessInfo.processInfo.processIdentifier)").accessibilityIdentifier("topology.fixture.pid")
            if let client, let operation, let origin = env["NORN_UI_TOPOLOGY_ORIGIN"],
               let profileID = UUID(uuidString: env["NORN_UI_TOPOLOGY_PROFILE"] ?? "") {
                FleetLifecycleReader(
                    profileID: profileID,
                    authority: origin,
                    canRequest: false,
                    issueContext: { nil },
                    request: { _, _, _, _ in throw NornClientError.invalidResponse },
                    load: { id in try await client.fleetLifecycleOperation(id: id) }
                )
                .accessibilityIdentifier("topology.lifecycle.reader")
                FleetTopologyWorkspace(profileID: profileID, authority: origin, operation: operation, disabled: false,
                    canReadDiagnostic: true, canReadRequest: true, canRequest: true,
                    issueContext: { .loopbackUITest(profileID: profileID) },
                    readActor: { _, _ in try await client.fleetLifecycleRequestActor() },
                    readDraft: { op, id in try await client.fleetTopologyDraft(operation: op, draftID: id) },
                    readDiagnostic: { op, id in try await client.fleetTopologyDiagnostic(operation: op, draftID: id) },
                    readRequest: { op, id in try await client.fleetTopologyRequest(operation: op, draftID: id) },
                    requestDraft: { op, id, change, actor, _, _ in try await client.requestFleetTopologyDraft(operation: op, draftID: id, change: change, actorBinding: actor) },
                    canReadDirectory: true, readDirectory: { op, cursor in try await client.fleetTopologyDirectory(operation: op, cursor: cursor) })
                    .padding()
            } else if failed {
                Text("Loopback fixture unavailable").accessibilityIdentifier("topology.fixture.error")
            } else {
                Text("Connecting to loopback fixture…")
            }
        }.task { await connect() }
    }
    @MainActor private func connect() async {
        guard client == nil, let origin = env["NORN_UI_TOPOLOGY_ORIGIN"], let token = env["NORN_UI_TOPOLOGY_TOKEN"],
              let id = env["NORN_UI_TOPOLOGY_OPERATION"], NornFleetTopologyDraft.validID(id),
              UUID(uuidString: env["NORN_UI_TOPOLOGY_PROFILE"] ?? "") != nil,
              let url = URL(string: origin), url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil else { failed = true; return }
        do {
            let profile = NornServerProfile(name: "Disposable topology fixture", baseURL: url)
            let connection = try NornClient(profile: profile, credentialVault: TopologyLoopbackVault(token: token), session: URLSession(configuration: .ephemeral))
            let current = try await connection.fleetLifecycleOperation(id: id)
            guard NornFleetTopologyRequest.canRequest(operation: current) else { throw NornClientError.invalidResponse }
            client = connection; operation = current
        } catch { failed = true }
    }
}
#endif
