import AppKit
import SwiftUI
import XCTest
@testable import NornUI

@MainActor
final class LifecycleRenderedWindowTests: XCTestCase {
    func testSeededOperationReloadsAfterHostedWindowReconstruction() async throws {
        let profileID = UUID()
        let operationID = "01234567-89ab-4cde-8123-456789abcdef"
        let storageKey = "fleet.lifecycle.operation.\(profileID.uuidString)"
        let fixture = try JSONDecoder().decode(
            NornFleetLifecycleRecord.self,
            from: Data(Self.historicalAdmissionFixture(operationID: operationID).utf8)
        )
        let loader = LifecycleWindowLoader(record: fixture)
        UserDefaults.standard.set(operationID, forKey: storageKey)
        defer { UserDefaults.standard.removeObject(forKey: storageKey) }

        var firstScene: HostedLifecycleScene? = makeScene(profileID: profileID, loader: loader)
        try await assertLoadedScene(firstScene, operationID: operationID, expectedReadCount: 1, loader: loader)
        firstScene?.destroy()
        firstScene = nil

        let secondScene = makeScene(profileID: profileID, loader: loader)
        defer { secondScene.destroy() }
        try await assertLoadedScene(secondScene, operationID: operationID, expectedReadCount: 2, loader: loader)

        XCTAssertEqual(loader.loadedOperationIDs, [operationID, operationID])
    }

    private func makeScene(profileID: UUID, loader: LifecycleWindowLoader) -> HostedLifecycleScene {
        let reader = FleetLifecycleReader(
            profileID: profileID,
            authority: "https://fleet.example.test",
            canRequest: false,
            issueContext: { nil },
            request: { _, _, _, _ in throw NornClientError.invalidResponse },
            load: { operationID in try await loader.load(operationID) }
        )
        let hostingView = NSHostingView(rootView: reader)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_100, height: 900),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        return HostedLifecycleScene(window: window, hostingView: hostingView)
    }

    private func assertLoadedScene(
        _ scene: HostedLifecycleScene?,
        operationID: String,
        expectedReadCount: Int,
        loader: LifecycleWindowLoader
    ) async throws {
        let scene = try XCTUnwrap(scene)
        await fulfillment(of: [loader.expectRead(count: expectedReadCount)], timeout: 2)
        scene.hostingView.layoutSubtreeIfNeeded()

        // Keep a view-only capture for the operator. Never capture the desktop.
        await Task.yield()
        let view = scene.hostingView
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "Lifecycle reader \(expectedReadCount)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(loader.loadedOperationIDs.last, operationID)
    }

    private static func historicalAdmissionFixture(operationID: String) -> String {
        """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(operationID)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(operationID)","targetId":"target","stage":"admit","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"waitObservation":{"schemaVersion":"norn.external-removal-stage-wait/v1","operationId":"\(operationID)","stage":"admit","code":"implementation_unavailable","reportedBy":"verifier","recordedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"status":"queued","authorizesApply":false}]}
        """
    }
}

@MainActor
private final class LifecycleWindowLoader {
    private let record: NornFleetLifecycleRecord
    private var readExpectations: [Int: XCTestExpectation] = [:]
    private(set) var loadedOperationIDs: [String] = []

    init(record: NornFleetLifecycleRecord) {
        self.record = record
    }

    func expectRead(count: Int) -> XCTestExpectation {
        if loadedOperationIDs.count >= count {
            let completed = XCTestExpectation(description: "lifecycle read \(count)")
            completed.fulfill()
            return completed
        }
        let expectation = XCTestExpectation(description: "lifecycle read \(count)")
        readExpectations[count] = expectation
        return expectation
    }

    func load(_ operationID: String) async throws -> NornFleetLifecycleRecord {
        loadedOperationIDs.append(operationID)
        readExpectations.removeValue(forKey: loadedOperationIDs.count)?.fulfill()
        return record
    }
}

@MainActor
private final class HostedLifecycleScene {
    let window: NSWindow
    let hostingView: NSHostingView<FleetLifecycleReader>

    init(window: NSWindow, hostingView: NSHostingView<FleetLifecycleReader>) {
        self.window = window
        self.hostingView = hostingView
    }

    func destroy() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}
