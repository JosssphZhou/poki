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
        var draft = "Find Saturday concert tickets"
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            ChatView(sharedDraft: Binding(get: { draft }, set: { draft = $0 }), openVoice: {}, openSetup: {}, openModel: {})
        }.environment(model).environment(chat).environment(\.accessibilityEnabled, true))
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
            let send = try await element("Send", in: window, button: true)
            capture(window, "01-request")
            XCTAssertTrue(send.accessibilityActivate())
            await fulfillment(of: [center.removalStarted], timeout: 10)
            let option = try await element("Venue website", in: window, button: true)
            capture(window, "02-question")
            XCTAssertTrue(option.accessibilityActivate())
            _ = try await element("I found two shows.", in: window)
            capture(window, "03-answer")
        }

        let requests = ModelServerStub.requests.filter { $0.url?.path == "/v1/responses" && $0.json["tools"] != nil }
        let output = requests.flatMap { $0.json["input"] as? [[String: Any]] ?? [] }
            .first { $0["type"] as? String == "function_call_output" && $0["call_id"] as? String == "ticket-site" }
        let parts = try XCTUnwrap(output?["output"] as? [[String: Any]])
        XCTAssertTrue(parts.contains { ($0["text"] as? String)?.contains("Venue website") == true })
    }

    private func element(_ label: String, in window: UIWindow, button: Bool = false) async throws -> NSObject {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            window.layoutIfNeeded()
            var pending: [NSObject] = [window]
            var visited = Set<ObjectIdentifier>()
            while let item = pending.popLast() {
                guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
                if item.accessibilityLabel?.contains(label) == true, !item.accessibilityFrame.isEmpty,
                   !button || item.accessibilityTraits.contains(.button) { return item }
                if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
                pending.append(contentsOf: (item.accessibilityElements ?? []).compactMap { $0 as? NSObject })
                let count = item.accessibilityElementCount()
                if count > 0 && count < NSNotFound {
                    pending.append(contentsOf: (0..<count).compactMap { item.accessibilityElement(at: $0) as? NSObject })
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while .now < deadline
        capture(window, "missing-" + label)
        return try XCTUnwrap(nil, "Chat did not display " + label)
    }

    private func capture(_ window: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { events.append("remove delivered") }
    }

    func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)?) {
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { events.append("add " + request.content.body) }
        completionHandler?(nil)
        if request.content.body == "Second question" { secondAdded.fulfill() }
    }
}
