import AVFoundation
import WebRTC
import XCTest
@testable import Poki

private final class ActivationTrace: NSObject, RTCAudioSessionDelegate {
    private let lock = NSLock()
    private var events: [Bool] = []

    func audioSession(_ session: RTCAudioSession, willSetActive active: Bool) {
        lock.withLock { events.append(active) }
    }

    var changes: [Bool] { lock.withLock { events } }
}

final class VoiceLinkAudioTests: XCTestCase {
    @MainActor
    func testStalledMediaPathStartsAnotherOfferBeforeHandshakeTimeout() async throws {
        let storage = try IsolatedTestStorage(prefix: "voice-stalled-media")
        VoiceDirect.setEnabled(false, in: storage.storage)
        let time = FakeTime()
        let started = time.now
        let service = LocalVoiceService()
        let direct = LocalVoiceService()
        let listening = expectation(description: "the selected Realtime session became ready")
        direct.onOpen = { XCTAssertTrue(direct.send(["type": "session.created"])) }
        let firstAnswer = expectation(description: "the default path received an answer without ICE candidates")
        let nextOffer = expectation(description: "the Realtime service received a second offer while the first path was stalled")
        var offerTimes: [TimeInterval] = []
        LocalVoiceBridge.answer = { offer in
            offerTimes.append(time.now.timeIntervalSince(started))
            if offerTimes.count == 1 {
                let answer = try await service.answer(offer)
                firstAnswer.fulfill()
                return answer.components(separatedBy: "\r\n")
                    .filter { !$0.hasPrefix("a=candidate:") && $0 != "a=end-of-candidates" }
                    .joined(separator: "\r\n")
            }
            nextOffer.fulfill()
            return try await direct.answer(offer)
        }
        URLProtocol.registerClass(LocalVoiceBridge.self)
        let voice = VoiceModel(
            clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) }, readyCue: { listening.fulfill() },
            time: time.clock, recentAppAudio: { nil }, storage: storage.storage
        )
        defer {
            direct.close()
            service.close()
            LocalVoiceBridge.answer = nil
            URLProtocol.unregisterClass(LocalVoiceBridge.self)
            try? storage.tearDown()
        }
        XCTAssertTrue(voice.setBridge("http://voice-health.test/voice/realtime-test-fixture"))
        let call = Task { await voice.start() }
        await fulfillment(of: [firstAnswer], timeout: 5)
        await time.advance(0.25)
        await fulfillment(of: [nextOffer], timeout: 2)
        if offerTimes.count == 2 {
            await fulfillment(of: [listening, direct.receivedAudio], timeout: 12)
            XCTAssertEqual(voice.phase, .listening)
            let packets = await direct.receivedAudioPackets()
            XCTAssertGreaterThan(packets, 0)
            let stalledPackets = await service.receivedAudioPackets()
            XCTAssertEqual(stalledPackets, 0)
        }
        voice.stop()
        call.cancel()
        await time.advance(31)
        _ = await call.value
        XCTAssertEqual(offerTimes, [0, 0.25], "The second handshake must start within the stagger window")
    }

    @MainActor
    func testChatStartsOpeningCaptureBeforeAnUnavailableBridgeRejectsTheTalk() async throws {
        let storage = try IsolatedTestStorage(prefix: "chat-voice")
        defer { try? storage.tearDown() }
        URLProtocol.registerClass(BridgeTroubleStub.self)
        defer { URLProtocol.unregisterClass(BridgeTroubleStub.self) }
        var startedMicrophone = false
        let voice = VoiceModel(clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) },
                               connection: { event, closed in
                                   let connection = FakeConnection()
                                   connection.onEvent = event
                                   connection.onClosed = closed
                                   connection.onBeforeStartOpeningCapture = { startedMicrophone = true }
                                   return connection
                               }, recentAppAudio: { nil }, storage: storage.storage)
        XCTAssertTrue(voice.setBridge(BridgeTroubleStub.gone))
        RootView.openLiveVoice(voice, prepare: {})
        let rejected = expectation(for: NSPredicate { _, _ in
            if case .lost = voice.phase { return true }
            return false
        }, evaluatedWith: nil)
        await fulfillment(of: [rejected], timeout: 5)
        XCTAssertTrue(startedMicrophone, "A slow or unavailable bridge must not delay opening capture")
        XCTAssertFalse(voice.isOn)
    }

    @MainActor
    func testClosingTalkReleasesAudioAfterRejectedConfiguration() async {
        // Warm up one-time WebRTC audio defaults first so injecting an invalid category exercises
        // the fallback branch reliably even when this test runs alone.
        let warmup = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        await connectToUnavailableEndpoint(warmup)
        warmup.close()

        let priorLogs = Set(AppLog.shared.lines)
        let audio = AVAudioSession.sharedInstance()
        let session = RTCAudioSession.sharedInstance()
        let configuration = RTCAudioSessionConfiguration.webRTC()
        let category = configuration.category
        let invalidCategory = AVAudioSession.Category(rawValue: "InvalidRecordingCategory")
        XCTAssertThrowsError(try audio.setCategory(invalidCategory))
        configuration.category = invalidCategory.rawValue
        defer { configuration.category = category }

        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer { link.close() }
        await connectToUnavailableEndpoint(link)
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(audio.category, .playAndRecord)
        XCTAssertEqual(audio.mode, .voiceChat)
        let fallbackLogs = AppLog.shared.lines.filter {
            !priorLogs.contains($0) && $0.contains("RTCAudioSession configuration fallback:")
        }
        XCTAssertFalse(fallbackLogs.isEmpty, "Rejected WebRTC configuration must enter and log the fallback branch")
        link.close()
        XCTAssertFalse(session.isActive, "Closing the talk should release the recording session")
    }

    @MainActor
    func testOpeningCaptureConnectionActivatesWebRTCAudioSessionAndReleasesOnClose() async {
        let session = RTCAudioSession.sharedInstance()
        let audio = OpeningVoiceAudio(session: 1, playReadyChime: false)
        let capture = OpeningVoiceCapture(audio: audio)
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        link.useOpeningCapture(capture)
        defer { link.close() }

        await connectToUnavailableEndpoint(link)
        XCTAssertTrue(session.isActive, "VoiceLink with openingCapture must activate RTCAudioSession instead of leaving webrtc active false")
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playAndRecord)
        XCTAssertEqual(AVAudioSession.sharedInstance().mode, .voiceChat)

        link.close()
        XCTAssertFalse(session.isActive, "Closing VoiceLink must release its balanced RTCAudioSession activation")
    }

    @MainActor
    func testOpeningCaptureRetryKeepsAudioSessionActiveUntilCaptureReleases() async throws {
        let session = RTCAudioSession.sharedInstance()
        let trace = ActivationTrace()
        session.add(trace)
        defer { session.remove(trace) }
        let first = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        let capture = try XCTUnwrap(try first.startOpeningCapture(session: 1))
        defer {
            first.close()
            _ = capture.audio.stopCapture(session: 1)
        }
        XCTAssertTrue(session.isActive, "Starting opening capture must activate RTCAudioSession")

        await connectToUnavailableEndpoint(first)
        XCTAssertTrue(session.isActive)
        first.close()
        XCTAssertTrue(session.isActive, "Closing the first failed attempt must keep opening capture's audio session active for retry")

        let second = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        second.useOpeningCapture(capture)
        defer { second.close() }
        await connectToUnavailableEndpoint(second)
        XCTAssertTrue(session.isActive)
        second.close()
        XCTAssertTrue(session.isActive, "Closing the failed retry must keep opening capture's audio session active until capture releases")

        _ = capture.audio.stopCapture(session: 1)
        XCTAssertFalse(session.isActive, "Stopping opening capture must release the final RTCAudioSession activation")
        XCTAssertEqual(trace.changes, [true, false], "Both retry attempts share the opening microphone")
    }

    func testParseMaxMessageSizeAndScreenBudgetRespectNegotiatedSDPLimit() {
        let withSize = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=max-message-size:16384\r\n"
        XCTAssertEqual(VoiceLink.parseMaxMessageSize(in: withSize), 16_384)
        XCTAssertEqual(VoiceScreen.base64Limit(forMaxMessageBytes: 16_384), 12_384)

        let largeSize = "v=0\r\na=max-message-size:262144\r\n"
        XCTAssertEqual(VoiceLink.parseMaxMessageSize(in: largeSize), 262_144)
        XCTAssertEqual(VoiceScreen.base64Limit(forMaxMessageBytes: 262_144), VoiceScreen.limit)

        let missing = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
        XCTAssertNil(VoiceLink.parseMaxMessageSize(in: missing))
        XCTAssertEqual(VoiceScreen.base64Limit(forMaxMessageBytes: nil), VoiceScreen.limit)

        let zero = "v=0\r\na=max-message-size:0\r\n"
        XCTAssertNil(VoiceLink.parseMaxMessageSize(in: zero))
    }

    @MainActor
    private func connectToUnavailableEndpoint(_ link: VoiceLink) async {
        do {
            try await link.connect(secret: "test", base: URL(string: "poki-test://realtime")!)
            XCTFail("The call request should fail locally")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .unsupportedURL)
        }
    }
}

