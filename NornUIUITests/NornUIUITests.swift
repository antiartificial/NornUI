//
//  NornUIUITests.swift
//  NornUIUITests
//
//  Created by Aaron Barton on 8/7/26.
//

import XCTest
import AppKit
import Darwin

final class NornUIUITests: XCTestCase {

    private func fixtureApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["NORN_UI_FIXTURES"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        return app
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testTopologyRequestRecoversAfterAppInterruption() throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["NORN_TEST_UI_DRAFT_ORIGIN"], let token = env["NORN_TEST_UI_DRAFT_TOKEN"],
              let operation = env["NORN_TEST_UI_DRAFT_OPERATION"], let profile = env["NORN_TEST_UI_DRAFT_PROFILE"],
              let expectedAppPath = env["NORN_TEST_UI_DRAFT_APP_PATH"] else {
            throw XCTSkip("Disposable loopback UI fixture not configured")
        }
        let app = fixtureApp()
        app.launchEnvironment["NORN_UI_TOPOLOGY_LOOPBACK"] = "1"
        app.launchEnvironment["NORN_UI_TOPOLOGY_ORIGIN"] = origin
        app.launchEnvironment["NORN_UI_TOPOLOGY_TOKEN"] = token
        app.launchEnvironment["NORN_UI_TOPOLOGY_OPERATION"] = operation
        app.launchEnvironment["NORN_UI_TOPOLOGY_PROFILE"] = profile
        app.launch(); app.activate()
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Operation ID")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.click()
        field.typeText(operation)
        app.buttons["Open"].click()
        let lifecycleRecord = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Request record phase: requested")
        ).firstMatch
        XCTAssertTrue(lifecycleRecord.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Request execution"].exists)
        let pool = app.textFields["topology.request.pool"]
        XCTAssertTrue(pool.waitForExistence(timeout: 15))
        pool.click(); pool.typeText("app")
        let desired = app.textFields["topology.request.desired"]
        desired.click(); desired.typeText("3")
        app.buttons["topology.request.record"].click()
        let status = app.staticTexts["topology.request.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        XCTAssertTrue(status.label.contains("may have been recorded"), status.label)
        let idField = app.textFields["topology.draft.id"]
        let draftID = try XCTUnwrap(idField.value as? String)
        XCTAssertNotNil(UUID(uuidString: draftID))
        let pidLabel = app.staticTexts["topology.fixture.pid"]
        XCTAssertTrue(pidLabel.waitForExistence(timeout: 5))
        let pid = try XCTUnwrap(Int32(pidLabel.label.replacingOccurrences(of: "Fixture process: ", with: "")))
        XCTAssertGreaterThan(pid, 1)
        let running = try XCTUnwrap(NSRunningApplication(processIdentifier: pid))
        let observedApp = running.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
        let expectedApp = URL(fileURLWithPath: expectedAppPath).resolvingSymlinksInPath().standardizedFileURL.path
        XCTAssertEqual(observedApp, expectedApp)
        guard observedApp == expectedApp else { return }
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launch(); app.activate()
        XCTAssertTrue(lifecycleRecord.waitForExistence(timeout: 15), "The rendered lifecycle reader should reopen the retained operation")
        XCTAssertEqual(field.value as? String, operation)
        let reopen = app.buttons["Open"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        XCTAssertTrue(reopen.isEnabled)
        reopen.click()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Last read from the authority:")
        ).firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Request execution"].exists)
        let retained = app.staticTexts["topology.request.retained"]
        XCTAssertTrue(retained.waitForExistence(timeout: 15))
        XCTAssertTrue(retained.label.contains(draftID), retained.label)
        let inspect = app.buttons["topology.request.inspect"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 5)); inspect.click()
        let reopened = app.staticTexts["topology.request.status"]
        let recorded = NSPredicate(format: "label CONTAINS %@", "Request is recorded")
        expectation(for: recorded, evaluatedWith: reopened)
        waitForExpectations(timeout: 15)
        app.buttons["Use draft ID above"].click()
        XCTAssertEqual(app.textFields["topology.draft.id"].value as? String, draftID)
        let retry = app.buttons["topology.request.retry"]
        XCTAssertTrue(retry.isEnabled); retry.click()
        let sending = NSPredicate(format: "label CONTAINS %@", "Recording request")
        expectation(for: sending, evaluatedWith: reopened)
        waitForExpectations(timeout: 5)
        expectation(for: recorded, evaluatedWith: reopened)
        waitForExpectations(timeout: 15)
        app.terminate()
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = fixtureApp()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testHostOpensAndNavigatesAwayWithMonthOfHistory() throws {
        let app = fixtureApp()
        app.launchEnvironment["NORN_UI_HISTORY_STRESS"] = "1"
        app.launchArguments += ["-norn.hostMetricsWindow.v1", "300"]
        app.launch()
        app.activate()

        let start = Date()
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["host.header"].waitForExistence(timeout: 5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "Recent Host content must not wait for all history to render")

        let chart = app.descendants(matching: .any)["host.history.chart"]
        XCTAssertTrue(chart.waitForExistence(timeout: 5), "Wait for actual chart layout, not only the cached Host header")
        let earlier = app.buttons["host.history.earlier"]
        XCTAssertTrue(earlier.waitForExistence(timeout: 5))
        earlier.click()
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        let later = app.buttons["host.history.later"]
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        XCTAssertTrue(later.isEnabled)

        let navigationStart = Date()
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["operations.header"].waitForExistence(timeout: 5))
        XCTAssertLessThan(Date().timeIntervalSince(navigationStart), 5, "History preparation must not block navigation")
    }

