import Foundation
import WebRTC
import XCTest
@testable import Poki

@MainActor
final class VoiceConnectionRaceTests: XCTestCase {
    func testFastDefaultDoesNotRequestAnotherTicket() async throws {
        try await withCall { call, start in
            await call.time.advance(0.1)
            call.normal.finish()
            _ = await start.value
            await call.time.advance(1)
            XCTAssertEqual(TicketService.issued, 1)
            XCTAssertFalse(call.normal.closed)
            XCTAssertNil(call.direct.ticket)
        }
    }

    func testDefaultChannelOpensBetweenLastPollAndDirectDeadline() async throws {
        try await withCall(pollDefaultChannel: true) { call, start in
            call.direct.started.isInverted = true
            await call.time.advance(0.240)
            await call.time.advance(0.009)
            call.normal.isDataChannelOpen = true
            await call.time.advance(0.001)
            await fulfillment(of: [call.direct.started], timeout: 0.5)
            XCTAssertEqual(TicketService.issued, 1)
            XCTAssertNil(call.direct.ticket)

            await call.time.advance(0.010)
            _ = await start.value
            call.normal.sessionCreated()
            XCTAssertEqual(call.model.phase, .listening)
            XCTAssertEqual(call.cues, 1)
            XCTAssertEqual(call.normal.microphoneRequested, true)
            XCTAssertNil(call.direct.microphoneRequested)
        }
    }

    func testDirectWinsWhileDefaultIsStillWaiting() async throws {
        try await withCall { call, start in
            let began = call.time.now
            await call.time.advance(0.249)
            XCTAssertNil(call.direct.ticket)
            await call.time.advance(0.001)
            await fulfillment(of: [call.direct.started], timeout: 2)
            guard call.direct.ticket != nil else { return }
            XCTAssertEqual(call.normal.excludesVPN, false)
            XCTAssertEqual(call.direct.excludesVPN, true)
            XCTAssertNotEqual(call.direct.ticket, call.normal.ticket)
            call.direct.finish()
            _ = await start.value
            call.direct.sessionCreated()
            XCTAssertEqual(call.model.phase, .listening)
            XCTAssertTrue(call.normal.closed)
            XCTAssertFalse(call.direct.closed)
            XCTAssertFalse(call.normal.waiting)
            XCTAssertLessThan(call.time.now.timeIntervalSince(began), 1)
        }
    }

    func testSimultaneouslyReadyPeersDeliverOneSession() async throws {
        try await withCall { call, start in
            await call.time.advance(0.25)
            await fulfillment(of: [call.direct.started], timeout: 2)
            guard call.direct.ticket != nil else { return }
            call.normal.finish()
            call.direct.finish()
            _ = await start.value
            let survivors = [call.normal, call.direct].filter { !$0.closed }
            XCTAssertEqual(survivors.count, 1)
            guard let winner = survivors.first else { return }
            let loser = call.normal === winner ? call.direct : call.normal
            loser.sessionCreated()
            XCTAssertEqual(call.model.phase, .connecting)
            winner.sessionCreated()
            XCTAssertEqual(call.model.phase, .listening)
            XCTAssertEqual(call.cues, 1)
        }
    }

    func testStopCancellationAndBothFailuresReleaseBothPeers() async throws {
        for end in ["stop", "cancel", "failure"] {
            try await withCall { call, start in
                await call.time.advance(0.25)
                await fulfillment(of: [call.direct.started], timeout: 2)
                guard call.direct.ticket != nil else { return }
                switch end {
                case "stop": call.model.stop()
                case "cancel": start.cancel()
                default:
                    call.normal.finish(VoiceError.noPath("failed"))
                    call.direct.finish(VoiceError.dataChannelTimeout("checking"))
                }
                _ = await start.value
                XCTAssertTrue(call.normal.closed && call.direct.closed, end)
                XCTAssertFalse(call.normal.waiting || call.direct.waiting, end)
                XCTAssertFalse(call.model.isOn, end)
                XCTAssertEqual(TicketService.issued, 2, end)
                if end == "failure" {
                    XCTAssertEqual(call.model.phase, .lost(VoiceError.dataChannelTimeout("checking").words))
                } else {
                    XCTAssertEqual(call.model.phase, .off, end)
                }
            }
        }
    }

