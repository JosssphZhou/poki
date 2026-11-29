import AudioToolbox
import AVFoundation
import Security
import WebRTC
import XCTest
@testable import Poki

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
    func testSubscriptionHandshakeTimeoutsKeepTheirStageInForegroundAndBackground() async throws {
        for (background, endsDuringHandshake) in [
            ("foreground", false), ("background", false), ("during connection", false), ("during connection", true)
        ] {
            for receivesAnswer in [false, true] {
                let storage = try IsolatedTestStorage(prefix: "voice-subscription-timeout")
                VoiceDirect.setEnabled(false, in: storage.storage)
                try storage.seedCodexCredential(accessToken: "fixture-codex-voice-access", account: nil,
                                                accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
                ModelKeys.setSelectedProvider(.chatgpt, in: storage.storage)
                let time = FakeTime()
                let codex = FakeSubscriptionVoice()
                let services = [LocalVoiceService(), LocalVoiceService()]
                let requested = (0..<(receivesAnswer ? 2 : 1)).map { XCTestExpectation(description: "subscription offer \($0) sent") }
                let channelWait = (0..<(receivesAnswer ? 2 : 0)).map { XCTestExpectation(description: "answer \($0) accepted; channel still waiting") }
                var waiting = [false, false]
                var connections = 0
                codex.startAnswer = { offer in
                    let attempt = codex.startCount - 1
                    XCTAssertTrue(offer.contains("v=0"), "The subscription service must receive a real SDP offer")
                    guard requested.indices.contains(attempt) else {
                        XCTFail("Unexpected additional subscription offer")
                        throw CodexVoice.Failure.unavailable
                    }
                    requested[attempt].fulfill()
                    await time.clock.sleep(.seconds(receivesAnswer ? 5 : 60))
                    try Task.checkCancellation()
                    guard receivesAnswer else { throw CodexVoice.Failure.timedOut }
                    let answer = try await services[attempt].answer(offer)
                    return answer.components(separatedBy: "\r\n")
                        .filter { !$0.hasPrefix("a=candidate:") && $0 != "a=end-of-candidates" }
                        .joined(separator: "\r\n")
                }
                let voice = VoiceModel(
                    clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) }, readyCue: {},
                    connection: { onEvent, onClosed in
                        let attempt = connections
                        connections += 1
                        return VoiceLink(onEvent: onEvent, onClosed: onClosed, connectionClock: VoiceClock(
                            now: time.clock.now,
                            sleep: { duration in
                                if !waiting[attempt] {
                                    waiting[attempt] = true
                                    channelWait[attempt].fulfill()
                                }
                                await time.clock.sleep(duration)
                            }
                        ))
                    },
                    time: time.clock, recentAppAudio: { nil }, codex: codex, storage: storage.storage
                )
                defer {
                    voice.stop()
                    services.forEach { $0.close() }
                    NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
                    try? storage.tearDown()
                }
                NotificationCenter.default.post(
                    name: background == "background" ? UIApplication.didEnterBackgroundNotification : UIApplication.willEnterForegroundNotification,
                    object: nil
                )
                let start = Task { await voice.start() }
                await fulfillment(of: [requested[0]], timeout: 2)
                await time.advance(0.25)
                XCTAssertEqual(codex.startCount, 1, "A pending subscription handshake must stay on one path")
                if background == "during connection" {
                    NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                }
                if receivesAnswer {
                    for attempt in 0..<2 {
                        if attempt == 1 {
                            await fulfillment(of: [requested[1]], timeout: 2)
                            if codex.startCount < 2 { break }
                        }
                        await time.advance(5)
                        await fulfillment(of: [channelWait[attempt]], timeout: 2)
                        XCTAssertEqual(voice.phase, .connecting)
                        if endsDuringHandshake && attempt == 1 {
                            voice.stop()
                            start.cancel()
                        }
                        await time.advance(31)
                    }
                } else {
                    if endsDuringHandshake {
                        voice.stop()
                        start.cancel()
                    }
                    await time.advance(60)
                }
                await start.value
                let expected: VoicePhase = endsDuringHandshake ? .off : .lost(receivesAnswer
                    ? "The voice service answered, but its data channel did not open in time. Check the network, then try again."
                    : "Voice signalling timed out before the service returned a session description. Check the network, then try again."
                )
                XCTAssertEqual(voice.phase, expected, "The \(background) subscription must retain its failed handshake stage")
                XCTAssertEqual(codex.startCount, receivesAnswer ? 2 : 1,
                               "An answered connection allows one complete direct retry")
                XCTAssertFalse(voice.isOn)
                services.forEach { $0.close() }
                XCTAssertFalse(RTCAudioSession.sharedInstance().isActive, "Handshake failure must release recording")
                await time.advance(100)
                XCTAssertEqual(voice.phase, expected, "Late timeouts must not overwrite an ended subscription")
            }
        }
    }

    @MainActor
    func testUnavailableInputDoesNotAnnounceReadinessOrAffectTheNextCall() async throws {
        let storage = try IsolatedTestStorage(prefix: "voice-ready-input")
        VoiceDirect.setEnabled(false, in: storage.storage)
        URLProtocol.registerClass(LocalVoiceBridge.self)
        let failedService = LocalVoiceService()
        let workingService = LocalVoiceService()
        let time = FakeTime()
        var healthy = false
        var cues = 0
        let secondTranscript = expectation(description: "the healthy session delivered its transcript")
        LocalVoiceBridge.answer = { offer in
            try await (healthy ? workingService : failedService).answer(offer)
        }
        failedService.onOpen = {
            XCTAssertTrue(failedService.send(["type": "session.started"]))
        }
        workingService.onOpen = {
            XCTAssertTrue(workingService.send(["type": "session.started"]))
            XCTAssertTrue(workingService.send(["type": "session.input_transcript.delta", "delta": "Hello "]))
            XCTAssertTrue(workingService.send(["type": "session.input_transcript.delta", "delta": "world"]))
        }
        let voice = VoiceModel(
            clearTap: { _, _, _ in .clear },
            phoneTool: { _, _, _ in ("", false, nil) },
            readyCue: { cues += 1 },
            connection: { onEvent, onClosed in
                VoiceLink(onEvent: { event in
                    onEvent(event)
                    if healthy, event["delta"] as? String == "world" { secondTranscript.fulfill() }
                }, onClosed: onClosed, captureClock: time.clock, captureSnapshot: { _ in
                    VoiceCaptureSnapshot(inputChannels: healthy ? 1 : 0, capturedSeconds: healthy ? 1 : 0, sentPackets: healthy ? 10 : 0)
                })
            },
            recentAppAudio: { nil },
            storage: storage.storage
        )
        defer {
            voice.stop()
            failedService.close()
            workingService.close()
            LocalVoiceBridge.answer = nil
            URLProtocol.unregisterClass(LocalVoiceBridge.self)
            try? storage.tearDown()
        }
        XCTAssertTrue(voice.setBridge("http://voice-health.test/voice/local-audio-test-fixture"))
        let first = Task { await voice.start() }
        await fulfillment(of: [failedService.dataChannelOpened, failedService.receivedAudio], timeout: 5)
        XCTAssertEqual(voice.phase, .connecting, "An unverified microphone must not appear ready")
        XCTAssertEqual(cues, 0, "An unavailable microphone must not play the ready cue")
        await time.advance(3)
        await time.advance(3)
        await first.value
        XCTAssertEqual(voice.phase, .lost(
            "Voice connected, but no microphone input is available. Check the microphone permission or reconnect your audio device, then try again."
        ))
        failedService.close()
        XCTAssertFalse(voice.isOn)
        XCTAssertFalse(RTCAudioSession.sharedInstance().isActive)

        cues = 0
        healthy = true
        await voice.start()
        await fulfillment(of: [secondTranscript], timeout: 2)
        XCTAssertEqual(voice.phase, .listening)
        XCTAssertEqual(cues, 1, "The healthy retry must announce readiness")
        XCTAssertEqual(voice.lines.last { $0.role == .you }?.text, "Hello world")
        voice.stop()
        workingService.close()
        await time.advance(3)
        XCTAssertFalse(voice.isOn)
        XCTAssertFalse(RTCAudioSession.sharedInstance().isActive)
    }

    @MainActor
    func testListeningVoiceReportsMicrophoneUnavailableWhenInputStops() async throws {
        URLProtocol.registerClass(LocalVoiceBridge.self)
        defer { URLProtocol.unregisterClass(LocalVoiceBridge.self) }
        for losesChannels in [true, false] {
            let storage = try IsolatedTestStorage(prefix: "voice-input-loss")
            VoiceDirect.setEnabled(false, in: storage.storage)
            let service = LocalVoiceService()
            LocalVoiceBridge.answer = { try await service.answer($0) }
            let time = FakeTime()
            var inputFailed = false
            let ready = expectation(description: "voice session became ready")
            let voice = VoiceModel(
                clearTap: { _, _, _ in .clear },
                phoneTool: { _, _, _ in ("", false, nil) },
                readyCue: {},
                connection: { onEvent, onClosed in
                    VoiceLink(onEvent: { event in
                        onEvent(event)
                        if event["type"] as? String == "session.started" { ready.fulfill() }
                    }, onClosed: onClosed, captureClock: time.clock, captureSnapshot: { _ in
                        VoiceCaptureSnapshot(
                            inputChannels: inputFailed && losesChannels ? 0 : 1,
                            capturedSeconds: 1, sentPackets: 10
                        )
                    })
                },
                recentAppAudio: { nil },
                storage: storage.storage
            )
            defer {
                voice.stop()
                service.close()
                LocalVoiceBridge.answer = nil
                try? storage.tearDown()
            }
            XCTAssertTrue(voice.setBridge("http://voice-health.test/voice/local-audio-test-fixture"))
            await voice.start()
            await fulfillment(of: [service.dataChannelOpened], timeout: 2)
            XCTAssertTrue(service.send(["type": "session.started"]))
            await fulfillment(of: [ready], timeout: 2)
            XCTAssertEqual(voice.phase, .listening)

            inputFailed = true
            for _ in 0..<3 { await time.advance(3) }

            XCTAssertEqual(voice.phase, .lost(
                "Voice connected, but no microphone input is available. Check the microphone permission or reconnect your audio device, then try again."
            ), "Input loss after listening must not remain a usable call")
            XCTAssertFalse(voice.isOn, "Microphone failure must end recording")
            service.close()
            XCTAssertFalse(RTCAudioSession.sharedInstance().isActive, "The failed call must release its recording activation")
        }
    }

    @MainActor
    func testNativeMicrophoneDeliversAudioToTheConnectedPeer() async throws {
        let service = LocalVoiceService()
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer {
            link.close()
            service.close()
        }
        try await link.connectLive(microphone: true, direct: false) { offer in
            try await service.answer(offer)
        }
        await fulfillment(of: [service.receivedAudio], timeout: 5)
        let packets = await service.receivedAudioPackets()
        XCTAssertGreaterThan(packets, 0, "The connected peer must receive microphone audio")
    }

    @MainActor
    func testNativeMicrophoneWithNoInputReportsMicrophoneUnavailable() async throws {
        let service = LocalVoiceService()
        let link = VoiceLink(
            onEvent: { _ in }, onClosed: { _ in },
            captureClock: VoiceClock(sleep: { _ in }),
            captureSnapshot: { _ in
                VoiceCaptureSnapshot(inputChannels: 0, capturedSeconds: 0, sentPackets: 0)
            }
        )
        link.diagnose { _ in }
        defer {
            link.close()
            service.close()
        }
        var failure: Error?
        do {
            try await link.connectLive(microphone: true, direct: false) { offer in
                try await service.answer(offer)
            }
        } catch {
            failure = error
        }
        XCTAssertEqual(
            failure.map { VoiceError.reason(for: $0) },
            "Voice connected, but no microphone input is available. Check the microphone permission or reconnect your audio device, then try again."
        )
    }

    @MainActor
    func testVoiceRecoversWhenReopeningTheMicrophoneRestoresInput() async throws {
        let service = LocalVoiceService()
        let input = ReopenedMicrophoneInput()
        let audio = OpeningVoiceAudio(
            session: 43,
            playReadyChime: false,
            zeroInputRecoveryEnabled: true,
            sleep: { _ in input.expireInputWait() },
            isInputMuted: { false },
            isInBackground: { false },
            renderAudioUnitInput: { _, generation, _, _, _, frames, buffer in
                input.render(generation: generation, frames: frames, buffer: buffer)
            }
        )
        input.attach(audio)
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer {
            link.close()
            _ = audio.stopCapture(session: 43)
            service.close()
        }
        try audio.startCapture()
        link.useOpeningCapture(OpeningVoiceCapture(audio: audio))

        var failure: Error?
        do {
            try await link.connectLive(microphone: true, direct: false) { offer in
                try await service.answer(offer)
            }
        } catch {
            failure = error
        }
        XCTAssertNil(failure, "A recoverable microphone fault must not end a connected call")
        XCTAssertTrue(audio.hasObservedNonZeroInput, "Recovery must produce real processed microphone input")
    }

    @MainActor
    func testConnectedVoiceWithFailedCaptureReportsMicrophoneUnavailable() async throws {
        let service = LocalVoiceService()
        let audio = OpeningVoiceAudio(
            session: 42,
            playReadyChime: false,
            zeroInputRecoveryEnabled: true,
            sleep: { _ in },
            isInputMuted: { false },
            isInBackground: { false },
            renderAudioUnitInput: { _, _, _, _, _, _, _ in -50 }
        )
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer {
            link.close()
            _ = audio.stopCapture(session: 42)
            service.close()
        }
        try audio.startCapture()
        link.useOpeningCapture(OpeningVoiceCapture(audio: audio))

        var failure: Error?
        do {
            try await link.connectLive(microphone: true, direct: false) { offer in
                try await service.answer(offer)
            }
        } catch {
            failure = error
        }
        XCTAssertEqual(
            failure.map { VoiceError.reason(for: $0) },
            "Voice connected, but no microphone input is available. Check the microphone permission or reconnect your audio device, then try again."
        )
    }

    @MainActor
    func testDataChannelTimeoutNamesTheStageAfterSignalling() async {
        var elapsed: TimeInterval = 0
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = VoiceClock(now: { start.addingTimeInterval(elapsed) }, sleep: { _ in
            elapsed += 1
        })
        do {
            try await VoiceConnectionWait(time: clock).untilDataChannelOpens {
                (.connecting, .connected, "connected")
            }
            XCTFail("A data channel that never opens must time out")
        } catch {
            XCTAssertEqual(
                VoiceError.reason(for: error),
                "The voice service answered, but its data channel did not open in time. Check the network, then try again."
            )
        }
    }

    @MainActor
    func testDataChannelCanOpenFifteenSecondsAfterTheAnswer() async {
        var elapsed: TimeInterval = 0
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = VoiceClock(now: { start.addingTimeInterval(elapsed) }, sleep: { _ in
            elapsed += 1
        })
        var failure: Error?
        do {
            try await VoiceConnectionWait(time: clock).untilDataChannelOpens {
                (
                    elapsed >= 15 ? .open : .connecting,
                    elapsed >= 10 ? .connected : .connecting,
                    elapsed >= 10 ? "connected" : "checking"
                )
            }
        } catch {
            failure = error
        }
        XCTAssertNil(failure, "A data channel opening after 15 seconds must survive the handshake window")
    }

    @MainActor
    func testSignallingTimeoutNamesTheFailedStage() async {
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer { link.close() }

        do {
            try await link.connectLive(microphone: false, direct: false) { _ in
                throw URLError(.timedOut)
            }
            XCTFail("A signalling timeout must not open the voice connection")
        } catch {
            XCTAssertEqual(
                VoiceError.reason(for: error),
                "Voice signalling timed out before the service returned a session description. Check the network, then try again."
            )
        }
    }

    @MainActor
    func testRejectedAudioConfigurationStillDeliversInputAndReleasesOnClose() async throws {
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
        RTCAudioSessionConfiguration.setWebRTC(configuration)
        defer {
            configuration.category = category
            RTCAudioSessionConfiguration.setWebRTC(configuration)
        }

        let service = LocalVoiceService()
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        defer {
            link.close()
            service.close()
        }
        try await link.connectLive(microphone: true, direct: false) { offer in
            try await service.answer(offer)
        }
        await fulfillment(of: [service.receivedAudio], timeout: 5)
        let packets = await service.receivedAudioPackets()
        XCTAssertGreaterThan(packets, 0, "Fallback configuration must deliver microphone audio")
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(audio.category, .playAndRecord)
        XCTAssertEqual(audio.mode, .voiceChat)
        let fallbackLogs = AppLog.shared.lines.filter {
            !priorLogs.contains($0) && $0.contains("RTCAudioSession configuration fallback:")
        }
        XCTAssertFalse(fallbackLogs.isEmpty, "Rejected WebRTC configuration must enter and log the fallback branch")
        link.close()
        service.close()
        XCTAssertFalse(session.isActive, "Closing both local peers should release the recording session")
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

private final class ReopenedMicrophoneInput: @unchecked Sendable {
    private let lock = NSLock()
    private weak var audio: OpeningVoiceAudio?
    private var failedGeneration: UInt64?

    func attach(_ audio: OpeningVoiceAudio) {
        lock.withLock { self.audio = audio }
    }

    func render(generation: UInt64, frames: UInt32, buffer: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        guard lock.withLock({ failedGeneration.map { generation > $0 } ?? false }) else { return -50 }
        buffer.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self).update(repeating: 1_234, count: Int(frames))
        return noErr
    }

    func expireInputWait() {
        guard let audio = lock.withLock({ audio }), let generation = audio.activeAudioUnitGeneration else { return }
        let reopened = lock.withLock {
            guard let failedGeneration else {
                self.failedGeneration = generation
                return false
            }
            return generation > failedGeneration
        }
        guard reopened else { return }
        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        _ = audio.handleAudioUnitInput(
            ioActionFlags: &flags,
            inTimeStamp: &timestamp,
            inBusNumber: 1,
            inNumberFrames: 480
        )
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
