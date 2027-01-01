import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class IdleReturnTests: XCTestCase {
    func testIdleReturnTransportDoesNotSuspendAfterCleanup() async throws {
        let transport = IdleReturnTransport(session: FakeAutomation())
        await transport.leaveOrigin()
        await transport.finishActivation()
        let observer = expectation(description: "late observer returned")
        let request = expectation(description: "late request returned")
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/wda/apps/activate"))
        Task { await transport.waitForActivation(); observer.fulfill() }
        await fulfillment(of: [observer], timeout: 1)
        Task {
            // The fake session is closed. Only completion matters here.
            _ = try? await transport.send(method: "POST", url: url, body: nil, timeout: 1)
            request.fulfill()
        }
        await fulfillment(of: [request], timeout: 1)
        await transport.finishActivation()
    }

    func testIdleReturnTransportReleasesBothOverlappingActivations() async throws {
        let transport = IdleReturnTransport(session: FakeAutomation())
        await transport.leaveOrigin()
        let requests = expectation(description: "both requests returned")
        requests.expectedFulfillmentCount = 2
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/wda/apps/activate"))
        for _ in 0..<2 {
            Task {
                _ = try? await transport.send(method: "POST", url: url, body: nil, timeout: 1)
                requests.fulfill()
            }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await transport.activationCount < 2 && ContinuousClock.now < deadline { await Task.yield() }
        let count = await transport.activationCount
        await transport.finishActivation()
        XCTAssertEqual(count, 2)
        await fulfillment(of: [requests], timeout: 1)
    }

    func testForegroundDuringIdleReturnKeepsAutomationUntilActivationAnswers() async throws {
        try XCTSkipUnless(AutomationPath.current == .inProcess, "Poki Runner path")
        let previousGate = InProcessWDA.gate.withLock { gate in
            let previous = gate
            gate = InProcessWDA.OpenGate()
            return previous
        }
        defer { InProcessWDA.gate.withLock { $0 = previousGate } }
        let defaults = UserDefaults.standard
        let keys = ["relayAddress", "relayEnabled", "idleStopSeconds.v4"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let setup = SetupState.load()
        let session = FakeAutomation()
        let transport = IdleReturnTransport(session: session)
        addTeardownBlock { await transport.finishActivation() }
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: session, transport: transport)
        defer {
            model.stopSession()
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            setup.save()
        }
        model.loopback.simulate(.working(ms: 9))
        model.setup.loopback = .proxy
        XCTAssertTrue(model.setRelay("https://relay.invalid"))
        model.startSession()
        model.idleStopSeconds = 60
        model.wakeRunner()
        await waitFor("prerequisites answered") { ["failed", "running"].contains(model.runner.state) }
        model.runnerChanged(RunnerStatus(state: "running", code: "local_ddi"))
        await waitFor("automation opened") { model.hasOpenInProcessSession }

        let first = await model.runTool("look", arguments: "{}")
        XCTAssertFalse(first.isError, first.text)
        await waitFor("the read finished") { model.activityText == "Idle" }
        await transport.leaveOrigin()
        model.checkIdle(now: Date().addingTimeInterval(120))
        let returning = expectation(description: "return activation started")
        Task { await transport.waitForActivation(); returning.fulfill() }
        await fulfillment(of: [returning], timeout: 5)

        // UIKit delivers scene activation before XCTest answers the app activation request.
        model.becameActive()
        model.checkIdle(now: Date().addingTimeInterval(120))
        model.checkIdle(now: Date().addingTimeInterval(120))
        // Drain foreground and timer tasks while the activation is deliberately held open.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(session.isOpen, "foreground must not close the session used by the return")
        XCTAssertTrue(model.hasOpenInProcessSession)
        XCTAssertFalse(model.runnerPaused, "another idle tick must not pause an unfinished return")

        await transport.finishActivation()
        await waitFor("idle closes automation after the return") { model.runnerPaused && !session.isOpen }
        let activations = await transport.activationCount
        XCTAssertEqual(activations, 1)

        model.wakeRunner()
        await waitFor("the next prerequisite check answered") { ["failed", "running"].contains(model.runner.state) }
        model.runnerChanged(RunnerStatus(state: "running", code: "local_ddi"))
        await waitFor("the next session opens") { model.hasOpenInProcessSession }
        let next = await model.runTool("look", arguments: "{}")
        XCTAssertFalse(next.isError, next.text)
        XCTAssertTrue(next.text.contains("General"), next.text)
    }

    private func waitFor(_ message: String, _ condition: @escaping () -> Bool) async {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        done.expectationDescription = message
        await fulfillment(of: [done], timeout: 5)
    }
}

private actor IdleReturnTransport: HTTPTransport {
    private let screen: SessionScreenTransport
    private var atOrigin = true
    private var activations: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []
    private(set) var activationCount = 0

    init(session: FakeAutomation) { screen = SessionScreenTransport(session: session) }
    func leaveOrigin() { atOrigin = false }
    func waitForActivation() async {
        if atOrigin || !activations.isEmpty { return }
        await withCheckedContinuation { observers.append($0) }
    }
    private func releaseObservers() {
        for observer in observers { observer.resume() }
        observers.removeAll()
    }
    func finishActivation() {
        atOrigin = true
        releaseObservers()
        for activation in activations { activation.resume() }
        activations.removeAll()
    }
    func send(method: String, url: URL, body: Data?, timeout: Double) async throws -> (status: Int, body: Data) {
        if url.path.hasSuffix("/wda/apps/activate") {
            activationCount += 1
            if !atOrigin {
                releaseObservers()
                await withCheckedContinuation { activations.append($0) }
            }
        }
        if url.path.hasSuffix("/wda/activeAppInfo"), !atOrigin {
            let response: JSON = ["value": ["bundleId": "com.apple.calculator", "name": "Calculator"]]
            return (200, response.data())
        }
        return try await screen.send(method: method, url: url, body: body, timeout: timeout)
    }
}
