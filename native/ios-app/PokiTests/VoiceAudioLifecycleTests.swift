import AVFAudio
import AVFoundation
import PiSwiftAI
import PokiCore
import Security
import WebRTC
import XCTest
@testable import Poki

@MainActor
final class VoiceAudioLifecycleTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        URLProtocol.registerClass(BridgeStub.self)
    }

    override func tearDownWithError() throws {
        URLProtocol.unregisterClass(BridgeStub.self)
        try super.tearDownWithError()
    }

    private final class MinimalSocketAdapter: VoiceSocketAdapter {
        private let onHandshake: (@MainActor () async throws -> Void)?

        init(onHandshake: (@MainActor () async throws -> Void)? = nil) {
            self.onHandshake = onHandshake
        }

        func makeRequest(secret: String) throws -> URLRequest {
            URLRequest(url: URL(string: "ws://127.0.0.1:9")!)
        }
        func handshake(send: (String) async throws -> Void,
                       receive: () async throws -> [String: Any]) async throws {
            if let onHandshake { try await onHandshake() }
        }
        func encodeMicrophonePCM(_ pcm16LE: Data) -> [String: Any]? { nil }
        func translateClientEvent(_ event: [String: Any], controls: VoiceSocketControls) -> [[String: Any]] { [] }
        func translateServerMessage(_ message: [String: Any], controls: VoiceSocketControls) {}
        func mapConnectionError(_ error: Error, httpStatus: Int, closeCode: Int, closeReason: String, secret: String?) -> Error { error }
    }

    @MainActor
    private final class ControllableVoiceTaskExecutor: VoiceTaskExecuting {
        let entered = TestSignal()
        let release = TestSignal()
        var outcome: VoiceDelegationOutcome = .completed("Opened Notes")
        private(set) var cancelCount = 0
        private(set) var resetCount = 0

        func run(
            goal _: String,
            account _: VoiceAccount,
            storage _: PokiStorage,
            macTools _: MacForwardSessionSnapshot,
            performTool _: @escaping @MainActor (Poki.ToolCall) async -> PokiCore.ToolAnswer
        ) async -> VoiceDelegationOutcome {
            entered.signal()
            _ = await release.wait(timeout: .seconds(5), description: "release delegated Gemini task")
            return outcome
        }

        func cancel() { cancelCount += 1 }
        func resetSession() { resetCount += 1 }
    }

    private func withIsolatedChatGPTStorage(_ run: (PokiStorage) async throws -> Void) async throws {
        let isolated = try IsolatedTestStorage(prefix: "voice-audio-lifecycle")
        var caught: Error?
        do {
            VoiceDirect.setEnabled(false, in: isolated.storage)
            try isolated.seedCodexCredential(
                accessToken: "fixture-codex-voice-access",
                account: nil,
                accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            )
            ModelKeys.setSelectedProvider(.chatgpt, in: isolated.storage)
            try await run(isolated.storage)
        } catch {
            caught = error
        }
        try isolated.tearDown()
        if let caught { throw caught }
    }

    func testExpiredStatsCallbackDoesNotChangePlaybackBaseline() async throws {
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        var expiredCallback: ((RemoteAudioStatsSample?) -> Void)?
        let expired = await link.remoteSpeechSample(generation: 0, timeout: .milliseconds(100)) {
            expiredCallback = $0
        }
        XCTAssertEqual(expired, .quiet)
        let late = try XCTUnwrap(expiredCallback)
        late(.from(inboundAudioValues: ["audioLevel": 0.08, "packetsReceived": UInt64(200)], timestampUS: 2))

        let next = await link.remoteSpeechSample(generation: 0, timeout: .seconds(1)) { receive in
            receive(.from(inboundAudioValues: ["audioLevel": 0.08, "packetsReceived": UInt64(10)], timestampUS: 1))
        }
        XCTAssertEqual(next, .active(freshMedia: true))
    }

    func testAlreadyCancelledStatsRequestDoesNotCollect() async {
        let link = VoiceLink(onEvent: { _ in }, onClosed: { _ in })
        let task = Task { @MainActor in
            await link.remoteSpeechSample(generation: 0, timeout: .seconds(1)) { _ in
                XCTFail("An already cancelled request must not collect WebRTC statistics")
            }
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .quiet)
    }

    func testStaleWebRTCAudioLevelWithoutMediaProgressStopsPlaybackInsteadOfStalling() async throws {
        // 1. Unit contract on RemoteAudioPlaybackTracker: active advancing packets stay fresh across 40s,
        // frozen post-tail audioLevel (including PLC-only concealed samples) turns stale, and late callbacks are ignored.
        var tracker = RemoteAudioPlaybackTracker(staleProgressGrace: 0.8)
        var t: TimeInterval = 100.0
        var packets: UInt64 = 10
        var samples: UInt64 = 9_600
        var energy = 0.1
        for step in 1...40 {
            packets += 50
            samples += 48_000
            energy += 0.25
            t += 1.0
            let sample = RemoteAudioStatsSample.from(
                inboundAudioValues: [
                    "audioLevel": 0.08,
                    "packetsReceived": packets,
                    "bytesReceived": packets * 120,
                    "totalSamplesReceived": samples,
                    "concealedSamples": UInt64(0),
                    "totalAudioEnergy": energy,
                ],
                timestampUS: t * 1_000_000
            )
            XCTAssertEqual(tracker.evaluate(sample, at: t), .active(freshMedia: true), "Advancing media at second \(step) must stay active")
        }

        // Remote stops sending packets after tail loss, leaving audioLevel stuck at 0.08 and only PLC concealedSamples growing.
        let frozenBeforeGrace = RemoteAudioStatsSample.from(
            inboundAudioValues: [
                "audioLevel": 0.08,
                "packetsReceived": packets,
                "bytesReceived": packets * 120,
                "totalSamplesReceived": samples + 960,
                "concealedSamples": UInt64(960),
                "totalAudioEnergy": energy,
            ],
            timestampUS: (t + 0.4) * 1_000_000
        )
        XCTAssertEqual(tracker.evaluate(frozenBeforeGrace, at: t + 0.4), .active(freshMedia: false),
                       "Brief pause within grace window must not cut off speech or refresh freshMedia")

        let frozenPastGrace = RemoteAudioStatsSample.from(
            inboundAudioValues: [
                "audioLevel": 0.08,
                "packetsReceived": packets,
                "bytesReceived": packets * 120,
                "totalSamplesReceived": samples + 1_920,
                "concealedSamples": UInt64(1_920),
                "totalAudioEnergy": energy,
            ],
            timestampUS: (t + 0.9) * 1_000_000
        )
        XCTAssertEqual(tracker.evaluate(frozenPastGrace, at: t + 0.9), .stale,
                       "Frozen audioLevel with no real media progress past grace must become .stale")

        // A late out-of-order statistics callback with an older timestamp must not revive active playback.
        let lateOldStats = RemoteAudioStatsSample.from(
            inboundAudioValues: [
                "audioLevel": 0.2,
                "packetsReceived": packets + 1,
                "bytesReceived": (packets + 1) * 120,
                "totalSamplesReceived": samples + 2_400,
                "concealedSamples": UInt64(0),
                "totalAudioEnergy": energy + 0.1,
            ],
            timestampUS: (t + 0.2) * 1_000_000
        )
        XCTAssertEqual(tracker.evaluate(lateOldStats, at: t + 1.0), .stale,
                       "Late out-of-order statistics callbacks must not revive stale playback")

        // 2. End-to-end VoiceModel contract: .stale exits .speaking and releases background session immediately.
        try await withIsolatedChatGPTStorage { storage in
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(codex: codex, storage: storage)
            defer { h.voice.stop(); h.enterForeground() }
            h.enterBackground()
            await h.connect()
            let link = try XCTUnwrap(h.links.last)

            codex.userSaid("Check status")
            await h.startRemoteSpeech()
            XCTAssertEqual(h.voice.phase, .speaking)

            link.remoteSpeechSampleOverride = .stale
            await h.time.advance(0.2)
            XCTAssertEqual(h.voice.phase, .listening, "Stale remote audio level must exit .speaking instead of staying stuck")
            XCTAssertTrue(h.voice.isOn, "Session remains open during unified background follow-up grace window")
            await h.assertEndsInBackground(after: 60)
        }
    }

    func testBackendCompletionForcesPlaybackEndEvenWhenRemoteLevelRepeats() async throws {
        // Case A: Pre-completion stuck playback level repeats indefinitely across backend turnCompleted(hasSpeech: true).
        try await withIsolatedChatGPTStorage { storage in
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(codex: codex, storage: storage)
            defer { h.voice.stop(); h.enterForeground() }
            h.enterBackground()
            await h.connect()
            let link = try XCTUnwrap(h.links.last)

            codex.userSaid("Open Settings")
            codex.notify("thread/realtime/itemAdded", ["item": ["type": "handoff_request"]])
            codex.notify("poki/backend/turnStarted", [:])
            await h.startRemoteSpeech()
            XCTAssertEqual(h.voice.phase, .speaking)

            // Active backend turn stays open for 35 seconds without premature cutoff.
            await h.time.advance(35)
            XCTAssertTrue(h.voice.isOn, "Running backend turn must not be interrupted before turnCompleted")

            // Backend finishes while the old remote audio level stays stuck high (simulating missing playback-end signal).
            codex.notify("poki/backend/turnCompleted", ["status": "completed", "hasSpeech": true])
            await h.time.advance(7)
            XCTAssertEqual(h.voice.phase, .listening, "Independent completion guard must force-end stuck pre-completion playback well before 95s")
            XCTAssertTrue(h.voice.isOn, "Background follow-up grace window remains open after forced playback end")
            link.remoteSpeechSampleOverride = .stale
            await h.assertEndsInBackground(after: 60)
        }

        // Case B: Backend completes with hasSpeech == false while playback level stays stuck high -> force stop in ~2s.
        try await withIsolatedChatGPTStorage { storage in
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(codex: codex, storage: storage)
            defer { h.voice.stop(); h.enterForeground() }
            h.enterBackground()
            await h.connect()
            let link = try XCTUnwrap(h.links.last)

            codex.notify("poki/backend/turnStarted", [:])
            await h.startRemoteSpeech()
            codex.notify("poki/backend/turnCompleted", ["status": "completed", "hasSpeech": false])
            await h.time.advance(2.5)
            XCTAssertEqual(h.voice.phase, .listening, "Completed turn with no final speech must force-clear stuck playback")
            XCTAssertTrue(h.voice.isOn, "Background follow-up grace window remains open after playback clears")
            link.remoteSpeechSampleOverride = .stale
            await h.assertEndsInBackground(after: 60)
        }

        // Case C: Non-Live Realtime response.done arrives without output_audio_buffer.stopped:
        // active fresh speech is never cut off early, and once audio stops/stalls the fallback exits .speaking cleanly.
        let isolated = try IsolatedTestStorage(prefix: "voice-realtime-missing-stop")
        defer { try? isolated.tearDown() }
        let h = VoiceHarness(storage: isolated.storage)
        defer { h.voice.stop(); h.enterForeground() }
        h.enterBackground()
        await h.talk()
        h.link.remoteSpeechSampleOverride = .active(freshMedia: true)
        h.link.playUserSpeech("Check battery")
        h.link.play(
            ["type": "response.created", "response": ["id": "r-missing-stop"]],
            ["type": "output_audio_buffer.started"],
            ["type": "response.done", "response": ["id": "r-missing-stop"]]
        )
        XCTAssertEqual(h.voice.phase, .speaking)
        await h.time.advance(20)
        XCTAssertTrue(h.voice.isOn, "Active fresh Realtime speech after response.done must not be cut off early")
        h.link.remoteSpeechSampleOverride = .stale
        await h.time.advance(2.5)
        XCTAssertEqual(h.voice.phase, .listening, "Missing output_audio_buffer.stopped after speech stops must force-exit .speaking instead of stalling")
        XCTAssertTrue(h.voice.isOn)
        await h.assertEndsInBackground(after: 60)
    }

    func testBackgroundLiveOpeningSpeechSurvivesUntilDelegationAndPlaybackFinish() async throws {
        let isolated = try IsolatedTestStorage(prefix: "live-opening-speech")
        defer { try? isolated.tearDown() }
        for sendsSpeechStart in [false, true] {
            let h = VoiceHarness(storage: isolated.storage)
            defer { h.voice.stop(immediately: true); h.enterForeground() }
            h.enterBackground()
            await h.liveTalk()
            await h.time.advance(2)
            if sendsSpeechStart {
                h.link.play(["type": "input_audio_buffer.speech_started", "item_id": "first"])
                XCTAssertEqual(h.voice.phase, .hearing)
                XCTAssertTrue(h.voice.isOn)
            }
            h.link.playLiveTranscript("Open", startMS: 0, endMS: 300, itemID: "first")
            XCTAssertEqual(h.voice.phase, .hearing)
            XCTAssertTrue(h.voice.isOn)
            h.link.playLiveTranscript(" Settings", startMS: 300, endMS: 900, itemID: "first")
            await h.time.advance(16)
            XCTAssertTrue(h.voice.isOn)
            XCTAssertEqual(h.microphone, [true])
            h.link.playDelegation("d1")
            await h.startRemoteSpeech()
            XCTAssertEqual(h.voice.phase, .speaking)
            await h.stopRemoteSpeech()
            XCTAssertEqual(h.voice.phase, .listening)
            XCTAssertTrue(h.voice.isOn, "Completed background Live turn must stay open for follow-up grace window")
            await h.assertEndsInBackground(after: 60, checkClosed: false)
        }
    }

    func testBackgroundLiveOpeningSpeechWithoutAReplyStillTimesOut() async throws {
        let isolated = try IsolatedTestStorage(prefix: "live-opening-timeout")
        defer { try? isolated.tearDown() }
        let h = VoiceHarness(storage: isolated.storage)
        defer { h.voice.stop(immediately: true); h.enterForeground() }
        h.enterBackground()
        await h.liveTalk()
        h.link.playLiveTranscript("Open Settings")
        await h.time.advance(29)
        XCTAssertTrue(h.voice.isOn)
        await h.time.advance(1)
        XCTAssertFalse(h.voice.isOn)
        XCTAssertEqual(h.microphone, [true, false])
    }

    func testBackgroundFollowUpGraceAndLiveCloseBehaveCleanly() async throws {
        let isolated = try IsolatedTestStorage(prefix: "voice-bg-followup")
        defer { try? isolated.tearDown() }

        // 1. Fresh background session preserves the unified 60s follow-up window, then closes on timeout if nobody speaks.
        let initial = VoiceHarness(storage: isolated.storage)
        defer { initial.voice.stop(); initial.enterForeground() }
        initial.enterBackground()
        await initial.talk()
        await initial.assertEndsInBackground(after: 60)
        initial.enterForeground()

        // 2. OpenAI Live stop() releases audio capture and microphone immediately (no 3s hold),
        // and external interruption during the 3s ack window closes the transport immediately.
        let center = NotificationCenter()
        let live = VoiceHarness(storage: isolated.storage, audioNotificationCenter: center)
        defer { live.voice.stop(); live.enterForeground() }
        await live.liveTalk()
        live.voice.stop()
        XCTAssertFalse(live.voice.isOn)
        XCTAssertTrue(live.link.releasedAudioCapture, "Live stop() must release audio capture immediately")
        XCTAssertEqual(live.microphone, [true, false], "Live stop() must release microphone hold immediately without waiting 3s")
        XCTAssertFalse(live.link.closed, "Data channel may remain briefly open for server session.closed")

        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        XCTAssertTrue(live.link.closed, "External audio interruption during Live close window must terminate the transport immediately")
    }

    func testExternalMediaInterruptionReleasesAudioSessionWithoutReclaimingAndLogsAnonymousRouteChange() async throws {
        let isolated = try IsolatedTestStorage(prefix: "voice-external-media")
        defer { try? isolated.tearDown() }
        let center = NotificationCenter()

        // 1. Built-in mic mute interruption does not kill an active voice session; persistent external media suspends
        // audio immediately and ends the idle session once persistence grace expires without reclaiming.
        var externalActive = false
        let h = VoiceHarness(
            storage: isolated.storage,
            audioNotificationCenter: center,
            isExternalAudioActive: { externalActive }
        )
        defer { h.voice.stop(); h.enterForeground() }
        await h.talk()
        let logCapture = VoiceLogCapture("external-media")

        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
                AVAudioSessionInterruptionReasonKey: AVAudioSession.InterruptionReason.builtInMicMuted.rawValue,
            ]
        )
        XCTAssertTrue(h.voice.isOn, "builtInMicMuted interruption alone must not tear down the active session")

        center.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        )
        let routeLogs = logCapture.lines().filter { $0.contains("audio route changed:") }
        XCTAssertFalse(routeLogs.isEmpty, "Route change must emit an anonymous diagnostic log")
        XCTAssertTrue(routeLogs.allSatisfy {
            $0.contains("reason=oldDeviceUnavailable") && $0.contains("cat=") && $0.contains("in=[") && $0.contains("out=[")
        })

        externalActive = true
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
                AVAudioSessionInterruptionReasonKey: AVAudioSession.InterruptionReason.default.rawValue,
            ]
        )
        XCTAssertTrue(h.link.suspendedAudioCapture, "External audio interruption must suspend capture immediately")
        XCTAssertEqual(h.microphone, [true, false], "External audio interruption must release microphone hold immediately")

        // Interruption end while external media is still active must not reclaim the session.
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
            ]
        )
        XCTAssertEqual(h.link.resumeAudioCaptureCount, 0, "Must not reclaim audio while external media is still playing")
        await h.time.advance(12)
        XCTAssertFalse(h.voice.isOn, "Persistent external audio must end the idle session cleanly after grace expires")
        XCTAssertTrue(h.link.closed)
        XCTAssertEqual(h.microphone, [true, false])

        // 2. Persistent secondary audio silence hint (.begin) also suspends immediately and closes after grace.
        let h2 = VoiceHarness(
            storage: isolated.storage,
            audioNotificationCenter: center,
            isExternalAudioActive: { externalActive }
        )
        defer { h2.voice.stop(); h2.enterForeground() }
        await h2.talk()
        center.post(
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            userInfo: [AVAudioSessionSilenceSecondaryAudioHintTypeKey: AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue]
        )
        XCTAssertTrue(h2.link.suspendedAudioCapture)
        XCTAssertEqual(h2.microphone, [true, false])
        await h2.time.advance(12)
        XCTAssertFalse(h2.voice.isOn, "Persistent silenceSecondaryAudioHint(.begin) must release the voice session for external media")
        XCTAssertTrue(h2.link.closed)
        XCTAssertEqual(h2.microphone, [true, false])

        // 3. OpeningVoiceAudio: inputMuteStateChange wakes liveInputWaiters immediately with .skippedMuted,
        // and interruptionBegan -> interruptionEnded(options: 0) does not reclaim VPIO or RTCAudioSession while buffering.
        let openingCenter = NotificationCenter()
        let sleepControl = ControllableSleep()
        defer { sleepControl.releaseAll() }
        var muted = false
        var openingExternalActive = false
        let lifecycleEvents = TestEventQueue<OpeningAudioRecoveryPolicy.RestartTrigger>()
        let opening = OpeningVoiceAudio(
            session: 1,
            playReadyChime: false,
            zeroInputRecoveryEnabled: true,
            notificationCenter: openingCenter,
            sleep: { try await sleepControl.sleep($0) },
            isInputMuted: { muted },
            isInBackground: { false },
            isExternalAudioActive: { openingExternalActive },
            renderAudioUnitInput: { _, _, _, _, _, frames, bufferList in
                if let data = bufferList.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) {
                    data.update(repeating: 0, count: Int(frames))
                }
                return noErr
            },
            onLifecycleHandled: { lifecycleEvents.push($0) }
        )
        try opening.startCapture()
        defer { _ = opening.stopCapture(session: 1) }

        let muteWait = opening.startLiveInputWait()
        let waitTask = Task { @MainActor in await opening.awaitLiveInputWait(muteWait, timeout: .seconds(60)) }
        let sleepEntered = await sleepControl.waitForSleepStarted(timeout: .seconds(5), description: "mute wait entry")
        XCTAssertTrue(sleepEntered)
        muted = true
        openingCenter.post(name: AVAudioApplication.inputMuteStateChangeNotification, object: nil)
        let muteOutcome = await awaitTask(waitTask, timeout: .seconds(5), description: "mute wakeup")
        XCTAssertEqual(muteOutcome, .skippedMuted, "inputMuteStateChangeNotification must wake blocked liveInputWaiters immediately")
        muted = false

        openingExternalActive = true
        openingCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        await waitForCondition(timeout: 3) { opening.activeAudioUnitGeneration == nil }
        XCTAssertNil(opening.activeAudioUnitGeneration, "Interruption began must stop VPIO immediately")
        XCTAssertFalse(RTCAudioSession.sharedInstance().isActive, "Interruption began must release RTCAudioSession")

        openingCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: UInt(0),
            ]
        )
        let handled = await lifecycleEvents.next(timeout: .seconds(5), description: "external interruption ended")
        XCTAssertEqual(handled, .interruptionEnded)
        XCTAssertNil(opening.activeAudioUnitGeneration, "Interruption ended without .shouldResume must not reclaim VPIO")
        XCTAssertFalse(RTCAudioSession.sharedInstance().isActive)

        // Media services reset and ensureRunning after yielding must also stay released even after external audio stops.
        openingExternalActive = false
        openingCenter.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        let resetHandled = await lifecycleEvents.next(timeout: .seconds(5), description: "media services reset while yielded")
        XCTAssertEqual(resetHandled, .mediaServicesReset)
        XCTAssertNil(opening.activeAudioUnitGeneration, "mediaServicesWereReset must not revive a yielded OpeningVoiceAudio")
        XCTAssertFalse(opening.ensureRunning(), "ensureRunning must return false while yielded to external media")
        XCTAssertFalse(RTCAudioSession.sharedInstance().isActive)

        // 4. SocketOpeningAudio also wakes blocked liveInputWaiters immediately on inputMuteStateChange.
        let socketCenter = NotificationCenter()
        let socketSleep = ControllableSleep()
        defer { socketSleep.releaseAll() }
        var socketMuted = false
        let socketAudio = SocketOpeningAudio(
            session: 2,
            zeroInputRecoveryEnabled: true,
            notificationCenter: socketCenter,
            sleep: { try await socketSleep.sleep($0) },
            isInputMuted: { socketMuted }
        )
        defer { _ = socketAudio.stopCapture(session: 2) }
        let socketWaitTask = Task { @MainActor in await socketAudio.waitForLiveInput(timeout: .seconds(60)) }
        let socketSleepEntered = await socketSleep.waitForSleepStarted(timeout: .seconds(5), description: "socket mute wait entry")
        XCTAssertTrue(socketSleepEntered)
        socketMuted = true
        socketCenter.post(name: AVAudioApplication.inputMuteStateChangeNotification, object: nil)
        let socketMuteOutcome = await awaitTask(socketWaitTask, timeout: .seconds(5), description: "socket mute wakeup")
        XCTAssertEqual(socketMuteOutcome, .skippedMuted, "SocketOpeningAudio must wake waiters immediately when muted")
    }

    func testVoiceSocketLinkInterruptionStopsTapWithoutReclaimAndPolicyBlocksBackgroundReclaim() async throws {
        // Pure policy boundary checks for background/external audio recovery denial.
        XCTAssertEqual(
            VoiceAudioInterruptionPolicy.onEnded(
                hasOptionsKey: true,
                shouldResume: false,
                interruptedByExternalAudio: true,
                otherAudioPlaying: false,
                secondaryAudioSilenced: false,
                inBackground: false,
                hasActiveBackgroundGrant: false
            ),
            .stayReleased(reason: "system did not request resume")
        )
        XCTAssertEqual(
            VoiceAudioInterruptionPolicy.onEnded(
                hasOptionsKey: true,
                shouldResume: true,
                interruptedByExternalAudio: true,
                otherAudioPlaying: false,
                secondaryAudioSilenced: false,
                inBackground: true,
                hasActiveBackgroundGrant: false
            ),
            .stayReleased(reason: "background without active recording grant")
        )
        XCTAssertEqual(
            VoiceAudioInterruptionPolicy.onEnded(
                hasOptionsKey: true,
                shouldResume: true,
                interruptedByExternalAudio: false,
                otherAudioPlaying: false,
                secondaryAudioSilenced: false,
                inBackground: false,
                hasActiveBackgroundGrant: false
            ),
            .allowRecovery
        )

        // Real VoiceSocketLink audio engine interruption stops tap and refuses reclaim when shouldResume is absent.
        let center = NotificationCenter()
        var externalActive = false
        let link = VoiceSocketLink(
            adapter: MinimalSocketAdapter(),
            notificationCenter: center,
            isInBackground: { false },
            isExternalAudioActive: { externalActive },
            playbackWatchdogGrace: 0.2,
            onEvent: { _ in },
            onClosed: { _ in }
        )
        defer { link.close() }
        let capture = try XCTUnwrap(try link.startSocketOpeningCapture(session: 1))
        defer { _ = capture.stopCapture(session: 1) }

        externalActive = true
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        XCTAssertFalse(link.tapInstalled, "Audio interruption began must remove VoiceSocketLink's microphone tap immediately")

        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: UInt(0),
            ]
        )
        XCTAssertTrue(link.yieldedToExternalMedia)
        XCTAssertFalse(link.audioStarted)
        XCTAssertFalse(link.tapInstalled, "Interruption ended without .shouldResume must not reinstall the microphone tap")
        XCTAssertFalse(link.ensureSocketOpeningCaptureRunning(capture), "ensureRunning must stay false after external interruption yield")
    }

    func testGeminiHandshakeSuspendYieldThenCompleteAndEnsureRunningNeverReviveMic() async throws {
        // Deterministic ordering: suspend inside VoiceSocketLink.connect() handshake -> yield microphone
        // to external media -> release handshake to succeed -> verify neither connect completion,
        // onEnsureRunning, mediaServicesWereReset, nor interruptionEnded revives recording.
        let center = NotificationCenter()
        let handshakeEntered = TestSignal()
        let releaseHandshake = TestSignal()
        var externalActive = false
        var sessionCreatedEvents = 0

        let adapter = MinimalSocketAdapter(onHandshake: {
            handshakeEntered.signal()
            _ = await releaseHandshake.wait(timeout: .seconds(5), description: "release suspended Gemini handshake")
        })
        let link = VoiceSocketLink(
            adapter: adapter,
            notificationCenter: center,
            isInBackground: { true },
            isExternalAudioActive: { externalActive },
            playbackWatchdogGrace: 0.2,
            onEvent: { event in
                if event["type"] as? String == "session.created" { sessionCreatedEvents += 1 }
            },
            onClosed: { _ in }
        )
        defer { releaseHandshake.signal(); link.close() }

        let capture = try XCTUnwrap(try link.startSocketOpeningCapture(session: 1))
        defer { _ = capture.stopCapture(session: 1) }
        XCTAssertTrue(link.audioStarted)

        let connectTask = Task { @MainActor () -> String in
            do {
                try await link.connect(secret: "fixture-secret", base: nil, microphone: true, direct: false)
                return "connected"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "other:\(error)"
            }
        }

        let suspended = await handshakeEntered.wait(timeout: .seconds(5), description: "Gemini handshake suspended")
        XCTAssertTrue(suspended)

        // External media takes over while the WebSocket handshake is still in flight.
        externalActive = true
        center.post(
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            userInfo: [AVAudioSessionSilenceSecondaryAudioHintTypeKey: AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue]
        )
        XCTAssertTrue(link.yieldedToExternalMedia, "External media hint must mark the link yielded")
        XCTAssertFalse(link.audioStarted, "External media hint must stop audio capture immediately")
        XCTAssertFalse(link.tapInstalled, "External media hint must remove the microphone tap immediately")

        // Now let the in-flight handshake succeed.
        releaseHandshake.signal()
        let connectOutcome = await awaitTask(connectTask, timeout: .seconds(5), description: "suspended connect completion")
        XCTAssertEqual(connectOutcome, "cancelled", "Handshake completing after external media yield must abort without reviving recording")
        XCTAssertEqual(sessionCreatedEvents, 0, "Yielded handshake completion must not emit session.created")
        XCTAssertFalse(link.audioStarted, "Handshake completion must not reactivate audio after yield")
        XCTAssertFalse(link.tapInstalled, "Handshake completion must not reinstall the microphone tap")

        // TalkActivity's post-connect ensureRunning check and later system resets must not revive recording either.
        externalActive = false
        XCTAssertFalse(link.ensureSocketOpeningCaptureRunning(capture), "onEnsureRunning must not revive a yielded socket capture")
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: UInt(0),
            ]
        )
        XCTAssertFalse(link.audioStarted)
        XCTAssertFalse(link.tapInstalled)
        XCTAssertTrue(link.yieldedToExternalMedia)
    }

    func testSwitchToFastVoiceReleasesStandardCaptureBeforeNextStart() async throws {
        let isolated = try IsolatedTestStorage(prefix: "voice-mode-switch")
        defer { try? isolated.tearDown() }
        let h = VoiceHarness(storage: isolated.storage)
        defer { h.voice.stop() }
        await h.liveTalk()
        h.voice.selectMode(fast: false)
        XCTAssertTrue(h.voice.isOn)
        XCTAssertEqual(h.microphone, [true])
        h.voice.selectMode(fast: true)
        XCTAssertTrue(h.voice.fastVoiceEnabled)
        XCTAssertFalse(h.voice.isOn)
        XCTAssertTrue(h.link.releasedAudioCapture)
        XCTAssertEqual(h.microphone, [true, false])
    }

    func testSwitchToFastVoiceReleasesMicAndLetsGeminiTaskFinish() async throws {
        try await checkGeminiTaskAudioYield(switchMode: true)
    }

    func testExternalMediaDuringRunningGeminiTaskYieldsMicWithoutCancellingTaskAndStopZeroArgRefWorks() async throws {
        try await checkGeminiTaskAudioYield(switchMode: false)
    }

    private func checkGeminiTaskAudioYield(switchMode: Bool) async throws {
        let isolated = try IsolatedTestStorage(prefix: "voice-gemini-external-yield")
        defer { try? isolated.tearDown() }
        try ModelKeys.save("test-gemini-placeholder", for: .gemini, storage: isolated.storage)
        VoiceDirect.set(.gemini, on: true, explicit: true, storage: isolated.storage)

        let center = NotificationCenter()
        let time = FakeTime()
        let executor = ControllableVoiceTaskExecutor()
        var mic: [Bool] = []
        var activeLink: FakeConnection?
        var externalAudioActive = false

        let voice = VoiceModel(
            clearTap: { _, _, _ in .clear },
            phoneTool: { _, _, _ in ("ok", false, nil) },
            holdMicrophone: { mic.append($0) },
            readyCue: {},
            connection: { onEvent, onClosed in
                let link = FakeConnection()
                link.onEvent = onEvent
                link.onClosed = onClosed
                activeLink = link
                return link
            },
            time: time.clock,
            recentAppAudio: { nil },
            localExecutor: executor,
            storage: isolated.storage,
            audioNotificationCenter: center,
            isExternalAudioActive: { externalAudioActive }
        )
        defer {
            executor.release.signal()
            voice.stop()
        }

        await voice.start(microphone: true)
        let link = try XCTUnwrap(activeLink)
        link.play(["type": "session.created"])
        XCTAssertEqual(mic, [true])

        link.playToolCall("call-gemini-media", VoiceDirect.delegatePhoneTask, arguments: #"{"goal":"Open Notes"}"#, responseID: "r1")
        let startedTask = await executor.entered.wait(timeout: .seconds(5), description: "Gemini local delegation started")
        XCTAssertTrue(startedTask)
        XCTAssertEqual(voice.calls.first?.state, .running)
        XCTAssertFalse(link.releasedAudioCapture)

        if switchMode {
            voice.selectMode(fast: true)
            XCTAssertTrue(link.releasedAudioCapture, "Switching mode must permanently release capture while preserving a running task")
        } else {
            // Persistent external media interrupts while the Gemini task is actively executing.
            externalAudioActive = true
            center.post(
                name: AVAudioSession.interruptionNotification,
                object: nil,
                userInfo: [
                    AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
                    AVAudioSessionInterruptionReasonKey: AVAudioSession.InterruptionReason.default.rawValue,
                ]
            )
            // A follow-up secondary-audio hint after mic is already suspended must also not disturb the running task.
            center.post(
                name: AVAudioSession.silenceSecondaryAudioHintNotification,
                object: nil,
                userInfo: [AVAudioSessionSilenceSecondaryAudioHintTypeKey: AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue]
            )
            XCTAssertTrue(link.suspendedAudioCapture, "External media interruption must suspend capture immediately while preserving a running task")
        }

        XCTAssertEqual(link.remoteVolume, 0, "Yielding audio must mute remote voice playback immediately")
        XCTAssertEqual(mic, [true, false], "Yielding audio must release microphone hold immediately")
        XCTAssertEqual(executor.cancelCount, 0, "Yielding audio must not cancel an actively running Gemini task")
        XCTAssertEqual(executor.resetCount, 0, "Yielding audio must not reset the local executor while a task is running")
        XCTAssertEqual(voice.calls.first?.state, .running, "Running Gemini task must stay .running instead of being marked .failed")
        XCTAssertEqual(voice.phase, .thinking)
        XCTAssertFalse(link.closed, "Session stays open silently until the preserved task finishes")

        // Let the preserved Gemini task finish cleanly while external media remains active (or after mode switch).
        executor.release.signal()
        await waitForCondition(timeout: 5) { voice.calls.first?.state == .done && !voice.isOn }
        XCTAssertEqual(voice.calls.first?.state, .done, "Preserved Gemini task must complete as .done after audio yield")
        XCTAssertEqual(voice.calls.first?.output, "Opened Notes")
        XCTAssertFalse(voice.isOn, "Yielded session must close cleanly once its running task finishes")
        XCTAssertTrue(link.closed)
        XCTAssertEqual(mic, [true, false], "Microphone must never be reclaimed after task completion")
        XCTAssertFalse(link.sent.contains { $0["type"] as? String == "response.create" },
                       "Finishing the task must not resume playback")

        guard !switchMode else { return }

        // 2. Non-audio / already-released state ignores external audio notifications cleanly.
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        XCTAssertEqual(mic, [true, false])
        XCTAssertEqual(voice.calls.first?.state, .done)

        // 3. Zero-argument `voice.stop` function reference remains compatible with `TalkBar(end: voice.stop)`.
        let stopStorage = try IsolatedTestStorage(prefix: "voice-stop-ref")
        defer { try? stopStorage.tearDown() }
        let stopHarness = VoiceHarness(storage: stopStorage.storage)
        await stopHarness.talk()
        let endTalk: @MainActor () -> Void = stopHarness.voice.stop
        endTalk()
        XCTAssertFalse(stopHarness.voice.isOn, "Zero-argument voice.stop reference must end an active talk cleanly")
        XCTAssertTrue(stopHarness.link.closed)
        XCTAssertEqual(stopHarness.microphone, [true, false])
    }

    func testMissingAudioStatsDoNotMakeFrozenCountersFresh() {
        var tracker = RemoteAudioPlaybackTracker()
        func sample(packets: UInt64, timestamp: Double) -> RemoteAudioStatsSample {
            .from(inboundAudioValues: ["audioLevel": 0.08, "packetsReceived": packets], timestampUS: timestamp)
        }

        XCTAssertEqual(tracker.evaluate(sample(packets: 10, timestamp: 1_000_000), at: 1), .active(freshMedia: true))
        XCTAssertEqual(tracker.evaluate(nil, at: 1.4), .quiet)
        XCTAssertEqual(tracker.evaluate(sample(packets: 10, timestamp: 2_000_000), at: 2), .stale)
        XCTAssertEqual(tracker.evaluate(sample(packets: 11, timestamp: 3_000_000), at: 3), .active(freshMedia: true))
    }

    func testBackgroundVoicePreservesUnifiedFollowUpGraceAcrossTurnsAppSwitchesAndNoise() async throws {
        // Pure state-machine checks for VoiceBackgroundIdlePolicy.
        XCTAssertEqual(VoiceBackgroundIdlePolicy.evaluate(.foreground), .keepOpen)
        XCTAssertEqual(VoiceBackgroundIdlePolicy.evaluate(.active), .keepOpen)
        XCTAssertEqual(
            VoiceBackgroundIdlePolicy.evaluate(.idle(openingProtectionDuration: .zero)),
            .closeAfter(delay: .seconds(60), reason: "nobody spoke in the background while idle")
        )
        XCTAssertEqual(
            VoiceBackgroundIdlePolicy.evaluate(.idle(openingProtectionDuration: .milliseconds(3220))),
            .closeAfter(delay: .milliseconds(63220), reason: "nobody spoke in the background while idle")
        )
        XCTAssertEqual(
            VoiceBackgroundIdlePolicy.evaluate(.audioPermanentlyYielded),
            .closeImmediately(reason: "running task completed after yielding audio")
        )

        // 1. Background-started Codex session (no foreground open_app/do) keeps 60s follow-up window after Turn 1 playback,
        // survives noise/backchannel/empty transcripts, continues into Turn 2, and closes gracefully after 60s true idle.
        try await withIsolatedChatGPTStorage { storage in
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(codex: codex, storage: storage)
            defer { h.voice.stop(); h.enterForeground() }
            h.enterBackground()
            await h.connect()

            codex.userSaid("What is on my screen?")
            await h.startRemoteSpeech()
            await h.stopRemoteSpeech()
            XCTAssertTrue(h.voice.isOn, "Background voice must not disconnect at 0ms when Turn 1 playback stops")
            XCTAssertEqual(h.voice.phase, .listening)
            XCTAssertEqual(h.microphone, [true])

            // Noise, backchannel, and empty transcript in the background must not close the session immediately.
            codex.notify("thread/realtime/transcript/delta", ["role": "user", "text": "[noise]"])
            codex.notify("thread/realtime/transcript/done", ["role": "user", "text": "[noise]"])
            XCTAssertTrue(h.voice.isOn, "Background noise transcript must not immediately disconnect")
            codex.notify("thread/realtime/transcript/delta", ["role": "user", "text": ""])
            codex.notify("thread/realtime/transcript/done", ["role": "user", "text": ""])
            XCTAssertTrue(h.voice.isOn, "Empty background transcript must not immediately disconnect")
            codex.notify("thread/realtime/transcript/done", ["role": "user", "text": "uh-huh"])
            XCTAssertTrue(h.voice.isOn, "Background backchannel must not immediately disconnect")

            // Follow-up Turn 2 at 45s into the grace window keeps the same session alive.
            await h.time.advance(45)
            XCTAssertTrue(h.voice.isOn)
            codex.userSaid("Scroll down")
            await h.startRemoteSpeech()
            await h.stopRemoteSpeech()
            XCTAssertTrue(h.voice.isOn)

            // Once truly idle for 60s, the session closes gracefully and releases the microphone.
            await h.assertEndsInBackground(after: 60)
        }
    }

    func testOpeningAudioDrainBeforeRemoteConfirmationSurvivesImmediateBackgroundSwitch() async throws {
        // 1. OpeningVoiceAudio keeps unconfirmedOpeningDuration intact even after queued frames drain in the first callback.
        let probe = OpeningAudioProbe()
        let audio = OpeningVoiceAudio(session: 1, playReadyChime: false, zeroInputRecoveryEnabled: false)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true))
        let openingFrames = 154_560 // 3.22s at 48 kHz
        let openingPCM = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(openingFrames)))
        openingPCM.frameLength = AVAudioFrameCount(openingFrames)
        let samples = try XCTUnwrap(openingPCM.int16ChannelData?[0])
        for index in 0..<openingFrames { samples[index] = 1_200 }
        audio.input(openingPCM, at: AVAudioTime(sampleTime: 0, atRate: 48_000))
        XCTAssertEqual(audio.bufferedFrameCount, openingFrames)
        XCTAssertGreaterThan(audio.unconfirmedOpeningDuration, .seconds(3.2))

        _ = audio.initialize(with: probe)
        _ = audio.initializeRecording()
        _ = audio.startRecording()
        XCTAssertTrue(audio.allowSending(session: 1))

        // First callback after allowSending drains `queued` into WebRTC immediately.
        let liveChunk = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        liveChunk.frameLength = 480
        liveChunk.int16ChannelData?[0].initialize(repeating: 100, count: 480)
        audio.input(liveChunk, at: AVAudioTime(sampleTime: AVAudioFramePosition(openingFrames), atRate: 48_000))
        XCTAssertEqual(audio.bufferedDuration, .zero, "Queued buffer drains on the first callback")
        XCTAssertGreaterThan(
            audio.unconfirmedOpeningDuration,
            .seconds(3.2),
            "Unconfirmed opening duration must stay protected after queued frames drain until the server confirms"
        )

        audio.markRemoteReplied(session: 1)
        XCTAssertEqual(audio.unconfirmedOpeningDuration, .zero)
        _ = audio.stopCapture(session: 1)

        // 2. SocketOpeningAudio maintains the same invariant across chunk drain until server confirmation.
        let socketOpening = SocketOpeningAudio(session: 2, zeroInputRecoveryEnabled: false)
        socketOpening.appendSamples([Int16](repeating: 900, count: 16_000)) // 1.0s at 16 kHz
        XCTAssertTrue(socketOpening.allowSending(session: 2))
        while socketOpening.dequeueChunk() != nil {}
        XCTAssertEqual(socketOpening.bufferedDuration, .zero)
        XCTAssertEqual(socketOpening.unconfirmedOpeningDuration, .seconds(1))
        socketOpening.markRemoteReplied(session: 2)
        XCTAssertEqual(socketOpening.unconfirmedOpeningDuration, .zero)
        _ = socketOpening.stopCapture(session: 2)

        // 3. End-to-end VoiceModel: start in foreground with opening capture, drain queued audio on connect,
        // background 108ms later before server transcript arrives -> must stay open and deliver Turn 1.
        try await withIsolatedChatGPTStorage { storage in
            let openingProbe = OpeningAudioProbe()
            let codex = FakeSubscriptionVoice()
            let connectEntered = TestSignal()
            let allowConnect = TestSignal()
            codex.onPrepare = {
                connectEntered.signal()
                _ = await allowConnect.wait(timeout: .seconds(5), description: "allow codex connect after buffering")
            }
            let h = VoiceHarness(openingAudio: openingProbe, codex: codex, storage: storage)
            defer { allowConnect.signal(); h.voice.stop(); h.enterForeground() }

            let startTask = Task { @MainActor in
                await h.voice.start(microphone: true, captureOpening: true)
            }
            let entered = await connectEntered.wait(timeout: .seconds(5), description: "codex start entered while buffering")
            XCTAssertTrue(entered)
            let capturedAudio = try XCTUnwrap(openingProbe.audio)
            capturedAudio.input(openingPCM, at: AVAudioTime(sampleTime: 0, atRate: 48_000))
            XCTAssertEqual(capturedAudio.bufferedFrameCount, openingFrames)
            allowConnect.signal()
            _ = await startTask.value
            XCTAssertTrue(h.voice.isOn)

            // Drain queued opening audio into WebRTC (bufferedDuration becomes zero while server hasn't confirmed).
            capturedAudio.input(liveChunk, at: AVAudioTime(sampleTime: AVAudioFramePosition(openingFrames), atRate: 48_000))
            XCTAssertEqual(capturedAudio.bufferedDuration, .zero)
            XCTAssertGreaterThan(capturedAudio.unconfirmedOpeningDuration, .seconds(3.2))

            // Switch to background 108ms after connect handoff: must NOT drop opening audio or close.
            await h.time.advance(0.108)
            h.enterBackground()
            XCTAssertTrue(h.voice.isOn, "Backgrounding 108ms after opening audio drain must never drop the utterance or close")
            XCTAssertFalse(h.link.closed)
            XCTAssertEqual(h.microphone, [true])

            // Server processes opening audio 2s later and completes Turn 1 cleanly.
            await h.time.advance(2)
            XCTAssertTrue(h.voice.isOn)
            codex.userSaid("Check messages")
            await h.startRemoteSpeech()
            await h.stopRemoteSpeech()
            XCTAssertTrue(h.voice.isOn)
            await h.assertEndsInBackground(after: 60)
        }
    }

    func testTransientAudioInterruptionRecoversStandardVoiceDuringRunningTaskAndStandby() async throws {
        // Pure policy check: an active voice session recovers when external audio stops, even without .shouldResume
        // and even in the background, while active external media still blocks reclaim.
        XCTAssertEqual(
            VoiceAudioInterruptionPolicy.onEnded(
                hasOptionsKey: true,
                shouldResume: false,
                interruptedByExternalAudio: true,
                otherAudioPlaying: false,
                secondaryAudioSilenced: false,
                inBackground: true,
                hasActiveBackgroundGrant: false,
                hasActiveVoiceSession: true
            ),
            .allowRecovery
        )
        XCTAssertEqual(
            VoiceAudioInterruptionPolicy.onEnded(
                hasOptionsKey: true,
                shouldResume: true,
                interruptedByExternalAudio: true,
                otherAudioPlaying: true,
                secondaryAudioSilenced: false,
                inBackground: true,
                hasActiveBackgroundGrant: false,
                hasActiveVoiceSession: true
            ),
            .stayReleased(reason: "external audio is active")
        )

        // 1. Background Codex task hit by transient interruption (.began -> .ended without .shouldResume):
        // recovers audio immediately without killing the session when the task completes.
        try await withIsolatedChatGPTStorage { storage in
            let center = NotificationCenter()
            var externalAudio = false
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(
                codex: codex,
                storage: storage,
                audioNotificationCenter: center,
                isExternalAudioActive: { externalAudio }
            )
            defer { h.voice.stop(); h.enterForeground() }
            await h.connect()
            h.enterBackground()
            let link = try XCTUnwrap(h.links.last)

            codex.userSaid("Check Moments")
            codex.notify("poki/backend/turnStarted", [:])

            externalAudio = true
            center.post(
                name: AVAudioSession.interruptionNotification,
                object: nil,
                userInfo: [
                    AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
                    AVAudioSessionInterruptionReasonKey: AVAudioSession.InterruptionReason.default.rawValue,
                ]
            )
            XCTAssertTrue(link.suspendedAudioCapture)
            XCTAssertFalse(link.releasedAudioCapture)
            XCTAssertEqual(h.microphone, [true, false])
            XCTAssertTrue(h.voice.isOn)

            // Transient sound finishes and iOS posts .ended with options=0 (no .shouldResume).
            externalAudio = false
            center.post(
                name: AVAudioSession.interruptionNotification,
                object: nil,
                userInfo: [
                    AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                    AVAudioSessionInterruptionOptionKey: UInt(0),
                ]
            )
            XCTAssertFalse(link.suspendedAudioCapture)
            XCTAssertEqual(link.resumeAudioCaptureCount, 1)
            XCTAssertEqual(link.remoteVolume, 1)
            XCTAssertEqual(h.microphone, [true, false, true])

            codex.notify("poki/backend/turnCompleted", ["status": "completed", "hasSpeech": false])
            XCTAssertTrue(h.voice.isOn, "Recovered session must remain open after task completes instead of closing 1ms later")
            XCTAssertFalse(link.closed)
        }

        // 2. Background Codex task hit by transient interruption where .ended never arrives,
        // but external audio has stopped before task completion -> recovers automatically on task completion.
        try await withIsolatedChatGPTStorage { storage in
            let center = NotificationCenter()
            var externalAudio = false
            let codex = FakeSubscriptionVoice()
            let h = VoiceHarness(
                codex: codex,
                storage: storage,
                audioNotificationCenter: center,
                isExternalAudioActive: { externalAudio }
            )
            defer { h.voice.stop(); h.enterForeground() }
            await h.connect()
            h.enterBackground()
            let link = try XCTUnwrap(h.links.last)

            codex.userSaid("Open chat")
            codex.notify("poki/backend/turnStarted", [:])

            externalAudio = true
            center.post(
                name: AVAudioSession.interruptionNotification,
                object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
            )
            XCTAssertTrue(link.suspendedAudioCapture)
            XCTAssertEqual(h.microphone, [true, false])

            // Brief sound ends quietly without delivering .ended; task finishes 18s later.
            externalAudio = false
            await h.time.advance(18)
            codex.notify("poki/backend/turnCompleted", ["status": "completed", "hasSpeech": false])
            XCTAssertTrue(h.voice.isOn, "Task completion after transient interruption clears must recover audio instead of disconnecting")
            XCTAssertEqual(link.resumeAudioCaptureCount, 1)
            XCTAssertEqual(h.microphone, [true, false, true])
            await h.time.advance(59)
            XCTAssertTrue(h.voice.isOn)
            await h.time.advance(1)
            XCTAssertFalse(h.voice.isOn)
        }

        // 3. Idle standby Standard Voice recovers seamlessly from a transient interruption (.began -> .ended).
        let isolated = try IsolatedTestStorage(prefix: "voice-standby-transient-recovery")
        defer { try? isolated.tearDown() }
        let center = NotificationCenter()
        var externalAudio = false
        let h = VoiceHarness(
            storage: isolated.storage,
            audioNotificationCenter: center,
            isExternalAudioActive: { externalAudio }
        )
        defer { h.voice.stop(); h.enterForeground() }
        await h.talk()
        h.enterBackground()

        externalAudio = true
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        XCTAssertTrue(h.voice.isOn)
        XCTAssertTrue(h.link.suspendedAudioCapture)
        XCTAssertEqual(h.microphone, [true, false])

        await h.time.advance(2)
        externalAudio = false
        center.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
            ]
        )
        XCTAssertTrue(h.voice.isOn)
        XCTAssertFalse(h.link.suspendedAudioCapture)
        XCTAssertEqual(h.link.resumeAudioCaptureCount, 1)
        XCTAssertEqual(h.microphone, [true, false, true])
    }

    func testBackgroundOpenAILiveSecondTurnAndForegroundToBackgroundSpeechStayProtected() async throws {
        let isolated = try IsolatedTestStorage(prefix: "live-subsequent-turn-bg")
        defer { try? isolated.tearDown() }

        // 1. Start OpenAI Live in foreground, switch to background, then speak Turn 1 and Turn 2.
        let h = VoiceHarness(storage: isolated.storage)
        defer { h.voice.stop(immediately: true); h.enterForeground() }
        await h.liveTalk()
        h.enterBackground()
        XCTAssertTrue(h.voice.isOn, "Backgrounding an OpenAI Live session must enter follow-up grace instead of closing at 0ms")

        // Turn 1 after moving from foreground to background (with speech_started + delta).
        h.link.play(["type": "input_audio_buffer.speech_started", "item_id": "turn-1"])
        XCTAssertEqual(h.voice.phase, .hearing)
        XCTAssertTrue(h.voice.isOn)
        h.link.playLiveTranscript("Open", startMS: 0, endMS: 300, itemID: "turn-1")
        h.link.playLiveTranscript(" Notes", startMS: 300, endMS: 700, itemID: "turn-1")
        XCTAssertEqual(h.voice.phase, .hearing)
        h.link.playDelegation("d1")
        await h.startRemoteSpeech()
        XCTAssertEqual(h.voice.phase, .speaking)
        await h.stopRemoteSpeech()
        XCTAssertEqual(h.voice.phase, .listening)
        XCTAssertTrue(h.voice.isOn)

        // Turn 2 in background (delta only, without speech_started): must enter .hearing and stay protected.
        await h.time.advance(10)
        h.link.playLiveTranscript("Create a note", startMS: 1200, endMS: 2000, itemID: "turn-2")
        XCTAssertEqual(h.voice.phase, .hearing, "Second-turn OpenAI Live speech in background must enter protected .hearing state")
        XCTAssertTrue(h.voice.isOn)
        await h.time.advance(16)
        XCTAssertTrue(h.voice.isOn)
        h.link.playDelegation("d2")
        await h.startRemoteSpeech()
        XCTAssertEqual(h.voice.phase, .speaking)
        await h.stopRemoteSpeech()
        XCTAssertEqual(h.voice.phase, .listening)
        XCTAssertTrue(h.voice.isOn)

        // Turn 3 noise in background exits .hearing cleanly without stalling and preserves follow-up window.
        h.link.play(["type": "input_audio_buffer.speech_started", "item_id": "turn-3-noise"])
        XCTAssertEqual(h.voice.phase, .hearing)
        h.link.playLiveTranscript("[noise]", startMS: 3000, endMS: 3200, itemID: "turn-3-noise")
        XCTAssertEqual(h.voice.phase, .listening, "Noise transcript must exit .hearing cleanly")
        XCTAssertTrue(h.voice.isOn)
        await h.time.advance(35)
        XCTAssertTrue(h.voice.isOn, "Noise turn must not trigger a 30s server stall error")
        XCTAssertFalse(h.voice.lines.contains { $0.text.contains("The server did not answer") })
        await h.time.advance(25)
        XCTAssertFalse(h.voice.isOn, "Idle background Live session must still close cleanly after 60s")
        XCTAssertEqual(h.microphone, [true, false])
    }
}
