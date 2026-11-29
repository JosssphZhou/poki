import PokiCore
import SwiftUI
import UserNotifications
import XCTest
@testable import Poki

@MainActor
final class QuestionNoticeAsyncTests: XCTestCase {
    func testSlowRemindersLeaveTheMainThreadFreeAndKeepTheNewestQuestion() async {
        let center = SlowQuestionCenter()
        NoticeDelivery.$center.withValue({ center }) {
            let start = ContinuousClock.now
            QuestionNotice.schedule(text: "First question")
            QuestionNotice.cancel()
            QuestionNotice.schedule(text: "Second question")
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
            center.release.signal()
        }

        await fulfillment(of: [center.secondAdded], timeout: 5)
        XCTAssertEqual(center.history, ["remove pending", "add First question", "remove pending",
                                        "remove delivered", "remove pending", "add Second question"])
    }

    func testMergedDirectQuestionReachesTheChatScreen() async throws {
        let defaults = UserDefaults.standard
        let settings = ["chatEngine", "chat.provider", "chat.model.openai", "pokiChat"]
        let original = settings.map { defaults.object(forKey: $0) }
        let language = AppLocalization.shared.preference
        let account = "model-key.openai"
        let oldKey = try Keychain.read(account)
        defer {
            for (key, value) in zip(settings, original) { defaults.set(value, forKey: key) }
            AppLocalization.shared.preference = language
            if let oldKey { try? Keychain.write(oldKey, account: account) } else { Keychain.delete(account) }
            URLProtocol.unregisterClass(ModelServerStub.self)
            ModelServerStub.clear()
        }
        AppLocalization.shared.preference = "en"
        defaults.removeObject(forKey: "pokiChat")
        defaults.set("direct", forKey: "chatEngine")
        ModelKeys.choose(.openai, model: "gpt-6.1-terra", in: .live)
        try Keychain.write(Data("simulator-test-key".utf8), account: account)
        ModelServerStub.clear()
        ModelServerStub.additionalHosts = ["api.openai.com"]
        ModelServerStub.responder = { _, body in
            let request = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            if request?["tools"] == nil { return (200, "text/event-stream", FakeCompletions.responsesText("Concert tickets")) }
            let input = request?["input"] as? [[String: Any]] ?? []
            if input.contains(where: { $0["type"] as? String == "function_call_output" }) {
                return (200, "application/json", #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"I found two shows."}]}]}"#)
            }
            return (200, "application/json", #"{"status":"completed","output":[{"type":"function_call","call_id":"ticket-site","name":"ask_user","arguments":"{\"question\":\"Which site should I use?\",\"options\":[{\"label\":\"Venue website\"},{\"label\":\"Festival website\"}]}"}]}"#)
        }
        URLProtocol.registerClass(ModelServerStub.self)

        await SessionStore.shared.waitUntilLoaded()
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: PKInProcess.shared())
        model.inProcessReadyForProbe()
        let chat = ChatModel(app: model, kind: .poki)
        chat.newConversation()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            ChatView(openVoice: {}, openSetup: {}, openModel: {})
        }.environment(model).environment(chat))
        window.makeKeyAndVisible()
        defer {
            if chat.running { chat.stop() }
            model.stopSession()
            SessionStore.shared.delete(chat.sessionID)
            window.isHidden = true
            previous?.makeKey()
        }
        let center = SlowQuestionCenter(timeout: 20)
        try await NoticeDelivery.$center.withValue({ center }) {
            defer { center.release.signal() }
            chat.send("Find Saturday concert tickets")
            await fulfillment(of: [center.removalStarted], timeout: 10)
            let question = try XCTUnwrap(chat.waitingQuestion)
            XCTAssertEqual(question.text, "Which site should I use?")
            XCTAssertEqual(question.options.map(\.label), ["Venue website", "Festival website"])
            try await capture(window, "01-question", showing: ["Venue website", "Festival website"], host: model.host)

            chat.answer("Venue website", picked: true)
            let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !chat.running }, object: nil)
            await fulfillment(of: [finished], timeout: 10)
            XCTAssertNil(chat.waitingQuestion)
            XCTAssertTrue(chat.entries.contains { $0.kind == .answer("Venue website") })
            XCTAssertTrue(chat.entries.contains { $0.kind == .poki("I found two shows.") })
            try await capture(window, "02-answer", showing: ["Venue website", "I found two shows"], host: model.host)
        }

        let requests = ModelServerStub.requests.filter { $0.url?.path == "/v1/responses" && $0.json["tools"] != nil }
        let output = requests.flatMap { $0.json["input"] as? [[String: Any]] ?? [] }
            .first { $0["type"] as? String == "function_call_output" && $0["call_id"] as? String == "ticket-site" }
        let parts = try XCTUnwrap(output?["output"] as? [[String: Any]])
        XCTAssertTrue(parts.contains { ($0["text"] as? String)?.contains("Venue website") == true })
    }

    private func capture(_ window: UIWindow, _ name: String, showing labels: [String], host: CoreHost) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let png = try XCTUnwrap(image.pngData())
            let lines = await host.recognizeText(inPNG: png) ?? []
            let text = lines.map(\.text).joined(separator: " ")
            let visible = labels.allSatisfy { text.localizedCaseInsensitiveContains($0) }
            if visible || ContinuousClock.now >= deadline {
                let attachment = XCTAttachment(image: image)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertTrue(visible, "Expected \(labels) on the chat screen. Read: \(text)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        } while true
    }
}

private final class SlowQuestionCenter: NoticeCenter, @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    let removalStarted = XCTestExpectation(description: "Removing the pending question")
    private let timeout: TimeInterval
    init(timeout: TimeInterval = 2) { self.timeout = timeout }
    let secondAdded = XCTestExpectation(description: "The new question reaches the notification center")
    private let lock = NSLock()
    private var events: [String] = []

    var history: [String] { lock.withLock { events } }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        guard identifiers.contains(QuestionNotice.id) else { return }
        let first = lock.withLock {
            events.append("remove pending")
            return events.count == 1
        }
        if first {
            removalStarted.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + timeout), .success,
                           "The main thread must be free to release the blocked notification service")
        }
        XCTAssertFalse(Thread.isMainThread)
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        guard identifiers.contains(QuestionNotice.id) else { return }
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { events.append("remove delivered") }
    }

    func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)?) {
        defer { completionHandler?(nil) }
        guard request.identifier == QuestionNotice.id else { return }
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { events.append("add " + request.content.body) }
        if request.content.body == "Second question" { secondAdded.fulfill() }
    }
}