private final class LocalVoiceService: NSObject, RTCPeerConnectionDelegate, RTCRtpReceiverDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    let dataChannelOpened = XCTestExpectation(description: "the local data channel opened")
    @MainActor private var announcedOpen = false
    @MainActor var onOpen: (() -> Void)?
    let receivedAudio = XCTestExpectation(description: "the peer received microphone audio")
    private let factory = RTCPeerConnectionFactory()
    @MainActor private var peer: RTCPeerConnection?
    @MainActor private var channel: RTCDataChannel?
    @MainActor private var receiver: RTCRtpReceiver?
    @MainActor private var gathering: CheckedContinuation<Void, Never>?

    @MainActor
    func answer(_ offer: String) async throws -> String {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            throw VoiceError.noWebRTC
        }
        self.peer = peer
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer)) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { done in
            peer.answer(for: constraints) { answer, error in
                if let answer { done.resume(returning: answer) }
                else { done.resume(throwing: error ?? VoiceError.noOffer) }
            }
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(answer) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        if peer.iceGatheringState != .complete {
            await withCheckedContinuation { gathering = $0 }
        }
        return try XCTUnwrap(peer.localDescription).sdp
    }

    @MainActor
    func close() {
        receiver?.delegate = nil
        receiver = nil
        channel?.delegate = nil
        channel?.close()
        peer?.close()
        channel = nil
        peer = nil
        gathering?.resume()
        gathering = nil
    }

    @MainActor
    func send(_ event: [String: Any]) -> Bool {
        guard let channel, channel.readyState == .open,
              let data = try? JSONSerialization.data(withJSONObject: event) else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    @MainActor
    func receivedAudioPackets() async -> UInt64 {
        guard let peer else { return 0 }
        return await withCheckedContinuation { done in
            peer.statistics { report in
                let packets = report.statistics.values.reduce(UInt64(0)) { total, stat in
                    guard stat.type == "inbound-rtp", (stat.values["kind"] as? String) == "audio" else { return total }
                    return total + ((stat.values["packetsReceived"] as? NSNumber)?.uint64Value ?? 0)
                }
                done.resume(returning: packets)
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        rtpReceiver.delegate = self
        (rtpReceiver.track as? RTCAudioTrack)?.source.volume = 0
        Task { @MainActor [weak self] in self?.receiver = rtpReceiver }
    }

    func rtpReceiver(_ rtpReceiver: RTCRtpReceiver, didReceiveFirstPacketFor mediaType: RTCRtpMediaType) {
        if mediaType == .audio { receivedAudio.fulfill() }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        Task { @MainActor [weak self] in
            self?.gathering?.resume()
            self?.gathering = nil
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        Task { @MainActor [weak self] in
            self?.channel = dataChannel
            dataChannel.delegate = self
            self?.announceOpen(dataChannel)
        }
    }

    @MainActor private func announceOpen(_ channel: RTCDataChannel) {
        guard channel.readyState == .open, !announcedOpen else { return }
        announcedOpen = true
        dataChannelOpened.fulfill()
        onOpen?()
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        Task { @MainActor [weak self] in self?.announceOpen(dataChannel) }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}

private final class LocalVoiceBridge: URLProtocol, @unchecked Sendable {
    @MainActor static var answer: ((String) async throws -> String)?
    private var loading: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "voice-health.test" ||
            (request.url?.absoluteString == "https://api.openai.com/v1/realtime/calls" &&
             request.value(forHTTPHeaderField: "Authorization") == "Bearer local-realtime-fixture")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        loading = Task { @MainActor [self] in
            do {
                let body: Data
                if request.url?.lastPathComponent == "token" {
                    if request.url?.pathComponents.contains("realtime-test-fixture") == true {
                        body = Data(#"{"value":"local-realtime-fixture","model":"gpt-realtime","local_tools":[]}"#.utf8)
                    } else {
                        body = Data(#"{"live":true,"model":"local-voice","local_tools":[]}"#.utf8)
                    }
                } else {
                    var data = request.httpBody ?? Data()
                    if let stream = request.httpBodyStream {
                        stream.open()
                        defer { stream.close() }
                        var buffer = [UInt8](repeating: 0, count: 65_536)
                        while stream.hasBytesAvailable {
                            let count = stream.read(&buffer, maxLength: buffer.count)
                            if count <= 0 { break }
                            data.append(buffer, count: count)
                        }
                    }
                    guard let answer = Self.answer else { throw VoiceError.noOffer }
                    if request.url?.lastPathComponent == "calls" {
                        let sdp = try await answer(String(decoding: data, as: UTF8.self))
                        body = Data(sdp.utf8)
                    } else {
                        let json = try JSONSerialization.jsonObject(with: data) as? [String: String]
                        guard let offer = json?["sdp"] else { throw VoiceError.noOffer }
                        body = try JSONSerialization.data(withJSONObject: ["sdp": try await answer(offer)])
                    }
                }
                try Task.checkCancellation()
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) }
            }
        }
    }
    override func stopLoading() { loading?.cancel() }
}
