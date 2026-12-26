import AppKit
import SwiftUI
import XCTest
@testable import NornUI

@MainActor
final class LifecycleProcessRelaunchTests: XCTestCase {
    private static let operationID = "01234567-89ab-4cde-8123-456789abcdef"

    func testFirstProcess() async throws {
        let profile = try RelaunchProfile.current()
        guard UserDefaults.standard.object(forKey: profile.operationKey) == nil,
              UserDefaults.standard.object(forKey: profile.firstProcessKey) == nil else {
            return XCTFail("Use a fresh disposable relaunch profile")
        }

        let processID = ProcessInfo.processInfo.processIdentifier
        UserDefaults.standard.set(Self.operationID, forKey: profile.operationKey)
        UserDefaults.standard.set(Int(processID), forKey: profile.firstProcessKey)

        try await render(profileID: profile.id, expectedOperationID: Self.operationID, processID: processID)
    }

    func testSecondProcess() async throws {
        let profile = try RelaunchProfile.current()


        let defaults = UserDefaults.standard
        let processID = ProcessInfo.processInfo.processIdentifier
        let firstProcessID = defaults.integer(forKey: profile.firstProcessKey)
        guard firstProcessID > 0, defaults.string(forKey: profile.operationKey) == Self.operationID else {
            return XCTFail("No persisted selection from the first process")
        }
        defer { profile.clean() }
        XCTAssertNotEqual(Int(processID), firstProcessID)

        try await render(profileID: profile.id, expectedOperationID: Self.operationID, processID: processID)
    }

    private func render(profileID: UUID, expectedOperationID: String, processID: Int32) async throws {
        let record = try JSONDecoder().decode(
            NornFleetLifecycleRecord.self,
            from: Data(Self.fixture(operationID: expectedOperationID).utf8)
        )
        let loader = ProcessRelaunchLoader(record: record)
        let readExpectation = loader.expectRead()
        let scene = makeScene(profileID: profileID, loader: loader)
        defer { scene.destroy() }

        await fulfillment(of: [readExpectation], timeout: 2)
        XCTAssertEqual(loader.loadedOperationID, expectedOperationID)
        await Task.yield()
        await Task.yield()
        try capture(scene.hostingView, named: "Lifecycle process \(processID)")
    }

    private func makeScene(profileID: UUID, loader: ProcessRelaunchLoader) -> ProcessRelaunchScene {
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
        return ProcessRelaunchScene(window: window, hostingView: hostingView)
    }

    private func capture(_ view: NSHostingView<FleetLifecycleReader>, named name: String) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func fixture(operationID: String) -> String {
        """
        {"schemaVersion":"norn.fleet-lifecycle-operation/v1","id":"\(operationID)","targetId":"target","action":"reconcile_external_removal","phase":"requested","revision":1,"sourceCommit":"source","stageRequests":[{"request":{"operationId":"\(operationID)","targetId":"target","stage":"admit","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false},"waitObservation":{"schemaVersion":"norn.external-removal-stage-wait/v1","operationId":"\(operationID)","stage":"admit","code":"implementation_unavailable","reportedBy":"verifier","recordedAt":"2026-12-23T12:00:01Z","authorizesApply":false},"status":"queued","authorizesApply":false}]}
        """
    }
}

private struct RelaunchProfile {
    let id: UUID

    var operationKey: String { "fleet.lifecycle.operation.\(id.uuidString)" }
    var firstProcessKey: String { "test.lifecycle.relaunch.first-process.\(id.uuidString)" }

    static func current() throws -> Self {
        guard let value = ProcessInfo.processInfo.environment["NORN_TEST_RELAUNCH_PROFILE"] else {
            throw XCTSkip("Requires a dedicated profile and two separate process launches")
        }
        return try Self(id: XCTUnwrap(UUID(uuidString: value)))
    }

    func clean() {
        UserDefaults.standard.removeObject(forKey: operationKey)
        UserDefaults.standard.removeObject(forKey: firstProcessKey)
    }
}

@MainActor
private final class ProcessRelaunchLoader {
    private let record: NornFleetLifecycleRecord
    private var readExpectation: XCTestExpectation?
    private(set) var loadedOperationID: String?

    init(record: NornFleetLifecycleRecord) {
        self.record = record
    }

    func expectRead() -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "persisted lifecycle operation read")
        readExpectation = expectation
        return expectation
    }

    func load(_ operationID: String) async throws -> NornFleetLifecycleRecord {
        loadedOperationID = operationID
        readExpectation?.fulfill()
        return record
    }
}

@MainActor
private final class ProcessRelaunchScene {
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
