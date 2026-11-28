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
            let current = state()
            if current.channel == .open { return }
            if current.peer == .failed { throw VoiceError.noPath(current.ice) }
            if time.now() > deadline { throw VoiceError.dataChannelTimeout(current.ice) }
            await time.sleep(.milliseconds(20))
            try Task.checkCancellation()
        }
    }
}
