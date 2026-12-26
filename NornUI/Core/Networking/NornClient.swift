import Foundation

enum NornClientError: LocalizedError, Sendable, Equatable {
    case invalidBaseURL
    case missingCredential
    case invalidIdempotencyKey
    case invalidResponse
    case http(status: Int, message: String?, requestID: String?)
    case decoding(message: String)
    case transport(message: String)
    case unsupportedWebSocketMessage

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "The Norn server address must use HTTPS, or HTTP on a loopback address."
        case .missingCredential:
            return "No access token is available for this server profile."
        case .invalidIdempotencyKey:
            return "A non-empty idempotency key is required for this operation."
        case .invalidResponse:
            return "Norn returned an invalid response."
        case let .http(status, message, requestID):
            let detail = message.map { ": \($0)" } ?? ""
            let request = requestID.map { " (request \($0))" } ?? ""
            return "Norn request failed (HTTP \(status))\(detail)\(request)"
        case let .decoding(message):
            return "Norn returned data the app could not read: \(message)"
        case let .transport(message):
            return "Norn could not be reached: \(message)"
        case .unsupportedWebSocketMessage:
            return "Norn sent an unsupported event-stream message."
        }
    }
}

/// The authenticated v1 Norn transport. All mutable work is queued on the server
/// so an operation survives this client process and an API restart.
actor NornClient: NornClientProtocol {
    private let profile: NornServerProfile
    private let credentialVault: any NornCredentialVault
    private let session: URLSession

    init(
        profile: NornServerProfile,
        credentialVault: some NornCredentialVault,
        session: URLSession = .shared
    ) throws {
        guard Self.isAllowedBaseURL(profile.baseURL) else {
            throw NornClientError.invalidBaseURL
        }
        self.profile = profile
        self.credentialVault = credentialVault
        self.session = session
    }

    func capabilities() async throws -> NornCapabilities {
        try await get("api/v1/capabilities")
    }

    func hostMetrics() async throws -> NornHostMetrics {
        try await get("api/v1/host/metrics")
    }

    func hostMetricsHistory(range: NornHistoryRange) async throws -> NornHostHistoryPage {
        var components = URLComponents(url: try url(path: "api/v1/host/metrics/history"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "start", value: range.start.ISO8601Format()),
            URLQueryItem(name: "end", value: range.end.ISO8601Format()),
            URLQueryItem(name: "step", value: String(range.step)),
            URLQueryItem(name: "includeServices", value: range.includesServices ? "true" : "false")
        ]
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        return try await perform(url: endpoint, method: "GET")
    }

    func resourceSuggestions() async throws -> [NornResourceSuggestion] {
        let response: NornResourceSuggestionList = try await get("api/resources/suggestions")
        return response.suggestions
    }

    func health() async throws -> NornHealth {
        try await get("api/health")
    }

    func hostStatus() async throws -> NornHostStatus {
        try await get("api/v1/host/status")
    }

    func serviceManifest() async throws -> NornServiceManifest {
        do {
            return try await get("api/v1/services/manifest")
        } catch let NornClientError.http(status, _, _) where status == 404 {
            // Norn v2.20 and earlier expose the same authenticated manifest
            // schema on this compatibility route. Keep the fallback limited to
            // a missing versioned endpoint: authentication, decoding, TLS, and
            // server failures must remain visible to the operator.
            return try await get("api/services/manifest")
        }
    }

	func apps() async throws -> [NornAppStatus] { try await get("api/v1/apps") }

    func operations(activeOnly: Bool, limit: Int) async throws -> [NornOperation] {
        var components = URLComponents(url: try url(path: "api/operations"), resolvingAgainstBaseURL: false)
        let boundedLimit = min(max(limit, 1), 200)
        var items = [URLQueryItem(name: "limit", value: String(boundedLimit))]
        if activeOnly {
            items.append(URLQueryItem(name: "active", value: "true"))
        }
        components?.queryItems = items
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: NornOperationList = try await perform(url: endpoint, method: "GET")
        return result.operations
    }

    func operation(id: String) async throws -> NornOperation {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NornClientError.invalidResponse
        }
        return try await get("api/v1/operations/\(id.pathComponentEncoded)")
    }

    func auditMutations(limit: Int) async throws -> [MutationAuditEvent] {
        var components = URLComponents(url: try url(path: "api/v1/audit/mutations"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 500)))]
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: MutationAuditList = try await perform(url: endpoint, method: "GET")
        return result.events
    }

    func beaconEvents(limit: Int) async throws -> [NornBeaconEvent] {
        var components = URLComponents(url: try url(path: "api/events"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200)))]
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: NornBeaconList = try await perform(url: endpoint, method: "GET")
        return result.events
    }

    func releases() async throws -> NornReleaseList {
        do {
            let releases: NornReleaseList = try await get("api/v1/releases")
            return releases.canonicalized()
        } catch let NornClientError.http(status, _, _) where status == 404 {
            // Older servers exposed only the compatibility route. Keep the
            // fallback narrow so authorization and decoding failures remain
            // visible instead of being silently masked.
            let releases: NornReleaseList = try await get("api/platform/releases")
            return releases.canonicalized()
        }
    }

    /// Rotates a managed device token and writes the replacement to Keychain
    /// before returning metadata to the app model. The server revokes the old
    /// token atomically; a storage failure therefore requires re-enrollment.
    func rotateCredential() async throws -> NornIssuedToken {
        let issued: NornIssuedToken = try await perform(
            path: "api/v1/auth/rotate",
            method: "POST",
            body: Data("{}".utf8)
        )
        do {
            try await credentialVault.store(
                NornCredential(accessToken: issued.token),
                for: profile.credentialID
            )
        } catch {
            throw NornClientError.transport(message: "The replacement token could not be saved. Re-enroll this Mac.")
        }
        return issued
    }

    func revokeCredential() async throws {
        try await performEmpty(
            path: "api/v1/auth/revoke",
            method: "POST",
            body: Data("{}".utf8)
        )
        try await credentialVault.removeCredential(for: profile.credentialID)
    }

	func fleetInventory() async throws -> NornFleetInventory {
		try await get("api/v1/fleet/node-pools")
	}

	func fleetPlans() async throws -> [NornOperation] {
		let result: NornFleetPlanList = try await get("api/v1/fleet/plans")
		return result.plans
	}

	func planFleetCapacity(pool: String, request: NornFleetPlanRequest, idempotencyKey: String) async throws -> NornOperation {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(
			path: "api/v1/fleet/node-pools/\(pool.pathComponentEncoded)/plan",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
	}

	func fleetReconciliations(planID: String) async throws -> NornFleetReconciliationList {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornFleetReconciliationList = try await get("api/v1/fleet/plans/\(value.pathComponentEncoded)/reconciliations")
		guard response.schemaVersion == "norn.fleet-reconciliation/v1" else { throw NornClientError.invalidResponse }
		return response
	}

	func fleetRunnerAttempts(planID: String) async throws -> NornFleetRunnerAttemptList {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await get("api/v1/fleet/plans/\(value.pathComponentEncoded)/attempts")
	}

	func fleetGitHubStatus() async throws -> NornFleetGitHubStatus {
		try await get("api/v1/fleet/github")
	}

	func createFleetPullRequest(planID: String) async throws -> NornOperation {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await perform(path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/github/pull-request", method: "POST", body: Data("{}".utf8))
	}

	func dispatchFleetApply(planID: String, allowDestructive: Bool) async throws -> NornOperation {
		struct Body: Encodable { let allowDestructive: Bool }
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await perform(path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/github/dispatch", method: "POST", body: Self.encoder.encode(Body(allowDestructive: allowDestructive)))
	}

	func fleetResources() async throws -> [NornFleetResource] {
		var items: [NornFleetResource] = []
		var after: String?
		for _ in 0 ..< 10 {
			var components = URLComponents(url: try url(path: "api/v1/fleet/resources"), resolvingAgainstBaseURL: false)
			var query = [URLQueryItem(name: "limit", value: "100")]
			if let after { query.append(URLQueryItem(name: "after", value: after)) }
			components?.queryItems = query
			guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
			let page: NornFleetResourceList = try await perform(url: endpoint, method: "GET")
			items += page.items
			guard let next = page.next, !next.isEmpty else { break }
			after = next
		}
		return items
	}

	/// The 200 body is the watcher's `FleetWatchDecision`. Callers re-read the resource view.
	func rescanFleetResource(name: String, idempotencyKey: String) async throws -> NornFleetWatchDecision {
		let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(path: "api/v1/fleet/resources/\(value.pathComponentEncoded)/converge", method: "POST", idempotencyKey: key)
	}

	func approveFleetConverge(planID: String, request: NornFleetConvergeApproveRequest, idempotencyKey: String) async throws -> NornOperation {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(
			path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/converge/approve",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
	}

	func deployments() async throws -> [NornDeployment] {
        var components = URLComponents(url: try url(path: "api/v1/deployments"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "100")]
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        let result: NornDeploymentList = try await perform(url: endpoint, method: "GET")
		return result.deployments
	}

	func deploymentSteps(deploymentID: String) async throws -> [NornDeploymentStep] {
		let value = deploymentID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let result: NornDeploymentStepList = try await get("api/v1/deployments/\(value.pathComponentEncoded)/steps")
		return result.steps
	}

	func createApp(_ request: NornCreateAppRequest) async throws -> NornAppMutationReceipt {
		try await perform(path: "api/v1/apps", method: "POST", body: Self.encoder.encode(request))
	}

	func createLaunchReview(_ request: NornLaunchReviewRequest) async throws -> NornLaunchReview {
		let response: NornLaunchReview = try await perform(
			path: "api/v1/launch/reviews",
			method: "POST",
			body: Self.encoder.encode(request)
		)
		return try Self.validatedLaunchReview(response)
	}

	func launchHistory(inbox: Bool) async throws -> [NornLaunchSummary] {
		let path = inbox ? "api/v1/launch/inbox" : "api/v1/launch/reviews"
		let response: NornLaunchSummaryList = try await get(path)
		return try Self.validatedLaunchHistory(response.reviews, inbox: inbox)
	}

	func launchReview(id: String) async throws -> NornLaunchReview {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornLaunchReview = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)")
		return try Self.validatedLaunchReview(response)
	}

	func launchReviewStatus(id: String) async throws -> NornLaunchReviewStatusLookup {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		do {
			let response: NornLaunchReviewReceipt = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)/status")
			return .receipt(try Self.validatedLaunchReceipt(response, reviewID: value))
		} catch let NornClientError.http(status, _, _) where status == 404 {
			return .missing
		}
	}

	func launchReviewRehearsal(id: String) async throws -> NornLaunchRehearsal {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornLaunchRehearsal = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)/rehearsals")
		return try Self.validatedLaunchRehearsal(response, reviewID: value)
	}

	func performLaunchReviewAction(
		id: String,
		request: NornLaunchReviewActionRequest,
		idempotencyKey: String
	) async throws -> NornLaunchReviewReceipt {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		let response: NornLaunchReviewReceipt = try await perform(
			path: "api/v1/launch/reviews/\(value.pathComponentEncoded)/actions",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
		return try Self.validatedLaunchReceipt(response, reviewID: value, digest: request.digest)
	}

	func localDeployment(reviewID: String) async throws -> NornLocalDeployment {
		guard Self.isLowerHex(reviewID, count: 32) else { throw NornClientError.invalidResponse }
		let response: NornLocalDeployment = try await localDeploymentResponse(
			path: "api/v1/launch/reviews/\(reviewID)/deployment",
			method: "GET"
		)
		return try Self.validatedLocalDeployment(response, reviewID: reviewID)
	}

	func performLocalDeployment(
		reviewID: String,
		request: NornLocalDeploymentRequest,
		idempotencyKey: String
	) async throws -> NornLocalDeployment {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard Self.isLowerHex(reviewID, count: 32),
			  Self.validLocalDeploymentRequest(request) else {
			throw NornClientError.invalidResponse
		}
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		let response: NornLocalDeployment = try await localDeploymentResponse(
			path: "api/v1/launch/reviews/\(reviewID)/deployment",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
		return try Self.validatedLocalDeployment(response, reviewID: reviewID, request: request)
	}

	func setAppDeployment(app: String, enabled: Bool) async throws -> NornAppMutationReceipt {
		struct Body: Encodable { let enabled: Bool }
		return try await perform(path: "api/v1/apps/\(app.pathComponentEncoded)/deployment", method: "PUT", body: Self.encoder.encode(Body(enabled: enabled)))
	}

	func releaseQualifications(app: String) async throws -> [NornReleaseQualification] {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornReleaseQualificationList = try await get("api/v1/apps/\(value.pathComponentEncoded)/qualifications")
		guard response.schemaVersion == "norn.release-qualifications/v2", response.qualifications.allSatisfy(\.isV2Signed) else { throw NornClientError.invalidResponse }
		return response.qualifications
	}

	func preflightRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "releases/preflight", body: request, idempotencyKey: idempotencyKey)
	}

	func deployRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "releases/deployments", body: request, idempotencyKey: idempotencyKey)
	}

	func qualifyRelease(app: String, deploymentID: String, idempotencyKey: String) async throws -> NornReleaseQualification {
		struct Body: Encodable { let deploymentID: String; enum CodingKeys: String, CodingKey { case deploymentID = "deploymentId" } }
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty, !deploymentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NornClientError.invalidResponse }
		let receipt: NornReleaseQualification = try await perform(path: "api/v1/apps/\(value.pathComponentEncoded)/qualifications", method: "POST", body: Self.encoder.encode(Body(deploymentID: deploymentID)), idempotencyKey: idempotencyKey)
		guard receipt.isV2Signed else { throw NornClientError.invalidResponse }
		return receipt
	}

	func promoteRelease(app: String, request: NornReleasePromotionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "promotions", body: request, idempotencyKey: idempotencyKey)
	}

	/// Reads the compatibility log stream without following it. It is a snapshot
	/// of the current Nomad job output, not a durable historical log archive.
	func appLogs(app: String) async throws -> String {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let maximumDisplayedBytes = 256 * 1_024
		let (data, isTruncated) = try await performBoundedData(
			path: "api/apps/\(value.pathComponentEncoded)/logs",
			maximumBytes: maximumDisplayedBytes
		)
		let logs = String(decoding: data, as: UTF8.self)
		return isTruncated ? "[Showing first 256 KB of app output]\n\(logs)" : logs
	}

	/// Restarts active Nomad allocations using Norn's compatibility control
	/// surface. This direct action deliberately has no durable operation receipt.
	func restartApp(app: String) async throws {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		try await performEmpty(path: "api/apps/\(value.pathComponentEncoded)/restart", method: "POST", body: Data("{}".utf8))
	}
    /// Direct scheduler update; acceptance is not allocation convergence.
    func scaleApp(app: String, process: String, count: Int) async throws {
        guard !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !process.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              count >= 0 else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let group: String; let count: Int }
        try await performEmpty(path: "api/apps/\(app.pathComponentEncoded)/scale", method: "POST",
                               body: JSONEncoder().encode(Payload(group: process, count: count)))
    }

	func appSnapshots(app: String) async throws -> [NornAppSnapshot] {
		try await get("api/v1/apps/\(app.pathComponentEncoded)/snapshots")
	}

	func queueAppOperation(_ request: NornAppOperationRequest, idempotencyKey: String) async throws -> NornOperation {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		struct Confirmation: Encodable { let confirm = true }
		struct Retention: Encodable { let keep: Int; let confirm = true }
		struct Migration: Encodable { let ref: String; let confirm = true }
		struct Rollback: Encodable { let regions: [String]; let confirm = true }
		switch request {
		case let .snapshot(app):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots", body: EmptyRequest(), idempotencyKey: key)
		case let .pruneSnapshots(app, keep):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots/retention", body: Retention(keep: keep), idempotencyKey: key)
		case let .restoreSnapshot(app, snapshot):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots/\(snapshot.pathComponentEncoded)/restore", body: Confirmation(), idempotencyKey: key)
		case let .migrate(app, ref):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/migrations", body: Migration(ref: ref), idempotencyKey: key)
		case let .rollback(app, regions):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/rollbacks", body: Rollback(regions: regions), idempotencyKey: key)
		}
	}

    func queue(_ request: NornMaintenanceRequest, idempotencyKey: String) async throws -> NornOperation {
        let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 200 else {
            throw NornClientError.invalidIdempotencyKey
        }

        switch request {
        case let .platformPreflight(ref):
            return try await queue(
                path: "api/v1/platform/preflights",
                body: PlatformRequest(ref: ref, mode: nil, drainMode: nil),
                idempotencyKey: key
            )
        case let .platformUpgrade(ref, mode, drainMode):
            return try await queue(
                path: "api/v1/platform/upgrades",
                body: PlatformRequest(ref: ref, mode: mode, drainMode: drainMode),
                idempotencyKey: key
            )
        case let .platformRollback(sha):
            return try await queue(
                path: "api/v1/platform/rollbacks",
                body: RollbackRequest(sha: sha),
                idempotencyKey: key
            )
        case .platformSmoke:
            return try await queue(path: "api/v1/platform/smoke", body: EmptyRequest(), idempotencyKey: key)
        case .hostAssurance:
            return try await queue(path: "api/v1/host/assurances", body: EmptyRequest(), idempotencyKey: key)
        }
    }

    nonisolated func events(after cursor: Int64?) -> AsyncThrowingStream<NornControlEvent, Error> {
        AsyncThrowingStream { continuation in
            let connection = EventConnection()
            let receiveTask = Task {
                await self.receiveEvents(after: cursor, continuation: continuation, connection: connection)
            }
            continuation.onTermination = { @Sendable _ in
                connection.cancel()
                receiveTask.cancel()
            }
        }
    }

    func eventStreamInfo() async throws -> NornEventStreamInfo {
        try await get("api/v1/events/info")
    }

    private func get<Value: Decodable>(_ path: String) async throws -> Value {
        try await perform(path: path, method: "GET")
    }

	private func performBoundedData(path: String, maximumBytes: Int) async throws -> (Data, Bool) {
		let request = try await authorizedRequest(url: url(path: path), method: "GET")
		do {
			let (bytes, response) = try await session.bytes(for: request)
			guard let http = response as? HTTPURLResponse else {
				throw NornClientError.invalidResponse
			}

			var iterator = bytes.makeAsyncIterator()
			if !(200 ... 299).contains(http.statusCode) {
				var problem = Data()
				while problem.count < 64 * 1_024, let byte = try await iterator.next() {
					problem.append(byte)
				}
				throw Self.httpError(response: http, body: problem)
			}

			var data = Data()
			data.reserveCapacity(maximumBytes)
			while data.count < maximumBytes, let byte = try await iterator.next() {
				data.append(byte)
			}
			let isTruncated = try await iterator.next() != nil
			return (data, isTruncated)
		} catch is CancellationError {
			throw CancellationError()
		} catch let error as NornClientError {
			throw error
		} catch {
			throw NornClientError.transport(message: Self.transportMessage(error))
		}
	}

    private func queue<Body: Encodable>(
        path: String,
        body: Body,
        idempotencyKey: String
    ) async throws -> NornOperation {
        try await perform(path: path, method: "POST", body: Self.encoder.encode(body), idempotencyKey: idempotencyKey)
    }

	private func releaseQueue<Body: Encodable>(app: String, path: String, body: Body, idempotencyKey: String) async throws -> NornOperation {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await queue(path: "api/v1/apps/\(value.pathComponentEncoded)/\(path)", body: body, idempotencyKey: idempotencyKey)
	}

    private func perform<Value: Decodable>(
        path: String,
        method: String,
        body: Data? = nil,
        idempotencyKey: String? = nil
    ) async throws -> Value {
        try await perform(
            url: url(path: path),
            method: method,
            body: body,
            idempotencyKey: idempotencyKey
        )
    }

	private func localDeploymentResponse<Value: Decodable>(
		path: String,
		method: String,
		body: Data? = nil,
		idempotencyKey: String? = nil
	) async throws -> Value {
		do {
			return try await perform(
				path: path,
				method: method,
				body: body,
				idempotencyKey: idempotencyKey
			)
		} catch let error as NornClientError {
			switch error {
			case .decoding:
				throw NornClientError.invalidResponse
			case let .http(status, _, requestID):
				let message: String?
				switch status {
				case 404:
					message = "No local deployment grant is available."
				case 409:
					message = "The local deployment is held or conflicts with current state."
				case 503:
					message = "The local deployment executor is unavailable."
				default:
					message = nil
				}
				throw NornClientError.http(status: status, message: message, requestID: requestID)
			default:
				throw error
			}
		}
	}

    private func perform<Value: Decodable>(
        url: URL,
        method: String,
        body: Data? = nil,
        idempotencyKey: String? = nil
    ) async throws -> Value {
        var request = try await authorizedRequest(url: url, method: method)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        let data = try await responseData(for: request)
        do {
            return try Self.decoder.decode(Value.self, from: data)
        } catch {
            throw NornClientError.decoding(message: String(describing: error))
        }
    }

    private func performEmpty(path: String, method: String, body: Data? = nil, idempotencyKey: String? = nil) async throws {
        var request = try await authorizedRequest(url: url(path: path), method: method)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        _ = try await responseData(for: request)
    }

    private func responseData(for request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NornClientError.transport(message: Self.transportMessage(error))
        }
        guard let http = response as? HTTPURLResponse else {
            throw NornClientError.invalidResponse
        }
        guard 200 ... 299 ~= http.statusCode else {
            throw Self.httpError(response: http, body: data)
        }
        return data
    }

    private func receiveEvents(
        after cursor: Int64?,
        continuation: AsyncThrowingStream<NornControlEvent, Error>.Continuation,
        connection: EventConnection
    ) async {
        do {
            let request = try await eventRequest(after: cursor)
            let socket = session.webSocketTask(with: request)
            connection.install(socket)
            socket.resume()
            defer {
                connection.clear(socket)
                socket.cancel(with: .normalClosure, reason: nil)
            }

            while !Task.isCancelled {
                let message = try await socket.receive()
                let data: Data
                switch message {
                case let .data(value):
                    data = value
                case let .string(value):
                    guard let encoded = value.data(using: .utf8) else {
                        throw NornClientError.unsupportedWebSocketMessage
                    }
                    data = encoded
                @unknown default:
                    throw NornClientError.unsupportedWebSocketMessage
                }
                do {
                    continuation.yield(try Self.decoder.decode(NornControlEvent.self, from: data))
                } catch let error as NornClientError {
                    throw error
                } catch {
                    throw NornClientError.decoding(message: String(describing: error))
                }
            }
            continuation.finish()
        } catch is CancellationError {
            continuation.finish()
        } catch {
            // The caller retains the last event ID and can create a new stream to replay.
            continuation.finish(throwing: Self.normalizeStreamError(error))
        }
    }

    /// Internal contract seam: event authentication is verified without opening a socket.
    func eventRequest(after cursor: Int64?) async throws -> URLRequest {
        var components = URLComponents(url: try url(path: "api/v1/events"), resolvingAgainstBaseURL: false)
        if let cursor, cursor >= 0 {
            components?.queryItems = [URLQueryItem(name: "after", value: String(cursor))]
        }
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        return try await authorizedRequest(url: Self.webSocketURL(from: endpoint), method: "GET")
    }

    private func authorizedRequest(url: URL, method: String) async throws -> URLRequest {
        guard let credential = try await credentialVault.credential(for: profile.credentialID) else {
            throw NornClientError.missingCredential
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func url(path: String) throws -> URL {
        guard !path.hasPrefix("/") else {
            throw NornClientError.invalidBaseURL
        }
        return profile.baseURL.appendingPathComponent(path)
    }

    nonisolated static func isAllowedBaseURL(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return false
        }
        if scheme == "https" {
            return true
        }
        guard scheme == "http" else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    nonisolated static func webSocketURL(from url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = url.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components?.url ?? url
    }

    private nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .nornISO8601
        return decoder
    }()

	private nonisolated static func validatedLaunchReview(_ review: NornLaunchReview) throws -> NornLaunchReview {
		guard !review.id.isEmpty,
			  !review.digest.isEmpty,
			  review.scenario.version == "norn.launch/v1",
			  let revision = review.scenario.plan.intent.revision,
			  !revision.isEmpty else {
			throw NornClientError.invalidResponse
		}
		return review
	}

	private nonisolated static func validatedLaunchHistory(
		_ reviews: [NornLaunchSummary],
		inbox: Bool
	) throws -> [NornLaunchSummary] {
		let statuses = ["draft", "pending", "approved", "rejected", "cancelled", "rehearsed", "unavailable"]
		let rehearsalStatuses = ["verified", "rolled-back", "blocked", "interrupted"]
		var reviewIDs = Set<String>()
		var previousUpdate: Date?

		guard reviews.count <= 100 else { throw NornClientError.invalidResponse }
		for review in reviews {
			guard !review.reviewId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.environment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  statuses.contains(review.status),
				  !inbox || review.status == "pending",
				  reviewIDs.insert(review.reviewId).inserted,
				  [review.requester, review.operationId, review.activeRevision]
					.allSatisfy({ $0.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true }),
				  review.rehearsalStatus.map(rehearsalStatuses.contains) ?? true,
				  review.observedAt.map(validLaunchTime) ?? true else {
				throw NornClientError.invalidResponse
			}

			if let updatedAt = review.updatedAt {
				guard validLaunchTime(updatedAt),
					  let update = launchDate(updatedAt),
					  !inbox || (previousUpdate.map({ $0 >= update }) ?? true) else {
					throw NornClientError.invalidResponse
				}
				previousUpdate = update
			}
		}
		return reviews
	}

	private nonisolated static func validLaunchTime(_ value: String) -> Bool {
		launchDate(value) != nil
	}

	private nonisolated static func launchDate(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
		if let date = parser.date(from: value) { return date }
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return parser.date(from: value)
    }

    private nonisolated static func validatedLaunchReceipt(
		_ receipt: NornLaunchReviewReceipt,
		reviewID: String,
		digest: String? = nil
	) throws -> NornLaunchReviewReceipt {
		guard receipt.reviewId == reviewID,
			  digest.map({ receipt.digest == $0 }) ?? !receipt.digest.isEmpty,
			  !receipt.requester.isEmpty,
			  receipt.status != .rehearsed || !(receipt.operationId ?? "").isEmpty,
			  validLaunchTime(receipt.updatedAt) else {
			throw NornClientError.invalidResponse
		}
		return receipt
	}

	private nonisolated static func validatedLaunchRehearsal(
		_ rehearsal: NornLaunchRehearsal,
		reviewID: String
	) throws -> NornLaunchRehearsal {
		guard rehearsal.reviewId == reviewID,
			  !rehearsal.operationId.isEmpty,
			  !rehearsal.revision.isEmpty,
			  (!rehearsal.activeRevision.isEmpty || rehearsal.status == .blocked || rehearsal.status == .interrupted),
			  !rehearsal.verification.status.isEmpty,
			  validLaunchTime(rehearsal.updatedAt),
			  rehearsal.observations.allSatisfy({ observation in
				  !observation.name.isEmpty
					  && !observation.revision.isEmpty
					  && validLaunchTime(observation.observedAt)
			  }) else {
			throw NornClientError.invalidResponse
		}
		return rehearsal
	}

	private nonisolated static func validLocalDeploymentRequest(_ request: NornLocalDeploymentRequest) -> Bool {
		["deploy", "recover"].contains(request.action)
			&& isSHA256(request.digest)
			&& isLowerHex(request.revision, count: 40)
			&& isSHA256(request.artifact)
			&& request.target == "local-guest"
	}

	private nonisolated static func validatedLocalDeployment(
		_ deployment: NornLocalDeployment,
		reviewID: String,
		request: NornLocalDeploymentRequest? = nil
	) throws -> NornLocalDeployment {
		let statuses = ["ready", "running", "verified", "rolled-back", "blocked", "attention", "interrupted"]
		let deployBlockingReasons = ["inventory_clock_skew", "inventory_unavailable", "admission_hold"]
		guard deployment.reviewId == reviewID,
			  isSHA256(deployment.digest),
			  isLowerHex(deployment.revision, count: 40),
			  isSHA256(deployment.artifact),
			  deployment.target == "local-guest",
			  statuses.contains(deployment.status),
			  !deployment.operationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  deployment.activeRevision.isEmpty || isLowerHex(deployment.activeRevision, count: 40),
			  deployment.observedAt.isEmpty || validUTCDateTime(deployment.observedAt),
			  deployment.reason.isEmpty || isSafeReason(deployment.reason),
			  !deployBlockingReasons.contains(deployment.reason) || !deployment.canDeploy,
			  validLocalDeploymentTimeline(deployment.timeline),
			  validLocalDeploymentDiagnostics(deployment.diagnostics),
			  request.map({ deployment.digest == $0.digest
				  && deployment.revision == $0.revision
				  && deployment.artifact == $0.artifact
				  && deployment.target == $0.target }) ?? true else {
			throw NornClientError.invalidResponse
		}
		return deployment
	}

	private nonisolated static func validLocalDeploymentDiagnostics(_ diagnostics: NornLocalDeployment.Diagnostics?) -> Bool {
		guard let diagnostics else { return true }
		return ["healthy", "unhealthy", "unknown", "idle"].contains(diagnostics.health)
			&& validUTCDateTime(diagnostics.checkedAt)
			&& ["manual", "enabled", "paused", "unknown"].contains(diagnostics.repair)
			&& ["none", "verified", "rollback", "attention", "blocked", "unhealthy", "repair-paused", "unavailable"].contains(diagnostics.alert)
	}

	private nonisolated static func validLocalDeploymentTimeline(_ timeline: [NornLocalDeployment.Event]?) -> Bool {
		guard let timeline else { return true }
		let stages = ["starting", "verifying", "promoting", "verified", "rolled-back", "blocked", "attention", "interrupted"]
		guard timeline.count <= 32,
			  timeline.allSatisfy({ event in
				  isSafeOperationID(event.operationId)
					  && stages.contains(event.stage)
					  && validUTCDateTime(event.observedAt)
					  && (event.reason.isEmpty || isSafeReason(event.reason))
			  }) else { return false }
		return zip(timeline, timeline.dropFirst()).allSatisfy { newer, older in
			guard let newerDate = utcDate(newer.observedAt),
				  let olderDate = utcDate(older.observedAt) else { return false }
			return newerDate >= olderDate
		}
	}

	private nonisolated static func isSafeOperationID(_ value: String) -> Bool {
		let bytes = Array(value.utf8)
		return !bytes.isEmpty && bytes.count <= 128 && bytes.allSatisfy { byte in
			(byte >= 48 && byte <= 57)
				|| (byte >= 65 && byte <= 90)
				|| (byte >= 97 && byte <= 122)
				|| byte == 46
				|| byte == 58
				|| byte == 95
				|| byte == 45
		}
	}

	private nonisolated static func isSHA256(_ value: String) -> Bool {
		value.hasPrefix("sha256:") && isLowerHex(String(value.dropFirst(7)), count: 64)
	}

	private nonisolated static func isLowerHex(_ value: String, count: Int) -> Bool {
		value.utf8.count == count && value.utf8.allSatisfy { byte in
			(byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
		}
	}

	private nonisolated static func validUTCDateTime(_ value: String) -> Bool {
		utcDate(value) != nil
	}

	private nonisolated static func utcDate(_ value: String) -> Date? {
		guard value.hasSuffix("Z") else { return nil }
		let parser = ISO8601DateFormatter()
		if let date = parser.date(from: value) { return date }
		parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return parser.date(from: value)
	}

	private nonisolated static func isSafeReason(_ value: String) -> Bool {
		let bytes = Array(value.utf8)
		guard !bytes.isEmpty, bytes.count <= 100,
			  bytes[0] >= 97, bytes[0] <= 122,
			  let last = bytes.last,
			  (last >= 97 && last <= 122) || (last >= 48 && last <= 57) else { return false }
		return bytes.allSatisfy { byte in
			(byte >= 97 && byte <= 122)
				|| (byte >= 48 && byte <= 57)
				|| byte == 45
				|| byte == 95
		}
	}

    private nonisolated static func httpError(response: HTTPURLResponse, body: Data) -> NornClientError {
        let message = (try? decoder.decode(ErrorPayload.self, from: body))?.error
        return .http(
            status: response.statusCode,
            message: message,
            requestID: response.value(forHTTPHeaderField: "X-Request-ID")
        )
    }

    private nonisolated static func transportMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsError.code) {
            case .secureConnectionFailed:
                return "The secure connection failed. Check that this address and port serve HTTPS; an HTTP-only API port cannot accept HTTPS. For a private cluster, use its HTTPS endpoint or an SSH tunnel to localhost."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return "The server certificate could not be verified. Use the hostname covered by its certificate and check the certificate's trust and expiry."
            default:
                break
            }
        }
        return nsError.localizedDescription.isEmpty ? "network request failed" : nsError.localizedDescription
    }

    private nonisolated static func normalizeStreamError(_ error: Error) -> NornClientError {
        if let nornError = error as? NornClientError {
            return nornError
        }
        return .transport(message: transportMessage(error))
    }
}

nonisolated private struct ErrorPayload: Decodable {
    let error: String?
}

nonisolated private struct PlatformRequest: Encodable {
    let ref: String
    let mode: String?
    let drainMode: String?
}

nonisolated private struct RollbackRequest: Encodable {
    let sha: String
}

nonisolated private struct EmptyRequest: Encodable {}

/// Allows an `AsyncThrowingStream` cancellation handler to promptly close a
/// socket even while its receive loop is suspended.
nonisolated private final class EventConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var cancelled = false

    func install(_ socket: URLSessionWebSocketTask) {
        let shouldCancel = lock.withLock { () -> Bool in
            if cancelled { return true }
            self.socket = socket
            return false
        }
        if shouldCancel {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    func clear(_ socket: URLSessionWebSocketTask) {
        lock.withLock {
            guard self.socket === socket else { return }
            self.socket = nil
        }
    }

    func cancel() {
        let socket = lock.withLock { () -> URLSessionWebSocketTask? in
            cancelled = true
            let activeSocket = self.socket
            self.socket = nil
            return activeSocket
        }
        socket?.cancel(with: .goingAway, reason: nil)
    }
}

private extension String {
    var pathComponentEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self
    }
}