    @MainActor
    func testHostChartZoomAndHoverWithMonthOfHistory() throws {
        let app = fixtureApp()
        app.launchEnvironment["NORN_UI_HISTORY_STRESS"] = "1"
        app.launchArguments += ["-norn.hostMetricsWindow.v1", "3600"]
        app.launch()
        app.activate()
        app.typeKey("6", modifierFlags: .command)

        let chart = app.descendants(matching: .any)["host.history.chart"]
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        let reset = app.buttons["host.history.reset-zoom"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertFalse(reset.isEnabled)

        let left = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.45))
        let right = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.45))
        left.press(forDuration: 0.1, thenDragTo: right)
        XCTAssertTrue(reset.isEnabled, "Dragging a plotted range should enable zoom reset")
        XCTAssertTrue(chart.exists)
        reset.click()
        XCTAssertFalse(reset.isEnabled)

        let center = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        center.hover()
        XCUIElement.perform(withKeyModifiers: .option) {
            center.scroll(byDeltaX: 0, deltaY: 20)
        }
        XCTAssertTrue(reset.isEnabled, "Option-scroll over the plot should zoom")
        reset.click()
        XCTAssertFalse(reset.isEnabled)

        app.buttons["host.history.zoom-in"].click()
        XCTAssertTrue(chart.exists)
        app.buttons["host.history.zoom-out"].click()
        XCTAssertTrue(chart.exists)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).hover()
        XCTAssertTrue(app.descendants(matching: .any)["host.history.hover-readout"].waitForExistence(timeout: 3))

        let navigationStart = Date()
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["operations.header"].waitForExistence(timeout: 5))
        XCTAssertLessThan(Date().timeIntervalSince(navigationStart), 5, "Animated chart interaction must not block navigation")
    }

    @MainActor
    func testOperationsUsesAvailableDetailHeight() throws {
        let app = fixtureApp()
        app.launch()
        app.activate()
        app.typeKey("3", modifierFlags: .command)

        let window = app.windows.firstMatch
        let header = app.staticTexts["operations.header"]
        let metrics = app.descendants(matching: .any)["operations.metrics"]
        let showLabel = app.staticTexts["operations.show-label"]
        let timeline = app.descendants(matching: .any)["operations.timeline"]
        let columnFilters = app.descendants(matching: .any)["operations.column-filters"]

        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(metrics.waitForExistence(timeout: 5))
        XCTAssertTrue(showLabel.waitForExistence(timeout: 5))
        XCTAssertTrue(timeline.waitForExistence(timeout: 5))
        XCTAssertTrue(columnFilters.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["operations.release-row"].firstMatch.waitForExistence(timeout: 5))
        let operationHeader = app.buttons["Operation"].firstMatch
        XCTAssertTrue(operationHeader.waitForExistence(timeout: 5))
        XCTAssertLessThan(header.frame.minY, window.frame.midY)
        XCTAssertGreaterThanOrEqual(header.frame.minX, timeline.frame.minX - 1)
        XCTAssertLessThan(header.frame.maxX, metrics.frame.minX)
        XCTAssertLessThanOrEqual(metrics.frame.maxX, window.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(showLabel.frame.width, 33)
        XCTAssertGreaterThan(timeline.frame.height, window.frame.height * 0.45)
        XCTAssertLessThanOrEqual(timeline.frame.maxY, window.frame.maxY + 1)

        let initialWindowFrame = window.frame
        let resizeHandle = window.coordinate(withNormalizedOffset: CGVector(dx: 0.998, dy: 0.998))
        let resizedCorner = resizeHandle.withOffset(CGVector(dx: -100, dy: -60))
        resizeHandle.press(forDuration: 0.1, thenDragTo: resizedCorner)

        XCTAssertNotEqual(window.frame, initialWindowFrame)
        XCTAssertLessThan(header.frame.minY, window.frame.midY)
        XCTAssertGreaterThanOrEqual(header.frame.minX, timeline.frame.minX - 1)
        XCTAssertLessThan(header.frame.maxX, metrics.frame.minX)
        XCTAssertLessThanOrEqual(metrics.frame.maxX, window.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(showLabel.frame.width, 33)
        XCTAssertGreaterThan(timeline.frame.height, window.frame.height * 0.45)
        XCTAssertLessThanOrEqual(timeline.frame.maxY, window.frame.maxY + 1)
    }

    @MainActor
    func testPlatformPulseNavigatesToOperationsAndHost() throws {
        let app = fixtureApp()
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["overview.activity.hud"].waitForExistence(timeout: 5))
        let operationsPulse = app.buttons["overview.pulse.active-operations"]
        XCTAssertTrue(operationsPulse.waitForExistence(timeout: 5))
        operationsPulse.click()
        XCTAssertTrue(app.staticTexts["operations.header"].waitForExistence(timeout: 5))

        app.staticTexts["Overview"].firstMatch.click()
        let hostPulse = app.buttons["overview.pulse.control-plane-checks"]
        XCTAssertTrue(hostPulse.waitForExistence(timeout: 5))
        hostPulse.click()
        XCTAssertTrue(app.descendants(matching: .any)["host.header"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAppsGroupingSearchActiveFilterAndSorting() throws {
        let app = fixtureApp()
        app.launch()
        app.activate()
        app.typeKey("2", modifierFlags: .command)

        let mailRoot = app.descendants(matching: .any)["apps.root.mail-mcp"]
        let disclosure = app.descendants(matching: .any)["apps.disclosure.mail-mcp"]
        let activeOnly = app.descendants(matching: .any)["apps.active-only"]

        XCTAssertTrue(mailRoot.waitForExistence(timeout: 5))
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        disclosure.click()
        XCTAssertTrue(app.descendants(matching: .any)["apps.service.mail-mcp-mcp"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["apps.service.mail-mcp-worker"].waitForExistence(timeout: 5))

        let likeDisclosure = app.descendants(matching: .any)["apps.disclosure.like-trove"]
        XCTAssertTrue(likeDisclosure.waitForExistence(timeout: 5))
        likeDisclosure.click()
        let scheduledJob = app.descendants(matching: .any)["apps.service.like-trove-daily-capture"]
        XCTAssertTrue(scheduledJob.waitForExistence(timeout: 5))
        XCTAssertTrue(scheduledJob.label.contains("Scheduled"))

        XCTAssertTrue(app.buttons["Sort by Status"].waitForExistence(timeout: 5))
        app.buttons["Sort by Status"].click()
        XCTAssertTrue(app.buttons["Sort by Status"].waitForExistence(timeout: 5))
        app.buttons["Sort by Status"].click()

        let contextRoot = app.descendants(matching: .any)["apps.root.contextdb"]
        XCTAssertTrue(contextRoot.waitForExistence(timeout: 5))
        XCTAssertTrue(activeOnly.waitForExistence(timeout: 5))
        activeOnly.click()
        XCTAssertFalse(contextRoot.waitForExistence(timeout: 1))
        activeOnly.click()

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("contextdb")
        XCTAssertTrue(contextRoot.waitForExistence(timeout: 5))
        XCTAssertFalse(mailRoot.exists)

        let flatMode = app.descendants(matching: .any)["apps.presentation.flat"]
        XCTAssertTrue(flatMode.waitForExistence(timeout: 5))
        flatMode.click()
        XCTAssertTrue(app.descendants(matching: .any)["apps.service.contextdb-web"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAppsLeadWithRecentDeploymentAndOpenStepGraph() throws {
        let app = fixtureApp()
        app.launch()
        app.activate()
        app.typeKey("2", modifierFlags: .command)
        let latest = app.descendants(matching: .any)["apps.root.mail-mcp"]
        let older = app.descendants(matching: .any)["apps.root.contextdb"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        XCTAssertLessThan(latest.frame.minY, older.frame.minY, "Recently deployed apps should lead the default list")
        latest.click()
        let suspend = app.buttons["apps.runtime.suspend"]
        XCTAssertTrue(suspend.waitForExistence(timeout: 5))
        XCTAssertFalse(suspend.isEnabled, "Fixture has no mutation authority")
        let open = app.links["View Deployment"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        XCTAssertTrue(app.descendants(matching: .any)["delivery.deployment-activity"].waitForExistence(timeout: 5))
        let build = app.buttons["deployment.step.build"]
        XCTAssertTrue(build.waitForExistence(timeout: 5))
        build.click()
        XCTAssertTrue(app.descendants(matching: .any)["deployment.step-details"].waitForExistence(timeout: 5))
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["host.header"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testActivityExplainsSidebarRollups() throws {
        let app = fixtureApp()
        app.launch()

        let activity = app.descendants(matching: .any)["sidebar.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 5))
        activity.click()

        XCTAssertTrue(app.descendants(matching: .any)["activity.header"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["activity.summary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["activity.in-flight"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["activity.service-health"].waitForExistence(timeout: 5))
        let passingServices = app.descendants(matching: .any)["activity.services.passing"]
        XCTAssertTrue(passingServices.waitForExistence(timeout: 5))
        passingServices.click()
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            fixtureApp().launch()
        }
    }
}
