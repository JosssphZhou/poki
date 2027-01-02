import XCTest
import WebRTC
@testable import Poki

@MainActor
final class LiveVideoTests: XCTestCase {
    func testCameraIsNotSharedDuringPermissionAndBackgroundCancelsStartup() async throws {
        let video = LiveVideo()
        let factory = RTCPeerConnectionFactory()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let peer = try XCTUnwrap(factory.peerConnection(with: config, constraints: constraints, delegate: nil))
        defer { video.close(); peer.close() }
        video.prepare(peer: peer, factory: factory)
        video.negotiated("m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=recvonly\r\n")
        XCTAssertTrue(video.available)
        await video.start(.camera) {
            XCTAssertTrue(video.startingCamera)
            XCTAssertNil(video.sharing)
            video.enterBackground()
            return true
        }
        XCTAssertFalse(video.startingCamera)
        XCTAssertNil(video.sharing)
        XCTAssertFalse(video.cameraFailed)
        await video.start(.camera) { false }
        XCTAssertTrue(video.cameraFailed)
        XCTAssertNil(video.sharing)
        XCTAssertFalse(video.startingCamera)
        await video.start(.screen)
        video.enterBackground()
        XCTAssertEqual(video.sharing, .screen)
        video.close()
        XCTAssertNil(video.sharing)
    }

    func testOnlyAcceptedInboundH264VideoEnablesSharing() {
        let audio = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendrecv\r\n"
        let video = "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=recvonly\r\n"
        XCTAssertTrue(LiveVideo.acceptsVideo(audio + video))
        XCTAssertFalse(LiveVideo.acceptsVideo(audio))
        XCTAssertFalse(LiveVideo.acceptsVideo(audio + video.replacingOccurrences(of: "video 9", with: "video 0")))
        XCTAssertFalse(LiveVideo.acceptsVideo(audio + video.replacingOccurrences(of: "recvonly", with: "inactive")))
        XCTAssertFalse(LiveVideo.acceptsVideo(audio + video.replacingOccurrences(of: "H264", with: "VP8")))
    }

    func testUnavailableVideoNeverStartsAndStoppingInvalidatesPendingFrames() async {
        let video = LiveVideo()
        let generation = video.generation
        await video.start(.screen)
        XCTAssertNil(video.sharing)
        video.stop()
        XCTAssertNotEqual(generation, video.generation)
    }
}
