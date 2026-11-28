import AVFoundation
import Foundation
import WebRTC

struct VoiceCaptureSnapshot: Sendable {
    let inputChannels: Int
    let capturedSeconds: Double?
    let sentPackets: UInt64?

    var isUnavailable: Bool {
        inputChannels == 0 || (capturedSeconds == 0 && sentPackets == 0)
    }

    func isUnavailable(since previous: VoiceCaptureSnapshot?) -> Bool {
        if isUnavailable { return true }
        guard let capturedSeconds, let prior = previous?.capturedSeconds else { return false }
        return capturedSeconds <= prior
    }

    var summary: String {
        let captured = capturedSeconds.map { String($0) } ?? "unknown"
        let packets = sentPackets.map { String($0) } ?? "unknown"
        return "input channels \(inputChannels), captured \(captured) s, sent \(packets) packets"
    }

    @MainActor
    static func read(from peer: RTCPeerConnection) async -> VoiceCaptureSnapshot {
        let channels = AVAudioSession.sharedInstance().inputNumberOfChannels
        return await withCheckedContinuation { done in
            peer.statistics { report in
                var captured: Double?
                var packets: UInt64?
                for stat in report.statistics.values where (stat.values["kind"] as? String) == "audio" {
                    if stat.type == "media-source", let value = stat.values["totalSamplesDuration"] as? NSNumber {
                        captured = (captured ?? 0) + value.doubleValue
                    }
                    if stat.type == "outbound-rtp", let value = stat.values["packetsSent"] as? NSNumber {
                        packets = (packets ?? 0) + value.uint64Value
                    }
                }
                done.resume(returning: VoiceCaptureSnapshot(
                    inputChannels: channels, capturedSeconds: captured, sentPackets: packets
                ))
            }
        }
    }
}
