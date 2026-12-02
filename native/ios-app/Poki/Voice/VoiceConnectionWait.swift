import Foundation
import WebRTC

@MainActor
struct VoiceConnectionWait {
    let time: VoiceClock

    init(time: VoiceClock = VoiceClock()) {
        self.time = time
    }

    func untilDataChannelOpens(
        state: () -> (channel: RTCDataChannelState, peer: RTCPeerConnectionState, ice: String)
    ) async throws {
        let deadline = time.now().addingTimeInterval(30)
        while true {
            try Task.checkCancellation()
            let current = state()
            if current.channel == .open { return }
            if current.peer == .failed { throw VoiceError.noPath(current.ice) }
            if time.now() > deadline { throw VoiceError.dataChannelTimeout(current.ice) }
            await time.sleep(.milliseconds(20))
        }
    }
}

/// Owns both pending handshakes. Selection transfers the open peer to the voice session.
@MainActor
final class VoiceConnectionRace {
    private var peers: [Bool: VoiceConnection]
    private var attempts: [Bool: Task<Void, Never>] = [:]
    private var failures: [Bool: Error] = [:]
    private var winner: Bool?
    private var cancelled = false

    init(first: VoiceConnection) {
        peers = [false: first]
        first.setRemoteVolume(0)
    }

    func addDirect(_ peer: VoiceConnection) {
        peer.setRemoteVolume(0)
        peers[true] = peer
    }

    func select(direct: Bool) throws {
        try Task.checkCancellation()
        guard !cancelled, winner == nil, peers.removeValue(forKey: direct) != nil else {
            throw CancellationError()
        }
        winner = direct
        attempts[!direct]?.cancel()
        peers.removeValue(forKey: !direct)?.close()
    }

    func cancel() {
        cancelled = true
        for task in attempts.values { task.cancel() }
        for peer in peers.values { peer.close() }
        peers.removeAll()
    }

    func run(time: VoiceClock, connect: @escaping @MainActor (Bool) async throws -> Void) async throws {
        let (gate, startDirect) = AsyncStream<Void>.makeStream()
        let deadline = time.now().addingTimeInterval(0.25)
        let timer = Task {
            await time.sleep(.seconds(max(0, deadline.timeIntervalSince(time.now()))))
            guard !Task.isCancelled, self.peers[false]?.isDataChannelOpen != true else { return }
            startDirect.yield(())
        }
        defer {
            timer.cancel()
            startDirect.finish()
            attempts.removeAll()
        }

        func attempt(direct: Bool) async {
            do {
                try Task.checkCancellation()
                try await connect(direct)
            } catch {
                guard !cancelled, !Task.isCancelled else { return }
                failures[direct] = error
                peers.removeValue(forKey: direct)?.close()
                if !direct, winner == nil {
                    switch error {
                    case VoiceError.noPath, VoiceError.dataChannelTimeout:
                        startDirect.yield(())
                    default:
                        // A rejected ticket or a microphone error isn't a network route failure.
                        if peers[true] == nil { attempts[true]?.cancel() }
                    }
                }
            }
        }

        let primary = Task { await attempt(direct: false) }
        let backup = Task {
            for await _ in gate {
                // The default channel can open after the timer fires but before this task runs.
                if self.peers[false]?.isDataChannelOpen == true { continue }
                await attempt(direct: true)
                break
            }
        }
        attempts = [false: primary, true: backup]
        await withTaskCancellationHandler {
            await primary.value
            await backup.value
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        if let winner {
            if let error = failures[winner] { throw error }
        } else {
            throw failures[true] ?? failures[false] ?? CancellationError()
        }
    }
}