    private func withCall(pollDefaultChannel: Bool = false,
                          _ verify: (RaceCall, Task<Int?, Never>) async throws -> Void) async throws {
        let storage = try IsolatedTestStorage(prefix: "voice-connection-race")
        VoiceDirect.setEnabled(false, in: storage.storage)
        TicketService.reset()
        URLProtocol.registerClass(TicketService.self)
        defer {
            URLProtocol.unregisterClass(TicketService.self)
            try? storage.tearDown()
        }
        let call = RaceCall(storage: storage.storage)
        if pollDefaultChannel { call.normal.pollClock = call.time.clock }
        let start = Task { await call.model.start() }
        await fulfillment(of: [call.normal.started], timeout: 2)
        try await verify(call, start)
        call.model.stop()
        start.cancel()
        call.normal.finish()
        call.direct.finish()
        await call.time.advance(60)
        _ = await start.value
    }
}

@MainActor
private final class RaceCall {
    let time = FakeTime()
    let normal = GatedPeer()
    let direct = GatedPeer()
    var cues = 0
    let storage: PokiStorage
    private var peersMade = 0
    lazy var model: VoiceModel = {
        let model = VoiceModel(clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) },
                               readyCue: { [weak self] in self?.cues += 1 },
                               connection: { [unowned self] event, _ in
            let peer = peersMade == 0 ? normal : direct
            peersMade += 1
            peer.onEvent = event
            return peer
        }, time: time.clock, recentAppAudio: { nil }, storage: storage)
        XCTAssertTrue(model.setBridge("http://voice-tickets.test/voice/local-testing-secret"))
        return model
    }()

    init(storage: PokiStorage) { self.storage = storage }
}

private final class GatedPeer: VoiceConnection, @unchecked Sendable {
    let started = XCTestExpectation(description: "the peer received its ticket")
    private let gate = AsyncThrowingStream<Void, Error>.makeStream()
    @MainActor var onEvent: (([String: Any]) -> Void)?
    @MainActor private(set) var ticket: String?
    @MainActor private(set) var excludesVPN: Bool?
    @MainActor private(set) var closed = false
    @MainActor private(set) var waiting = false
    @MainActor var isDataChannelOpen = false
    @MainActor var pollClock: VoiceClock?
    @MainActor private(set) var microphoneRequested: Bool?

    @MainActor func connect(secret: String, base: URL?, microphone: Bool, direct: Bool) async throws {
        ticket = secret
        microphoneRequested = microphone
        excludesVPN = direct
        waiting = true
        defer { waiting = false }
        started.fulfill()
        if let pollClock {
            try await VoiceConnectionWait(time: pollClock).untilDataChannelOpens {
                (isDataChannelOpen ? .open : .connecting, .connected, "connected")
            }
            return
        }
        for try await _ in gate.stream {}
        try Task.checkCancellation()
    }
    @MainActor func finish(_ error: Error? = nil) { gate.continuation.finish(throwing: error) }
    @MainActor func close() {
        closed = true
        finish(CancellationError())
    }
    @MainActor func sessionCreated() { onEvent?(["type": "session.created"]) }
    func send(_ event: [String: Any]) -> Bool { true }
    func setRemoteVolume(_ value: Double) {}
    @MainActor func diagnose(_ write: @escaping @MainActor (String) -> Void) {}
}

private final class TicketService: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var issued: Int { lock.withLock { count } }
    static func reset() { lock.withLock { count = 0 } }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "voice-tickets.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let ticket = Self.lock.withLock { Self.count += 1; return "fixture-\(Self.count)" }
        let body = try! JSONSerialization.data(withJSONObject: ["value": ticket, "model": "gpt-realtime", "local_tools": []])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
