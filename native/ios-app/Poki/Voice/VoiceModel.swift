import AVFAudio
import Foundation
import Observation
import PokiCore
import UIKit

/// The voice bridge on the person's Mac (`bin/voice-bridge.mjs`) exchanges voice offers with OpenAI
/// without giving the phone the Mac's API key, and runs the voice tools that move the
/// phone through the Mac's Poki MCP. Entered once, like the relay address.
struct VoiceBridge: Equatable {
    /// http://<Mac>:47830/voice/<secret>
    let base: URL

    init?(_ text: String) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count == 2, parts[0] == "voice", parts[1].count >= 16 else { return nil }
        base = url
    }

    var display: String { "\(base.host() ?? "")\(base.port.map { ":\($0)" } ?? "")" }

    static var saved: VoiceBridge? {
        get { saved(in: .live) }
        set { setSaved(newValue, in: .live) }
    }

    static func saved(in storage: PokiStorage = .live) -> VoiceBridge? {
        storage.defaults.string(forKey: "voiceBridge").flatMap(VoiceBridge.init)
    }

    static func setSaved(_ bridge: VoiceBridge?, in storage: PokiStorage = .live) {
        storage.defaults.set(bridge?.base.absoluteString, forKey: "voiceBridge")
    }

    static let templateHeader = "X-Poki-Voice-Template"

    struct Token: Decodable {
        let value: String?
        let model: String
        let local_tools: [String]
        var live: Bool? = nil
        var base: String? = nil
        var templateVersion: String? = nil

        enum CodingKeys: String, CodingKey {
            case value, model, local_tools, live, base
            case templateVersion = "template_version"
        }

        var isOpenAIRealtime: Bool {
            guard live != true, value != nil else { return false }
            guard let base else { return true }
            return URL(string: base)?.absoluteURL.standardized == VoiceAccount.openai.base
        }
    }
    private struct SDPAnswer: Decodable { let sdp: String }
    private struct ScreenDescription: Decodable { let text: String }
    struct ToolResult: Decodable {
        let state: String
        var output = ""
        var replayed = false
        /// state "check" (tap_text before the phone cleared it): the app in front and the element it would tap.
        var app: App?
        var target: Target?
        var ms: Int?
        var action_host: String?
        var observation_source: String?
        var effective_action: Bool?
        var target_confirmed: Bool?
        struct App: Decodable { let bundle_id: String?; let name: String? }
        struct Target: Decodable { let text: String; let says: String }

        enum CodingKeys: CodingKey {
            case state, output, replayed, app, target, ms, action_host, observation_source, effective_action, target_confirmed
        }
        init(state: String, output: String) { self.state = state; self.output = output }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = try c.decode(String.self, forKey: .state)
            output = try c.decodeIfPresent(String.self, forKey: .output) ?? ""
            replayed = try c.decodeIfPresent(Bool.self, forKey: .replayed) ?? false
            app = try c.decodeIfPresent(App.self, forKey: .app)
            target = try c.decodeIfPresent(Target.self, forKey: .target)
            ms = try c.decodeIfPresent(Int.self, forKey: .ms)
            action_host = try c.decodeIfPresent(String.self, forKey: .action_host)
            observation_source = try c.decodeIfPresent(String.self, forKey: .observation_source)
            effective_action = try c.decodeIfPresent(Bool.self, forKey: .effective_action)
            target_confirmed = try c.decodeIfPresent(Bool.self, forKey: .target_confirmed)
        }
    }

    /// Poki's interface language goes along: the one the session speaks from its first sentence.
    func token(preferLive: Bool = true) async throws -> Token {
        let url = base.appending(path: "token").appending(queryItems: [
            URLQueryItem(name: "language", value: AppLocalization.language),
            URLQueryItem(name: "transport", value: preferLive ? "live" : "realtime"),
            URLQueryItem(name: "turns", value: "committed"),
        ])
        let (data, response) = try await URLSession.shared.data(from: url)
        try Self.check(response, data)
        var token = try JSONDecoder().decode(Token.self, from: data)
        if let header = Self.templateVersion(from: response) { token.templateVersion = header }
        return token
    }

    func exchangeLiveOffer(_ sdp: String) async throws -> (sdp: String, templateVersion: String?) {
        let url = base.appending(path: "session").appending(queryItems: [URLQueryItem(name: "language", value: AppLocalization.language)])
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["sdp": sdp])
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
        let answer = try JSONDecoder().decode(SDPAnswer.self, from: data).sdp
        return (answer, Self.templateVersion(from: response))
    }

    private static func templateVersion(from response: URLResponse) -> String? {
        guard let raw = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: templateHeader)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    var liveScreenReader: ((String) async throws -> String)? {
        guard base.scheme == "https" else { return nil }
        return describeLiveScreen
    }

    private func describeLiveScreen(_ image: String) async throws -> String {
        var request = URLRequest(url: base.appending(path: "screen"), timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["image": image])
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoScreenRedirect())
        try Self.check(response, data)
        return try JSONDecoder().decode(ScreenDescription.self, from: data).text
    }

    private final class NoScreenRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// `checked`: for tap_text, the app and element text the phone cleared; without it tap_text only answers "check".
    func run(callID: String, name: String, arguments: String, checked: [String: String]? = nil,
             targetCondition: [String: Any]? = nil, afterAction: Bool = false) async throws -> ToolResult {
        var request = URLRequest(url: base.appending(path: "tool"), timeoutInterval: 75)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) ?? [String: Any]()
        var body: [String: Any] = ["call_id": callID, "name": name, "arguments": args]
        if let checked { body["checked"] = checked }
        if let targetCondition { body["target_condition"] = targetCondition }
        if afterAction { body["after_action"] = true }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
        return try JSONDecoder().decode(ToolResult.self, from: data)
    }

    #if DEBUG
    /// Test runs only: recorded utterance n (24 kHz mono PCM16), served by a bridge started with --test-dir.
    func utterance(_ n: Int) async throws -> Data {
        var parts = URLComponents(url: base.appending(path: "utterance"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "n", value: String(format: "%02d", n))]
        let (data, response) = try await URLSession.shared.data(from: parts.url!)
        try Self.check(response, data)
        return data
    }

    func report(_ turn: [String: Any]) async throws {
        var request = URLRequest(url: base.appending(path: "report"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: turn)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
    }
    #endif

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let reason = json?["error"] as? String
        if json?["source"] as? String == "upstream" {
            let code = json?["upstream_status"] as? Int ?? http.statusCode
            throw VoiceError.realtime(code, reason ?? "upstream error (\(code))")
        }
        throw VoiceError.bridge(http.statusCode, reason)
    }
}

enum VoiceError: LocalizedError {
    /// The bridge's status and the reason it gave, if any.
    case bridge(Int, String?)
    case realtime(Int, String)
    case noBridge
    case appAudioNeedsKeyOrBridge
    case timeout(String)
    /// The connection was set up but no network path to OpenAI opened (the ICE state at the end).
    case noPath(String)
    /// WebRTC on this iPhone could not make a connection, or could not offer one.
    case noWebRTC, noOffer

    /// In English, for the log and for the model when a step's outcome is unknown.
    var errorDescription: String? {
        switch self {
        case .bridge(404, _): "The voice bridge doesn't know this address. Copy it again from the Mac."
        case .bridge(let code, let reason): "The voice bridge answered \(code): \(reason ?? "no reason given")"
        case .realtime(let code, let reason): "OpenAI answered \(code): \(reason)"
        case .noBridge: "Set up Poki's model first (an OpenAI key talks fastest), or enter a voice bridge address from your Mac."
        case .appAudioNeedsKeyOrBridge: "Ask about App Audio isn't available with ChatGPT sign-in alone. Add an API key or voice bridge, or stop listening to app audio to keep using ChatGPT voice."
        case .timeout(let what): "\(what) took too long."
        case .noPath: "The voice connection could not reach OpenAI over this network. Check Wi-Fi or cellular, or a VPN or proxy app that blocks calls, then try again."
        case .noWebRTC: "WebRTC could not start"
        case .noOffer: "WebRTC made no connection offer."
        }
    }

    /// For the talk bar, in Poki's language. A reason the bridge or OpenAI sent stays in their words.
    var words: String {
        switch self {
        case .bridge(404, _): AppLocalization.text(LocalizedStringResource("The voice bridge doesn't know this address. Copy it again from the Mac."))
        case .bridge(let code, let reason):
            AppLocalization.text(LocalizedStringResource("The voice bridge answered \(code): \(reason ?? AppLocalization.text(LocalizedStringResource("no reason given")))"))
        case .realtime(let code, let reason): AppLocalization.text(LocalizedStringResource("OpenAI answered \(code): \(reason)"))
        case .noBridge: AppLocalization.text(LocalizedStringResource("Set up Poki's model first (an OpenAI key talks fastest), or enter a voice bridge address from your Mac."))
        case .appAudioNeedsKeyOrBridge: AppLocalization.text(LocalizedStringResource("Ask about App Audio isn't available with ChatGPT sign-in alone. Add an API key or voice bridge, or stop listening to app audio to keep using ChatGPT voice."))
        case .timeout(let what): AppLocalization.text(LocalizedStringResource("\(what) took too long."))
        case .noPath: AppLocalization.text(LocalizedStringResource("The voice connection could not reach OpenAI over this network. Check Wi-Fi or cellular, or a VPN or proxy app that blocks calls, then try again."))
        case .noWebRTC: AppLocalization.text(LocalizedStringResource("WebRTC could not start"))
        case .noOffer: AppLocalization.text(LocalizedStringResource("WebRTC made no connection offer."))
        }
    }

    /// Why a talk could not start or listen, for the talk bar: Poki's own reasons and the network
    /// failures it can name in Poki's language, anything else as iOS words it.
    static func reason(for error: Error) -> String {
        if let error = error as? VoiceError { return error.words }
        switch (error as? URLError)?.code {
        case .timedOut?:
            return AppLocalization.text(LocalizedStringResource("The voice connection took too long. Check the network, then try again."))
        case .notConnectedToInternet?, .networkConnectionLost?, .cannotConnectToHost?, .cannotFindHost?, .dnsLookupFailed?,
             .internationalRoamingOff?, .dataNotAllowed?:
            return AppLocalization.text(LocalizedStringResource("Poki could not reach the voice service. Check the network, then try again."))
        default:
            return error.localizedDescription
        }
    }
}

/// What look, do or open_app answered on this phone: the text the model reads, whether it failed, and
/// the screenshot behind it.
typealias PhoneAnswer = (text: String, failed: Bool, screen: Data?)

enum VoiceStepStatus: String, Equatable, Sendable {
    case verifiedCompleted = "verified_completed"
    case needsOwnerInput = "needs_owner_input"
    case incomplete = "incomplete"
    case blocked = "blocked"
}

struct VoiceStepResult: Equatable, Sendable {
    let goalID: String
    let status: VoiceStepStatus
    let message: String
    let evidenceID: String?

    static func make(goalID: String, status: VoiceStepStatus, message: String, evidenceID: String?) -> VoiceStepResult {
        let trimmed = evidenceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validEvidence = (trimmed?.isEmpty == false) ? trimmed : nil
        let safeStatus: VoiceStepStatus = (status == .verifiedCompleted && validEvidence == nil) ? .incomplete : status
        return VoiceStepResult(goalID: goalID, status: safeStatus, message: message, evidenceID: validEvidence)
    }

    var wireFooter: String {
        "result: goal=\(goalID) status=\(status.rawValue) evidence=\(evidenceID ?? "none")"
    }
}

enum VoiceDeliveryStatus: Equatable, Sendable {
    case pending
    case delivered
    case failed(reason: String, retryable: Bool)
    case skipped(reason: String)

    var logTag: String {
        switch self {
        case .pending: "pending"
        case .delivered: "delivered"
        case .failed(let reason, let retryable): "failed(\(retryable ? "retryable:" : "terminal:")\(reason))"
        case .skipped(let reason): "skipped(\(reason))"
        }
    }
}

enum VoiceObservationRequirement: String, Equatable, Sendable {
    case structuredOnly = "structured"
    case visualConfirmation = "visual"
}

struct VoicePhoneResult: Sendable {
    var text: String
    var failed: Bool
    var screen: Data?
    var waitingForOwner = false
    var actionGeneration: UInt64 = 0
    var actionFinishedAt: Date? = nil
    var evidenceSourceAt: Date? = nil
    var evidenceID: String? = nil
    var screenshotIsStale = false

    init(text: String, failed: Bool, screen: Data?, waitingForOwner: Bool = false,
         actionGeneration: UInt64 = 0, actionFinishedAt: Date? = nil,
         evidenceSourceAt: Date? = nil, evidenceID: String? = nil, screenshotIsStale: Bool = false) {
        self.text = text
        self.failed = failed
        self.screen = screen
        self.waitingForOwner = waitingForOwner
        self.actionGeneration = actionGeneration
        self.actionFinishedAt = actionFinishedAt
        self.evidenceSourceAt = evidenceSourceAt
        self.evidenceID = evidenceID
        self.screenshotIsStale = screenshotIsStale
    }

    init(_ answer: PhoneAnswer) {
        self.text = answer.text
        self.failed = answer.failed
        self.screen = answer.screen
        self.waitingForOwner = Self.detectWaitingForOwner(in: answer.text)
        self.screenshotIsStale = Self.detectStaleScreenshot(in: answer.text)
    }

    init(_ result: ToolResult) {
        self.text = result.text
        self.failed = result.isError
        self.screen = result.jpeg
        self.waitingForOwner = result.waitingForOwner || Self.detectWaitingForOwner(in: result.text)
        self.actionGeneration = result.actionGeneration
        self.actionFinishedAt = result.actionFinishedAt
        self.evidenceSourceAt = result.evidenceSourceAt
        self.evidenceID = result.evidenceID
        self.screenshotIsStale = result.screenshotIsStale || Self.detectStaleScreenshot(in: result.text)
    }

    static func detectStaleScreenshot(in text: String) -> Bool {
        text.contains("the screenshot is the one of the read before")
            || text.contains("screenshot omitted: only a pre-action image arrived")
    }

    static func detectWaitingForOwner(in text: String) -> Bool {
        text.contains("screen: locked")
            || text.contains("approval_required")
            || text.contains("handoff:")
            || text.contains("Poki is waiting for automation to be ready")
            || text.contains("the user declined on the phone")
            || text.contains("the user did not allow it on the phone")
    }
}

/// One function call the model asked for. Keyed by the model's call_id, it runs at most once, whatever
/// happens to the connection: a call outlives the session that asked for it, and a new session is told
/// how it ended instead of asking for it again.
struct VoiceCall: Identifiable, Equatable {
    enum State: Equatable { case running, done, failed }
    let id: String
    let name: String
    let arguments: String
    /// The connection that asked for it. Only that connection can take a function_call_output for it.
    let session: Int
    var delegation: String? = nil
    var receiptGoalID: String = ""
    var sequence: UInt64 = 0
    var deviceGeneration: UInt64 = 0
    var actionFinishedAt: Date? = nil
    var evidenceSourceAt: Date? = nil
    var observationRequirement: VoiceObservationRequirement = .structuredOnly
    var speechItem: String? = nil
    var goalID: VoiceGoalID? = nil
    var goalRevision: Int? = nil
    var utteranceSource: VoiceUtteranceSource? = nil
    var outcomeUnknown = false
    var state = State.running
    var output = ""
    /// The encoded screen when the call finished (look, do, open_app): Realtime sends it before the output.
    var screenDataURL: String?
    /// The model has both the tool result and any required observation (or terminal failure).
    var delivered = false
    var toolDelivery: VoiceDeliveryStatus = .pending
    var toolDeliverySession: Int? = nil
    var observationDelivery: VoiceDeliveryStatus = .skipped(reason: "none")
    var observationRetryCount = 0
    var observationSession: Int? = nil
    var pendingEvidenceID: String? = nil
    var result: VoiceStepResult? = nil
    var silentResult = false
    let started = Date()
    var finished: Date?
}

/// When each step of one turn happened. `said` is the end of the person's speech (or when recorded
/// speech was sent); the rest are measured from it on the same monotonic clock when available.
struct TurnClock {
    var turn = 0
    var entryRoute: VoiceEntryRoute?
    var voiceHost: VoiceHost?
    var actionHost: VoiceActionHost = .none
    var observationSource: VoiceObservationSource = .none
    var target: VoiceTurnTarget?
    var moments: [TurnMilestone: TurnMoment] = [:]
    var phoneLocalMS = 0
    var macToolsMS = 0
    var macToolsRoundtripMS = 0
    var actionCount = 0
    var callNames: [String] = []
    var reply = ""
    /// Tokens the turn's responses used, from `response.done` (text_in, audio_in, text_cached, audio_cached, text_out, audio_out).
    var tokens: [String: Int] = [:]

    init(said: Date? = nil, turn: Int = 0, entryRoute: VoiceEntryRoute? = nil, voiceHost: VoiceHost? = nil) {
        self.turn = turn
        self.entryRoute = entryRoute
        self.voiceHost = voiceHost
        if let said { moments[.said] = TurnMoment(date: said) }
    }

    init(turn: Int, said: TurnMoment?, entryRoute: VoiceEntryRoute?, voiceHost: VoiceHost?) {
        self.turn = turn
        self.entryRoute = entryRoute
        self.voiceHost = voiceHost
        if let said { moments[.said] = said }
    }

    var said: Date? {
        get { moments[.said]?.date }
        set { setDate(newValue, for: .said) }
    }
    var heard: Date? {
        get { moments[.heard]?.date }
        set { setDate(newValue, for: .heard) }
    }
    var call: Date? {
        get { moments[.call]?.date }
        set { setDate(newValue, for: .call) }
    }
    var firstEffectiveAction: Date? {
        get { moments[.firstEffectiveAction]?.date }
        set { setDate(newValue, for: .firstEffectiveAction) }
    }
    var toolDone: Date? {
        get { moments[.toolDone]?.date }
        set { setDate(newValue, for: .toolDone) }
    }
    var targetConfirmed: Date? {
        get { moments[.targetConfirmed]?.date }
        set { setDate(newValue, for: .targetConfirmed) }
    }
    var delivered: Date? {
        get { moments[.delivered]?.date }
        set { setDate(newValue, for: .delivered) }
    }
    var spoken: Date? {
        get { moments[.spoken]?.date }
        set { setDate(newValue, for: .spoken) }
    }

    private mutating func setDate(_ date: Date?, for milestone: TurnMilestone) {
        moments[milestone] = date.map { TurnMoment(date: $0) }
    }

    mutating func record(_ milestone: TurnMilestone, at moment: TurnMoment) {
        moments[milestone] = moment
    }

    mutating func clear(_ milestone: TurnMilestone) {
        moments.removeValue(forKey: milestone)
    }

    mutating func recordActionHost(_ host: VoiceActionHost) {
        guard host != .none else { return }
        switch (actionHost, host) {
        case (.none, _): actionHost = host
        case (let current, let next) where current == next: break
        default: actionHost = .mixed
        }
    }

    mutating func add(usage: [String: Any]) {
        let input = usage["input_token_details"] as? [String: Any] ?? [:]
        let cached = input["cached_tokens_details"] as? [String: Any] ?? [:]
        let output = usage["output_token_details"] as? [String: Any] ?? [:]
        for (key, source, field) in [("text_in", input, "text_tokens"), ("audio_in", input, "audio_tokens"), ("text_cached", cached, "text_tokens"),
                                     ("audio_cached", cached, "audio_tokens"), ("text_out", output, "text_tokens"), ("audio_out", output, "audio_tokens")] {
            tokens[key, default: 0] += source[field] as? Int ?? 0
        }
    }

    func ms(_ milestone: TurnMilestone) -> Int? {
        guard let base = moments[.said], let point = moments[milestone] else { return nil }
        return VoiceTurnTiming.elapsedMS(from: base, to: point)
    }

    func ms(_ step: KeyPath<TurnClock, Date?>) -> Int? {
        switch step {
        case \.said: return ms(.said)
        case \.heard: return ms(.heard)
        case \.call: return ms(.call)
        case \.firstEffectiveAction: return ms(.firstEffectiveAction)
        case \.toolDone: return ms(.toolDone)
        case \.targetConfirmed: return ms(.targetConfirmed)
        case \.delivered: return ms(.delivered)
        case \.spoken: return ms(.spoken)
        default:
            guard let said, let at = self[keyPath: step] else { return nil }
            return Int(at.timeIntervalSince(said) * 1000)
        }
    }
}

struct VoiceLine: Identifiable, Equatable {
    enum Role: Hashable { case you, poki, tool, note }
    let id = UUID()
    let role: Role
    var text: String
    var at = Date()
}

enum VoicePhase: Equatable {
    case off, connecting, listening, hearing, thinking, speaking
    case lost(String)

    var label: String {
        switch self {
        case .off: "Off"
        case .connecting: "Connecting"
        case .listening: "Listening"
        case .hearing: "Hearing you"
        case .thinking: "Working"
        case .speaking: "Speaking"
        case .lost(let why): why
        }
    }
}

/// The time VoiceModel reads and waits on.
struct VoiceClock {
    var now: @MainActor () -> Date = { Date() }
    var uptimeMS: @MainActor () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    @MainActor func moment() -> TurnMoment {
        TurnMoment(date: now(), uptimeMS: uptimeMS())
    }
}

/// Talking to Poki: one Realtime session at a time over WebRTC, the calls it asked for, and what was
/// said. The model hears the microphone and speaks through the speaker; `get_ios_version` is answered
/// here, the other tools by the voice bridge.
@MainActor
@Observable
final class VoiceModel {
    private(set) var bridge: VoiceBridge?
    private(set) var phase = VoicePhase.off
    private(set) var needsChatGPTSignIn = false
    private(set) var lines: [VoiceLine] = [] { didSet { saveTranscript() } }
    /// The live conversation's row in the session list, and the lines that belong to it.
    private var transcript: (id: String, started: Date, from: Int)?
    private(set) var calls: [VoiceCall] = []
    /// The person spoke over Poki's answer, or stopped it: the talk's screens say so for `interruptedShows`.
    private(set) var interrupted = false
    private var interruptedLapse: Task<Void, Never>?
    static let interruptedShows: Duration = .milliseconds(1400)
    #if DEBUG && targetEnvironment(simulator)
    /// A screenshot's state, held whatever the session does next (`-pokiTalkHold`).
    var staged: TalkState?
    #endif
    /// Model audio off: for silent test runs. Speech is still transcribed into `lines`.
    var muted = false { didSet { link?.setRemoteVolume(muted || quietMode || liveSpeechStopped || liveCloseTimeout != nil ? 0 : 1) } }
    /// The last measured turn: from the end of speech to the first audio of the answer that carries a tool result.
    private(set) var lastTurnMS: Int?
    /// Timestamps of the current turn, from the end of the person's speech.
    private(set) var clock = TurnClock()
    private var sessionEntryRoute: VoiceEntryRoute?
    private var sessionVoiceHost: VoiceHost?
    private var sessionTurn = 0
    private var callActions: [String: (index: Int, host: VoiceActionHost, observationSource: VoiceObservationSource)] = [:]

    private var link: VoiceConnection?
    private var startupMode: VoiceStartupMode?
    private var startupTemplateVersion: String?
    var macForward = MacForwardRuntime()
    var macForwardStorage: PokiStorage { storage }
    private var connectionOpen = false
    private var openingCapture: OpeningVoiceCapture?
    private var openingSpeechAuthorized = false
    private var openingTiming: (started: Date, firstTimeAuth: Bool, authMS: Int, connectedMS: Int?, logged: Bool)?
    private var startedCallIDs: Set<String> = []
    private var abortedOpeningCallIDs: Set<String> = []
    private(set) var waitsForOpeningDictation = false
    private var openingDictation: Task<Void, Never>?
    var isCapturingOpening: Bool { openingCapture != nil }
    private var backgroundRecordingGrant: (grant: BackgroundRecordingGrant, session: Int?)?
    private var lostReasonsBySession: [Int: String] = [:]
    private let monotonicUptime: @Sendable () -> TimeInterval

    private func setLost(_ reason: String, session number: Int) {
        phase = .lost(reason)
        lostReasonsBySession[number] = reason
        if lostReasonsBySession.count > 16 {
            let cutoff = session - 16
            lostReasonsBySession = lostReasonsBySession.filter { $0.key >= cutoff }
        }
    }

    func lostReason(forSession number: Int) -> String? {
        lostReasonsBySession[number]
    }

    func makeBackgroundRecordingGrant(
        token: UUID,
        duration: TimeInterval = OpeningAudioRecoveryPolicy.defaultBackgroundGrantDuration
    ) -> BackgroundRecordingGrant {
        BackgroundRecordingGrant(token: token, deadline: monotonicUptime() + duration)
    }

    func endBackgroundRecordingGrant(token: UUID) {
        if backgroundRecordingGrant?.grant.token == token {
            backgroundRecordingGrant = nil
        }
        openingCapture?.audio.clearBackgroundRecordingGrant(token: token)
    }

    func ownsSession(_ number: Int) -> Bool {
        session == number
    }

    func recommendedLiveInputWaitTimeout(for grant: BackgroundRecordingGrant) -> Duration {
        let remaining = grant.deadline - monotonicUptime()
        let seconds = max(0.5, min(OpeningAudioRecoveryPolicy.defaultLiveInputWaitTimeoutSeconds, remaining + 1.0))
        return .seconds(seconds)
    }

    func waitForOpeningLiveInput(
        session number: Int,
        timeout: Duration = OpeningVoiceAudio.defaultLiveInputWaitTimeout
    ) async -> LiveInputWaitResult {
        guard number == session else { return .stopped }
        guard let audio = openingCapture?.audio else { return .skippedDisabled }
        return await audio.waitForLiveInput(timeout: timeout)
    }

    func ensureBackgroundAudioActive(session number: Int) -> Bool {
        guard number == session else { return false }
        guard let capture = openingCapture else { return true }
        if let link {
            return link.ensureOpeningCaptureRunning(capture)
        }
        return capture.audio.ensureRunning()
    }
    private var usesLive = false
    private var appAudio: AppAudioContext?
    private var usesCodexLive = false
    private var codexBackendBusy = false
    private var codexHandoffPending = false
    private var codexHandoffTimeout: Task<Void, Never>?
    private var activeCodexTools = 0
    private var nextCodexCallNumber = 0
    private final class LiveCloseWaiters: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        func register(id: UUID, continuation: CheckedContinuation<Void, Never>, canWait: Bool) -> Bool {
            lock.withLock {
                guard !Task.isCancelled, canWait else { return false }
                waiters[id] = continuation
                return true
            }
        }

        func resume(id: UUID) {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume()
        }

        func resumeAll() {
            let pending = lock.withLock {
                let values = Array(waiters.values)
                waiters.removeAll()
                return values
            }
            for continuation in pending {
                continuation.resume()
            }
        }
    }

    private var liveCloseTimeout: Task<Void, Never>?
    private let liveCloseWaiters = LiveCloseWaiters()
    var onAwaitingLiveClose: (@MainActor () -> Void)?
    private var liveUsageSeconds: Double?
    private var liveSpeechStopped = false
    private enum LiveDelegationState: Equatable {
        case active, cancelled, acknowledgment, awaitingOnDeviceApproval, duplicate, noise, controlOnly
        case nonOwner(VoiceInputSource)
        case awaitingFirstTool(audio: Range<Int>, fallback: LiveCallerSpeech.TextReceipt?)

        var canRunTools: Bool {
            switch self {
            case .active, .awaitingFirstTool: true
            case .cancelled, .acknowledgment, .awaitingOnDeviceApproval, .duplicate, .noise, .controlOnly, .nonOwner: false
            }
        }

        var refusal: String? {
            switch self {
            case .acknowledgment: "The user was acknowledging the conversation. Wait for a request before starting work."
            case .awaitingOnDeviceApproval: "An on-device confirmation is waiting for the owner. Spoken confirmation cannot approve or retry this step."
            case .duplicate: "This request repeats a turn already handled. This step did not run. Do not announce a new result."
            case .noise: "This turn was background noise with no clear request. End the turn silently without speaking or changing the task."
            case .controlOnly: "This turn was a voice control or status request. Leave the existing task state intact."
            case .nonOwner(let source): source.refusal
            case .active, .cancelled, .awaitingFirstTool: nil
            }
        }
    }
    private var liveDelegations: [String: LiveDelegationState] = [:]
    private var liveHasCancellation = false
    private struct LiveCallerSpeech {
        struct Transcript: Equatable {
            let audio: Range<Int>?
            let received: Date
            let inputRevision: Int
        }

        struct TextReceipt: Equatable {
            let text: String
            let transcript: Transcript
        }

        var text = ""
        var source: VoiceInputSource = .owner
        var captionIndex: Int?
        var end = 0
        var itemID: String?
        var goalSource: VoiceUtteranceSource?
        var lastStartEvent: String?
        var hasSpeechStartEvents = false
        var handledItems: Set<String> = []
        var inputRevision = 0
        var recordedInputs: Set<String> = []
        var pending: Transcript?
        var replayWithoutPendingSpeech = false
        var executedAudio: Set<Range<Int>> = []
        var lastTranscriptsByText: [String: Transcript] = [:]

        mutating func begin(itemID: String?) {
            self.itemID = itemID
            text = ""
            source = .owner
            captionIndex = nil
            goalSource = nil
            pending = nil
            replayWithoutPendingSpeech = false
        }

        mutating func recordInput(id: String?) {
            if let id, !recordedInputs.insert(id).inserted { return }
            inputRevision += 1
            replayWithoutPendingSpeech = false
        }

        var normalizedText: String {
            var normalized = text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            while let last = normalized.last, last.isWhitespace || ".!?。！？".contains(last) { normalized.removeLast() }
            return normalized
        }

        func isReplay(itemID: String?, audio: Range<Int>?) -> Bool {
            if let itemID { return handledItems.contains(itemID) }
            if let audio { return executedAudio.contains(where: audio.overlaps) }
            return false
        }

        var alreadyHandled: Bool {
            if replayWithoutPendingSpeech { return true }
            if itemID != nil || pending?.audio != nil { return isReplay(itemID: itemID, audio: pending?.audio) }
            guard let pending, let previous = lastTranscriptsByText[normalizedText] else { return false }
            return pending.inputRevision == previous.inputRevision
                && (0...3).contains(pending.received.timeIntervalSince(previous.received))
        }

        var pendingTextReceipt: TextReceipt? {
            guard itemID == nil, let pending else { return nil }
            return TextReceipt(text: normalizedText, transcript: pending)
        }

        mutating func discardReplay() {
            if pending == nil { replayWithoutPendingSpeech = true }
        }

        mutating func append(_ delta: String, audio: Range<Int>?, received: Date) {
            replayWithoutPendingSpeech = false
            text += delta
            var combined = pending?.audio
            if let audio {
                end = max(end, audio.upperBound)
                let first = min(audio.lowerBound, combined?.lowerBound ?? audio.lowerBound)
                let last = max(audio.upperBound, combined?.upperBound ?? audio.upperBound)
                combined = first..<last
            }
            pending = Transcript(audio: combined, received: received, inputRevision: inputRevision)
        }

        mutating func markHandled() {
            if let itemID {
                handledItems.insert(itemID)
            } else if let receipt = pendingTextReceipt, receipt.transcript.audio == nil {
                remember(receipt)
            }
            clearPendingSpeech()
        }

        mutating func remember(_ receipt: TextReceipt) {
            if !receipt.text.isEmpty { lastTranscriptsByText[receipt.text] = receipt.transcript }
        }

        mutating func clearPendingSpeech() {
            begin(itemID: hasSpeechStartEvents ? itemID : nil)
        }
    }
    private enum TurnDisposition: Equatable {
        case normal
        case nonOwner(VoiceInputSource)
        case noise
    }
    private var liveCallerSpeech = LiveCallerSpeech()
    private var actionGate: VoiceActionGate = .active
    private var quietMode = false
    private var realtimeTurnDisposition: TurnDisposition = .normal
    private var codexTurnDisposition: TurnDisposition = .normal
    private var codexTurnCancelled = false
    private var blockedRealtimeResponseID: String?
    private var cancelNextRealtimeResponse = false
    private var realtimeResponseIsToolContinuation = false
    private var dictationDraftLine = false
    private var livePhoneOperations: [String: PhoneOperationCancellation] = [:]
    private var liveScreenDescription: ((String) async throws -> String)?
    private var liveResultReceipts: [String: String] = [:]
    private var liveContinuationAfter: String?
    private var liveAwaitingPlayback = false
    private var loggedLiveInputDuringPlayback = false
    private var livePlayback: Task<Void, Never>?
    private var liveCaptions: [VoiceLine.Role: (index: Int, end: Int)] = [:]
    /// The server opened this session: it takes events now.
    private var ready = false
    private var session = 0
    private var activeResponse: String?
    private var wantsResponse = false
    private var manualRealtimeTurns = false
    private var committedRealtimeItems: Set<String> = []
    private var pendingRealtimeTurns = 0
    /// An answer is expected (the person stopped speaking, or response.create went out) and the server
    /// has not started it yet.
    private var awaitingAnswer = false
    /// The event_id of the response.create Poki sent and the server has not started yet: an error naming
    /// it means that answer is not coming.
    private var requestedAnswer: String?
    /// Running while the conversation waits for the person to go on after an answer.
    private var endWindow: Task<Void, Never>?
    /// Running while a conversation is open: ends it when the server owes something and says nothing.
    private var stallWatch: Task<Void, Never>?
    /// The last time the server said anything, a request went out to it, a step's result was handed over, or
    /// Poki went to the background: the wait for the server counts from here.
    private var lastActivity = Date()
    /// When the last live conversation with something said in it ended, and what the person and Poki
    /// said. One opened soon after is told those lines (kept in memory only). A conversation nobody spoke
    /// in leaves both as they were.
    private var lastEnd: Date?
    private var lastLines: [VoiceLine] = []
    private var inBackground = UIApplication.shared.applicationState == .background

    /// How long a background conversation waits while completely idle before ending and releasing the microphone.
    static let backgroundFollowUp: Duration = .seconds(60)
    /// How long an unconfirmed Codex `handoff_request` may hold the session busy before timing out
    /// back to idle when no backend turn starts (e.g. an empty handoff transcript).
    static let codexHandoffGrace: Duration = .seconds(10)
    /// A conversation opened this soon after the last one ended is told the last turns.
    static let carryOver: TimeInterval = 5 * 60
    static let carriedLines = 6
    private static let liveNoteByteLimit = 480
    /// How long the conversation waits for something it is owed (the end of the person's speech, an answer,
    /// the end of the audio) while the server says nothing, before it ends. Shorter in the background, where
    /// the microphone should not stay on for an event that never comes.
    static let stall: Duration = .seconds(60)
    static let backgroundStall: Duration = .seconds(30)
    static let observationRetryDelay: Duration = .milliseconds(500)
    static let maxObservationRetries = 3
    private static let maxStaleReobservations = 2
    private var localTools: Set<String> = []
    /// The conversation item holding the screenshot the model sees now.
    private var screenItem: String?
    private var nextCallSequence: UInt64 = 0
    private var currentGoalSequence = 0
    private var currentGoalID = "g-0"
    private var latestShownObservation: (sequence: UInt64, generation: UInt64, sourceAt: Date?)?
    private var observationRetries: [String: Task<Void, Never>] = [:]
    private var pendingObservationEvents: [String: (callID: String, itemID: String)] = [:]
    private var hadPriorSession = false
    private var hasUserTurnInSession = false
    private let log = AppLog.shared
    /// Poki's approval for a tap (PokiCore's rules and approval card): text, app bundle id, app name.
    private let clearTap: @MainActor (String, String?, String?) async -> TapClearance

    /// How long a tap waits for the owner's OK on the phone: about as long as the card says it lasts.
    static let approvalWait: Double = 115

    /// look, do and open_app, run by PokiCore on this phone (the relay's tools): name, JSON arguments.
    private let phoneTool: @MainActor (String, String, PhoneOperationCancellation?) async -> PhoneAnswer
    private let phoneToolResult: (@MainActor (String, String, PhoneOperationCancellation?) async -> VoicePhoneResult)?

    /// true while a conversation with the microphone is on: Poki's silent keep-alive audio steps aside
    /// (its .playback session cannot record), and the voice-chat session keeps Poki running instead.
    private let holdMicrophone: @MainActor (Bool) -> Void
    private let readyCue: @MainActor () -> Void

    /// Opens the connection for one session: events, then why it closed.
    private let connection: @MainActor (@escaping @MainActor ([String: Any]) -> Void, @escaping @MainActor (String) -> Void) -> VoiceConnection
    private var connectionAttempt: Int?
    @ObservationIgnored private var connectionRace: VoiceConnectionRace?
    private let time: VoiceClock
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
    private let openingSpeech: OpeningSpeech
    private let recentAppAudio: @MainActor () async -> AppAudioContext?
    private let codex: any SubscriptionVoice
    private let hasSubscriptionBridge: Bool
    private let storage: PokiStorage
    private(set) var goalTracker = VoiceGoalTracker()
    private var deferredTranscriptResponse = false
    private var activeCodexPartialItemID: String?
    private var nextCodexPartialNumber = 0
    private var activeLivePartialItemID: String?

    var hasPendingOnDeviceApproval: Bool { goalTracker.hasPendingOnDeviceApproval }

    func setPendingOnDeviceApproval(id: String, reason: String) {
        goalTracker.setPendingOnDeviceApproval(id: id, reason: reason)
    }

    func clearPendingOnDeviceApproval(id: String) {
        goalTracker.clearPendingOnDeviceApproval(id: id)
    }

    init(clearTap: @escaping @MainActor (String, String?, String?) async -> TapClearance,
         phoneTool: @escaping @MainActor (String, String, PhoneOperationCancellation?) async -> PhoneAnswer,
         phoneToolResult: (@MainActor (String, String, PhoneOperationCancellation?) async -> VoicePhoneResult)? = nil,
         holdMicrophone: @escaping @MainActor (Bool) -> Void = { _ in },
         readyCue: @escaping @MainActor () -> Void = { VoiceReadyCue.play() },
         connection: @escaping @MainActor (@escaping @MainActor ([String: Any]) -> Void, @escaping @MainActor (String) -> Void) -> VoiceConnection = { VoiceLink(onEvent: $0, onClosed: $1) },
         time: VoiceClock = VoiceClock(),
         monotonicUptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         openingSpeech: OpeningSpeech = .system,
         recentAppAudio: @escaping @MainActor () async -> AppAudioContext? = { await AppAudioContext.recent() },
         codex: (any SubscriptionVoice)? = nil,
         storage: PokiStorage) {
        self.storage = storage
        self.bridge = VoiceBridge.saved(in: storage)
        self.clearTap = clearTap
        self.phoneTool = phoneTool
        self.phoneToolResult = phoneToolResult
        self.holdMicrophone = holdMicrophone
        self.readyCue = readyCue
        self.connection = connection
        self.time = time
        self.monotonicUptime = monotonicUptime
        self.openingSpeech = openingSpeech
        self.recentAppAudio = recentAppAudio
        self.hasSubscriptionBridge = codex != nil
        self.codex = codex ?? UnavailableSubscriptionVoice()
        // Poki in the background goes on with the talk (the owner, 2026-11-13): you speak to it from the
        // app you went to, and the Live Activity says what it is doing and carries End. In the foreground
        // silence stays open until the owner ends it; in the background it ends after `backgroundFollowUp`
        // of complete idle, and the wait for a server that says nothing is shorter there.
        lifecycleObservers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = true
                guard self.isOn else { return }
                if self.idle {
                    self.endIfDone()
                    return
                }
                guard self.answerDue || self.usesCodexLive && self.link != nil && !self.ready else { return }
                // What is still due is waited for, but not for ever: the wait for the server now has 30 s.
                self.lastActivity = self.time.now()
                if self.ready || self.usesCodexLive { self.watchForStall(session: self.session) }
            }
        })
        lifecycleObservers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = false
                self.keepOpen()
            }
        })
    }
    isolated deinit {
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private var holdingMicrophone = false {
        didSet { if holdingMicrophone != oldValue { holdMicrophone(holdingMicrophone) } }
    }

    /// On from the tap: while the key is exchanged and the connection opens (a second or two, longer
    /// while AirPods switch to their microphone) the button and the bar already show it, and a second
    /// tap ends it instead of starting another one.
    var isOn: Bool { liveCloseTimeout == nil && (link != nil || dictation != nil || openingDictation != nil || isConnecting) }
    private var isConnecting: Bool { if case .connecting = phase { return true }; return false }

    /// Voice can start: the OpenAI key on this iPhone (Realtime, no bridge), the Mac's voice bridge, or
    /// dictation into the chat with whichever model Poki uses.
    var canTalk: Bool { usesChatGPTSubscription || VoiceDirect.apiKey(in: storage) != nil || bridge != nil || VoiceDirect.canDictate(in: storage) }

    /// A live (Realtime) conversation can start: the OpenAI key on this iPhone or the voice bridge.
    /// Without one, voice is dictation into the message field, turn by turn.
    var canTalkLive: Bool { usesChatGPTSubscription || VoiceDirect.apiKey(in: storage) != nil || bridge != nil || rehearsing }

    var usesChatGPTSubscription: Bool { hasSubscriptionBridge && ModelKeys.selectedProvider(in: storage) == .chatgpt && ChatGPTAccount.isSignedIn(storage: storage) }

    /// Talk with Poki was asked for with no live voice (no OpenAI key, no voice bridge), from the message
    /// field's button, Poki's profile or `poki://voice`: the message field says what is missing, with
    /// the way to the key, and sets this back.
    var keyAsked = false

    /// A simulator's development build that asked for TalkRehearsal: talks connect to it, with no key.
    var rehearsing: Bool {
        #if DEBUG && targetEnvironment(simulator)
        TalkRehearsal.asked || MacForwardSimulatorSession.isActive
        #else
        false
        #endif
    }

    /// What the talk is doing, for its screens: nil while no talk is on and none has just failed.
    var talkState: TalkState? {
        #if DEBUG && targetEnvironment(simulator)
        if let staged { return staged }
        #endif
        switch phase {
        case .off: return nil
        case .lost(let why): return .failed(why)
        case .connecting: return isCapturingOpening ? .listening : .connecting
        case .listening: return interrupted ? .interrupted : .listening
        case .hearing: return interrupted ? .interrupted : .hearing
        case .thinking: return (calls.contains { $0.state == .running } || activeCodexTools > 0) ? .acting : .thinking
        case .speaking: return .speaking
        }
    }

    /// Puts away why the last talk ended, once it has been read.
    func dismissProblem() {
        needsChatGPTSignIn = false
        if case .lost = phase { phase = .off }
    }

    private func markInterrupted() {
        interrupted = true
        interruptedLapse?.cancel()
        interruptedLapse = Task { [weak self] in
            await self?.time.sleep(Self.interruptedShows)
            guard !Task.isCancelled else { return }
            self?.interrupted = false
        }
    }

    /// A live Realtime conversation is on (not the hold-to-dictate fallback).
    var isLive: Bool { link != nil }

    /// How voice runs now, for the settings screen.
    var route: String {
        if case .custom = VoiceDirect.account(in: storage) { return AppLocalization.text(LocalizedStringResource("\(VoiceDirect.settingsAccount(in: storage).name(in: storage)), straight from this iPhone")) }
        if VoiceDirect.apiKey(in: storage) != nil { return AppLocalization.text(LocalizedStringResource("Your OpenAI key, straight from this iPhone")) }
        if let bridge { return AppLocalization.text(LocalizedStringResource("Voice bridge at \(bridge.display)")) }
        if VoiceDirect.canDictate(in: storage) { return AppLocalization.text(LocalizedStringResource("Dictation to \(ModelKeys.selectedModelName(in: storage)); Poki reads the answer aloud")) }
        return AppLocalization.text(LocalizedStringResource("Not set up"))
    }

    private var dictation: Dictation?

    func setBridge(_ text: String) -> Bool {
        guard let bridge = VoiceBridge(text) else { return false }
        self.bridge = bridge
        VoiceBridge.setSaved(bridge, in: storage)
        return true
    }

    /// Takes the Mac voice bridge's address off this iPhone. A talk that runs through it ends first: its
    /// next step would go to the bridge.
    func removeBridge() {
        if isLive || isConnecting, VoiceDirect.apiKey(in: storage) == nil { stop() }
        bridge = nil
        VoiceBridge.setSaved(nil, in: storage)
    }

    /// `poki://voice` can come from any web page, message or app, so it only shows the Voice tab. A link
    /// never changes the voice bridge and never turns on the microphone: the person enters the address
    /// and taps Talk to Poki in the app.
    func open(_ url: URL) {
        let asked = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name)
        if !asked.isEmpty { log.add("voice", "a link asked for \(asked.joined(separator: ", ")); links only bring the chat to the front") }
    }

    #if DEBUG
    /// Development builds only: the `-pokiVoiceLink "poki://voice?bridge=<address>&test=1-20&muted=1"`
    /// launch argument, which only the Mac that installs and launches the build can pass. It may set the
    /// bridge and run silent test turns, which use no microphone.
    func openAtLaunch(_ url: URL) {
        if handleMacForwardLaunch(url) { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        if let address = value("bridge") { log.add("voice", setBridge(address) ? "bridge set at launch" : "the launch argument's bridge address was not valid") }
        if value("muted") == "1" { muted = true }
        if let test = value("test"), let range = Self.range(test) { Task { await runTest(range) } }
    }
    #endif

    /// The app's connection: OpenAI's Realtime API, or TalkRehearsal when a simulator build asked for it.
    static let connection: @MainActor (@escaping @MainActor ([String: Any]) -> Void, @escaping @MainActor (String) -> Void) -> VoiceConnection = { onEvent, onClosed in
        #if DEBUG && targetEnvironment(simulator)
        if MacForwardSimulatorSession.isActive { return MacForwardSimulatorSession.makeConnection(onEvent: onEvent, onClosed: onClosed) }
        if TalkRehearsal.asked { return TalkRehearsal(onEvent: onEvent, onClosed: onClosed) }
        #endif
        return VoiceLink(onEvent: onEvent, onClosed: onClosed)
    }

    private func waitForLiveClose() async {
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let registered = liveCloseWaiters.register(
                    id: waiterID,
                    continuation: continuation,
                    canWait: self.liveCloseTimeout != nil
                )
                if registered {
                    onAwaitingLiveClose?()
                } else {
                    continuation.resume()
                }
            }
        } onCancel: { [liveCloseWaiters] in
            liveCloseWaiters.resume(id: waiterID)
        }
    }

    @discardableResult
    func start(microphone: Bool = true, captureOpening: Bool = false,
               backgroundRecordingGrant grant: BackgroundRecordingGrant? = nil,
               presentSpeechPermission: SpeechPermissionPresenter = { request in await request() },
               onSessionClaimed: (@MainActor (Int) -> Bool)? = nil) async -> Int? {
        guard !Task.isCancelled else { return nil }
        var expectedSessionAfterClose: Int?
        if liveCloseTimeout != nil {
            expectedSessionAfterClose = session + 1
            await waitForLiveClose()
        }
        guard !Task.isCancelled, liveCloseTimeout == nil, !isOn else { return nil }
        if let expectedSessionAfterClose, session != expectedSessionAfterClose {
            return nil
        }
        let nextSession = session + 1
        if let onSessionClaimed, !onSessionClaimed(nextSession) {
            return nil
        }
        phase = .connecting
        needsChatGPTSignIn = false
        session = nextSession
        let number = session
        if let grant {
            backgroundRecordingGrant = (grant, number)
        }
        openingSpeechAuthorized = false
        func cancelClaimedSessionIfNeeded() -> Bool {
            guard Task.isCancelled else { return false }
            if number == session {
                if let grant, backgroundRecordingGrant?.grant.token == grant.token {
                    backgroundRecordingGrant = nil
                }
                if liveCloseTimeout == nil {
                    stop(ifOwningSession: number)
                }
            }
            return true
        }
        let context = microphone ? await recentAppAudio() : nil
        guard number == session else { return nil }
        if cancelClaimedSessionIfNeeded() { return nil }
        appAudio = context
        let account = VoiceDirect.account(in: storage)
        let key = VoiceDirect.apiKey(for: account, storage: storage)
        let wantsSubscription = usesChatGPTSubscription && microphone && !rehearsing
        let subscription = wantsSubscription && appAudio == nil
        let entryRoute = VoiceEntryRoute.resolve(
            usesChatGPTSubscription: usesChatGPTSubscription,
            directAccount: account,
            hasDirectKey: key != nil,
            hasBridge: bridge != nil,
            canDictate: VoiceDirect.canDictate(in: storage),
            microphone: microphone,
            hasAppAudio: appAudio != nil,
            chatProvider: ModelKeys.selectedProvider(in: storage),
            chatGPTSignedIn: ChatGPTAccount.isSignedIn(storage: storage),
            rehearsing: rehearsing
        )
        sessionEntryRoute = entryRoute
        sessionVoiceHost = entryRoute?.voiceHost
        sessionTurn = 0
        callActions.removeAll()
        if !subscription, key == nil, bridge == nil, !rehearsing {
            if VoiceDirect.canDictate(in: storage), microphone, appAudio == nil {
                await startDictation(session: number)
                guard number == session else { return nil }
                if cancelClaimedSessionIfNeeded() { return nil }
            } else {
                appAudio = nil
                setLost(wantsSubscription ? VoiceError.appAudioNeedsKeyOrBridge.words : VoiceError.noBridge.words, session: number)
            }
            return number
        }
        let bridge = self.bridge
        func configuration(macSnapshot: MacForwardSessionSnapshot) async throws -> VoiceBridge.Token {
            if rehearsing { return macForwardRehearsalToken(macTools: macSnapshot) }
            if subscription {
                usesCodexLive = true
                try await codex.prepare(onEvent: { [weak self] method, params in
                    self?.handleCodex(method, params: params, session: number)
                }, onTool: { [weak self] name, arguments in
                    guard let self, number == session, VoiceDirect.localTools.contains(name) else {
                        return ("This voice session has ended or cannot run that tool.", true, nil)
                    }
                    guard appAudio == nil else {
                        log.add("voice", "tool refused during media questions")
                        return (Self.mediaToolRefusal, true, nil)
                    }
                    if codexTurnCancelled {
                        return (Self.stoppedStep, true, nil)
                    }
                    switch codexTurnDisposition {
                    case .normal: break
                    case .nonOwner(let source):
                        return (source.refusal, true, nil)
                    case .noise:
                        return (VoiceBehaviorNotes.noiseStep, true, nil)
                    }
                    if actionGate == .paused {
                        trace("phone tool blocked while actions are paused: \(name)")
                        return (VoiceBehaviorNotes.pausedStep, true, nil)
                    }
                    nextCodexCallNumber += 1
                    let callID = "codex-\(number)-\(nextCodexCallNumber)"
                    let startMoment = time.moment()
                    var codexCall = VoiceCall(id: callID, name: name, arguments: arguments, session: number)
                    let actionIndex = recordActionStart(call: codexCall, actionHost: .phoneLocal, at: startMoment)
                    let turnForCall = clock.turn
                    let hadPriorEffective = clock.firstEffectiveAction != nil
                    let targetForCall = clock.target
                    guard Self.phoneTools.contains(name) else {
                        if goalTracker.activeGoal?.stopped == true {
                            return ("Blocked: goal was stopped by the user. Do not continue.", true, nil)
                        }
                        let answer = Self.localTool(name)
                        let endMoment = time.moment()
                        let obs = VoiceTurnTiming.observationSource(
                            name: name, actionHost: .phoneLocal, state: .done,
                            output: answer, hasScreen: false, usedLiveVision: false
                        )
                        let confirmed = VoiceTurnTiming.isTargetIndependentlyConfirmed(
                            name: name, actionHost: .phoneLocal, state: .done, output: answer,
                            observationSource: obs, target: targetForCall,
                            effective: false, hasPriorEffectiveAction: hadPriorEffective
                        )
                        let timing = VoiceCallTiming(
                            actionIndex: actionIndex, actionHost: .phoneLocal, observationSource: obs,
                            dispatchMoment: startMoment, endMoment: endMoment,
                            hostDurationMS: VoiceTurnTiming.elapsedMS(from: startMoment, to: endMoment),
                            bridgeMS: nil, roundtripMS: nil, effective: false, confirmed: confirmed
                        )
                        recordActionEnd(call: codexCall, state: .done, timing: timing)
                        recordResultDelivered(call: codexCall, at: endMoment)
                        return (answer, false, nil)
                    }
                    let binding = goalTracker.resolveBinding(
                        delegationID: nil,
                        responseID: nil,
                        speechItemID: activeCodexPartialItemID,
                        defaultSource: defaultUtteranceSource
                    )
                    codexCall.speechItem = activeCodexPartialItemID
                    codexCall.goalID = binding.goalID
                    codexCall.goalRevision = binding.revision
                    codexCall.utteranceSource = binding.source
                    let proposal = VoiceToolProposal(
                        call: codexCall,
                        goalID: binding.goalID,
                        goalRevision: binding.revision,
                        source: binding.source,
                        awaitingUtteranceTranscript: binding.awaitingTranscript
                    )
                    switch goalTracker.admit(proposal, session: number) {
                    case .allow:
                        break
                    case .deny(let reason, let code, let goalID, let revision):
                        log.add("voice", "goal gate denied codex \(name) (\(callID), goal \(goalID?.rawValue ?? "none") r\(revision ?? 0)): \(code.rawValue)")
                        return (reason, true, nil)
                    }
                    openingCapture?.audio.markPhoneActionStarted(session: number)
                    let operation = PhoneOperationCancellation()
                    livePhoneOperations[callID] = operation
                    activeCodexTools += 1
                    lastActivity = time.now()
                    keepOpen()
                    if phase != .speaking && phase != .hearing { phase = .thinking }
                    defer {
                        livePhoneOperations.removeValue(forKey: callID)
                        if number == session {
                            activeCodexTools = max(0, activeCodexTools - 1)
                            lastActivity = time.now()
                            if phase == .thinking, !answerDue { phase = .listening }
                            endIfDone()
                        }
                    }
                    var result = await runPhoneToolResult(name, arguments: arguments, cancellation: operation)
                    if result.screenshotIsStale || Self.isStaleFromTimestamps(result) {
                        result.screen = nil
                        result.evidenceID = nil
                        for _ in 0..<Self.maxStaleReobservations where number == session {
                            let fresh = await runPhoneToolResult("look", arguments: "{}", cancellation: operation)
                            if !fresh.failed, !fresh.screenshotIsStale, !Self.isStaleFromTimestamps(fresh, against: result.actionFinishedAt),
                               let screen = fresh.screen, !screen.isEmpty {
                                result.screen = screen
                                result.screenshotIsStale = false
                                break
                            }
                        }
                        if result.screen == nil {
                            result.text += Self.screenFailureNote("Screenshot unavailable", reason: "stale pre-action screenshot rejected")
                        }
                    }
                    if number == session {
                        let endMoment = time.moment()
                        let sameTurn = clock.turn == turnForCall
                        let resolvedTarget = sameTurn ? (clock.target ?? targetForCall) : targetForCall
                        let resolvedHadPriorEffective = sameTurn ? (hadPriorEffective || clock.firstEffectiveAction != nil) : hadPriorEffective
                        let state: VoiceCall.State = result.failed ? .failed : .done
                        _ = goalTracker.recordStepFinished(callID: callID, state: state, output: result.text)
                        let obs = VoiceTurnTiming.observationSource(
                            name: name, actionHost: .phoneLocal, state: state,
                            output: result.text, hasScreen: result.screen != nil, usedLiveVision: false
                        )
                        let effective = VoiceTurnTiming.didTakeEffect(
                            name: name, arguments: arguments, actionHost: .phoneLocal,
                            state: state, output: result.text
                        )
                        let confirmed = VoiceTurnTiming.isTargetIndependentlyConfirmed(
                            name: name, actionHost: .phoneLocal, state: state, output: result.text,
                            observationSource: obs, target: resolvedTarget,
                            effective: effective, hasPriorEffectiveAction: resolvedHadPriorEffective
                        )
                        let timing = VoiceCallTiming(
                            actionIndex: actionIndex, actionHost: .phoneLocal, observationSource: obs,
                            dispatchMoment: startMoment, endMoment: endMoment,
                            hostDurationMS: VoiceTurnTiming.elapsedMS(from: startMoment, to: endMoment),
                            bridgeMS: nil, roundtripMS: nil, effective: effective, confirmed: confirmed
                        )
                        recordActionEnd(call: codexCall, state: state, timing: timing)
                        recordResultDelivered(call: codexCall, at: endMoment)
                    }
                    return (result.text, result.failed, result.screen)
                })
                return VoiceBridge.Token(value: nil, model: CodexVoice.model, local_tools: [], live: true)
            }
            if let key, let account {
                let model = ModelCatalog.voiceModelID(for: account, storage: storage)
                if microphone, account == .openai, model.hasPrefix("gpt-live-") {
                    return VoiceBridge.Token(value: nil, model: model, local_tools: VoiceDirect.localTools + macSnapshot.registeredToolNames, live: true)
                }
                return try await VoiceDirect.token(apiKey: key, account: account, storage: storage, macTools: macSnapshot)
            }
            guard let bridge else { throw VoiceError.noBridge }
            return try await bridge.token(preferLive: microphone)
        }
        func resolveStartupMode(for token: VoiceBridge.Token?) -> VoiceStartupMode {
            if rehearsing { return .rehearsal }
            if subscription { return .codexLive }
            if let account, key != nil {
                let live = token?.live ?? (microphone && account == .openai && ModelCatalog.voiceModelID(for: account, storage: storage).hasPrefix("gpt-live-"))
                return live ? .liveDirect : .realtimeDirect
            }
            return token?.live == true ? .liveBridge : .realtimeBridge
        }
        func resolveStartupTemplateVersion(for mode: VoiceStartupMode, token: VoiceBridge.Token?) -> String {
            switch mode {
            case .realtimeDirect, .liveDirect, .codexLive, .rehearsal, .dictation:
                return VoiceBehaviorSpec.version
            case .realtimeBridge, .liveBridge:
                return token?.templateVersion ?? "unknown"
            }
        }
        let initialMode = resolveStartupMode(for: nil)
        startupMode = initialMode
        startupTemplateVersion = resolveStartupTemplateVersion(for: initialMode, token: nil)
        func makeLink(attempt: Int, direct: Bool, activate: Bool = true) -> VoiceConnection {
            let link = connection({ [weak self] event in
                guard !subscription, let self, self.session == number, self.connectionAttempt == attempt else { return }
                self.handle(event, session: number)
            }, { [weak self] reason in
                guard let self, self.session == number, self.connectionAttempt == attempt else { return }
                self.closed(reason, session: number)
            })
            if activate {
                connectionAttempt = attempt
                self.link = link
            }
            log.add("voice", "session \(number) connection \(attempt): connection opening, excludes VPN interfaces: \(direct)")
            if microphone {
                link.diagnose { [log] line in log.add("voice", "session \(number) connection \(attempt): \(line)") }
            }
            return link
        }
        func recordStartupConfiguration(_ token: VoiceBridge.Token, macSnapshot: MacForwardSessionSnapshot) {
            macForward.activateSession(macSnapshot)
            usesLive = token.live == true
            localTools = Set(token.local_tools)
            let mode = resolveStartupMode(for: token)
            let templateVersion = resolveStartupTemplateVersion(for: mode, token: token)
            startupMode = mode
            startupTemplateVersion = templateVersion
            log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: templateVersion, mode: mode, commitState: rehearsing ? .queued : .submitted))
        }
        func connect(_ link: VoiceConnection, _ token: VoiceBridge.Token, macSnapshot: MacForwardSessionSnapshot, direct: Bool) async throws {
            recordStartupConfiguration(token, macSnapshot: macSnapshot)
            if subscription {
                try await link.connectLive(microphone: microphone, direct: direct) { sdp in
                    try await codex.start(offer: sdp)
                }
            } else if usesLive {
                if let key { liveScreenDescription = { try await VoiceDirect.describeLiveScreen($0, apiKey: key) } }
                else { liveScreenDescription = bridge?.liveScreenReader }
                try await link.connectLive(microphone: microphone, direct: direct) { sdp in
                    if let key {
                        return try await VoiceDirect.exchangeLiveOffer(sdp, model: token.model, apiKey: key,
                                                                       storage: storage, macTools: macSnapshot)
                    }
                    guard let bridge else { throw VoiceError.noBridge }
                    let answer = try await bridge.exchangeLiveOffer(sdp)
                    if let reported = answer.templateVersion {
                        self.startupTemplateVersion = reported
                    }
                    return answer.sdp
                }
            } else {
                guard let secret = token.value else { throw VoiceError.noBridge }
                try await link.connect(secret: secret, base: token.base.flatMap { URL(string: $0) }, microphone: microphone, direct: direct)
            }
        }
        do {
            let openingLink = captureOpening && microphone ? makeLink(attempt: 1, direct: false) : nil
            if let openingLink {
                let captureStarted = time.now()
                holdingMicrophone = true
                openingCapture = try openingLink.startOpeningCapture(session: number)
                if let grant, backgroundRecordingGrant?.grant.token == grant.token {
                    openingCapture?.audio.setBackgroundRecordingGrant(grant)
                }
                if openingCapture != nil {
                    let firstTimeAuth = openingSpeech.authorizationStatus() == .notDetermined
                    let authStart = time.now()
                    let authorized = await openingSpeech.authorize(present: presentSpeechPermission)
                    guard number == session else { return nil }
                    if cancelClaimedSessionIfNeeded() { return nil }
                    let authMS = max(0, Int(time.now().timeIntervalSince(authStart) * 1000))
                    openingTiming = (captureStarted, firstTimeAuth, authMS, nil, false)
                    openingSpeechAuthorized = authorized
                }
            }
            // The two Realtime paths share one Mac tool list for this voice session.
            let macSnapshot = await macForward.discoverSession(storage: storage)
            guard number == session else { return nil }
            if cancelClaimedSessionIfNeeded() { return nil }
            let token = try await configuration(macSnapshot: macSnapshot)
            // Ended (End, or the button again) while the key was exchanged.
            guard number == session else { return nil }
            if cancelClaimedSessionIfNeeded() { return nil }
            recordEntrySelected(route: entryRoute, token: token, directAccount: (!subscription && key != nil) ? account : nil, subscription: subscription)
            transcript = ("voice-\(UUID().uuidString.prefix(8).lowercased())", Date(), lines.count)
            if microphone { holdingMicrophone = true }
            if subscription {
                lastActivity = time.now()
                watchForStall(session: number)
            }
            let first = openingLink ?? makeLink(attempt: 1, direct: false)
            if !subscription, !rehearsing, account == nil || account == .openai, token.isOpenAIRealtime {
                let race = VoiceConnectionRace(first: first)
                connectionRace = race
                connectionAttempt = nil
                link = nil
                defer { if connectionRace === race { connectionRace = nil } }
                try await race.run(time: time) { [self] direct in
                    let candidate: VoiceConnection
                    let ticket: VoiceBridge.Token
                    if direct {
                        candidate = makeLink(attempt: 2, direct: true, activate: false)
                        race.addDirect(candidate)
                        candidate.useOpeningCapture(openingCapture)
                        ticket = try await configuration(macSnapshot: macSnapshot)
                    } else {
                        candidate = first
                        ticket = token
                    }
                    try Task.checkCancellation()
                    guard ticket.isOpenAIRealtime, let secret = ticket.value else { throw VoiceError.noBridge }
                    try await candidate.connectRealtime(secret: secret, base: ticket.base.flatMap(URL.init(string:)),
                                                        microphone: microphone, direct: direct) { [self] in
                        try race.select(direct: direct)
                        link = candidate
                        connectionAttempt = direct ? 2 : 1
                        recordStartupConfiguration(ticket, macSnapshot: macSnapshot)
                        candidate.setRemoteVolume(muted ? 0 : 1)
                    }
                }
            } else {
                do {
                    try await connect(first, token, macSnapshot: macSnapshot, direct: false)
                } catch VoiceError.noPath {
                    // No path opened: once more, off VPN interfaces (Poki's loopback, a proxy
                    // app) and with a fresh key, before telling the owner.
                    guard number == session else { return nil }
                    if cancelClaimedSessionIfNeeded() { return nil }
                    closeConnection("network path failed; retrying without VPN interfaces")
                    ready = false
                    phase = .connecting
                    if subscription { codex.stop() }
                    let retryToken = try await configuration(macSnapshot: macSnapshot)
                    guard number == session else { return nil }
                    if cancelClaimedSessionIfNeeded() { return nil }
                    let second = makeLink(attempt: 2, direct: true)
                    second.useOpeningCapture(openingCapture)
                    try await connect(second, retryToken, macSnapshot: macSnapshot, direct: true)
                }
            }
            guard number == session, liveCloseTimeout == nil, let link else { return nil }
            if cancelClaimedSessionIfNeeded() { return nil }
            connectionOpen = true
            if var timing = openingTiming {
                timing.connectedMS = max(0, Int(time.now().timeIntervalSince(timing.started) * 1000))
                openingTiming = timing
            }
            trace("connection open")
            let wasConnecting = !ready
            if subscription {
                if !ready, let mode = startupMode {
                    log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: startupTemplateVersion ?? "unknown", mode: mode, commitState: .confirmed))
                }
                ready = true
                phase = .listening
            }
            if !sendOpeningAudioIfReady() {
                if !waitsForOpeningDictation { await openingDictation?.value }
                return number
            }
            lastActivity = time.now()
            if subscription {
                if wasConnecting && holdingMicrophone && openingCapture == nil { readyCue() }
                endIfDone()
            }
            watchForStall(session: number)
            link.setRemoteVolume(muted || quietMode || liveSpeechStopped ? 0 : 1)
            if usesLive { watchLivePlayback(link, session: number) }
            return number
        } catch {
            // Ended while connecting: stop() already put everything back.
            guard number == session, liveCloseTimeout == nil else { return nil }
            if Task.isCancelled || error is CancellationError {
                if let grant, backgroundRecordingGrant?.grant.token == grant.token {
                    backgroundRecordingGrant = nil
                }
                stop(ifOwningSession: number)
                return nil
            }
            let errorCode = Self.startupErrorCode(for: error)
            if let mode = startupMode, !ready {
                log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: startupTemplateVersion ?? "unknown", mode: mode, commitState: .failed, errorCode: errorCode))
            }
            startupMode = nil
            startupTemplateVersion = nil
            log.add("voice", "could not connect: \(errorCode)")
            if startOpeningDictation() {
                // Return control to Shortcuts so the owner can run Poki Anytime again.
                if !waitsForOpeningDictation { await openingDictation?.value }
                return number
            }
            transcript = nil
            appAudio = nil
            _ = releaseOpeningCapture(session: number)
            if subscription {
                endSession()
            } else {
                closeConnection("could not connect")
                holdingMicrophone = false
            }
            setLost(captureOpening ? Self.openingAudioUnsent : VoiceError.reason(for: error), session: number)
            needsChatGPTSignIn = error as? CodexVoice.Failure == .signIn
            return number
        }
    }

    private static var openingAudioUnsent: String {
        AppLocalization.text(LocalizedStringResource("The opening recording didn’t go through.", table: "Entry"))
    }

    private static var openingSpeechUnavailable: String {
        AppLocalization.text(LocalizedStringResource("Voice couldn’t connect, and I couldn’t turn the recording into text.", table: "Entry"))
    }

    private static var openingUncertainAfterAction: String {
        AppLocalization.text(LocalizedStringResource("Connection lost after Poki started working. Nothing was sent again. Check whether the rest of what you said went through.", table: "Entry"))
    }

    private static var openingUncertainEarlierPart: String {
        AppLocalization.text(LocalizedStringResource("Connection lost after Poki started working. Only the unsent end will be sent as text. Check whether the earlier part was already handled.", table: "Entry"))
    }

    private func sendOpeningAudioIfReady() -> Bool {
        guard ready, connectionOpen, let capture = openingCapture else { return true }
        if capture.audio.allowSending(session: session) {
            if var timing = openingTiming, !timing.logged {
                timing.logged = true
                openingTiming = timing
                let mode = timing.firstTimeAuth ? "first-time-auth" : "pre-authorized"
                let readyMS = max(0, Int(time.now().timeIntervalSince(timing.started) * 1000))
                let connectMS = timing.connectedMS ?? readyMS
                trace("opening timing (\(mode)): auth \(timing.authMS) ms, connect \(connectMS) ms, ready \(readyMS) ms")
            }
            return true
        }
        if startOpeningDictation() { return false }
        let number = session
        transcript = nil
        _ = releaseOpeningCapture(session: number)
        endVoiceConnection()
        session += 1
        setLost(Self.openingAudioUnsent, session: number)
        return false
    }

    @discardableResult
    private func startOpeningDictation() -> Bool {
        let number = session
        guard appAudio == nil,
              let capture = openingCapture,
              let outcome = capture.audio.prepareForOwnerDictation(session: number) else { return false }
        let plan: OpeningVoiceAudio.RecoveryPlan
        switch outcome {
        case .confirmed:
            return false
        case .uncertainPrefixUsed:
            trace("voice connection lost after work started without server audio position")
            endSession()
            session += 1
            let note = Self.openingUncertainAfterAction
            setLost(note, session: number)
            lines.append(VoiceLine(role: .note, text: note))
            endTranscript()
            return true
        case .dictation(let recoveryPlan):
            plan = recoveryPlan
        }
        if plan.kind == .fullOpening {
            for call in calls where call.session == number && call.state == .running && !startedCallIDs.contains(call.id) {
                abortedOpeningCallIDs.insert(call.id)
            }
        }
        let authorized = openingSpeechAuthorized
        trace("voice connection failed before confirmed use of opening audio")
        closeConnection("switching to on-device dictation")
        endVoiceConnection()
        if plan.hasUncertainEarlierAudio {
            lines.append(VoiceLine(role: .note, text: Self.openingUncertainEarlierPart))
            endTranscript()
        } else {
            transcript = nil
        }
        guard authorized else {
            _ = releaseOpeningCapture(session: number, forDictation: false)
            setLost(Self.openingSpeechUnavailable, session: number)
            openingDictation = Task { [weak self] in
                guard let self else { return }
                defer {
                    if session == number { openingDictation = nil }
                }
                await openingSpeech.announce(Self.openingSpeechUnavailable)
                if session == number { setLost(Self.openingSpeechUnavailable, session: number) }
            }
            return true
        }
        phase = .listening
        waitsForOpeningDictation = true
        let fallbackRoute = VoiceEntryRoute.dictationRoute(
            chatProvider: ModelKeys.selectedProvider(in: storage),
            chatGPTSignedIn: ChatGPTAccount.isSignedIn(storage: storage)
        )
        sessionEntryRoute = fallbackRoute
        sessionVoiceHost = fallbackRoute.voiceHost
        emitTiming("entry_selected", at: time.moment(), turn: 0, fields: [
            ("entry_route", fallbackRoute.rawValue),
            ("voice_host", fallbackRoute.voiceHost.rawValue),
            ("default_action_host", VoiceActionHost.phoneLocal.rawValue),
            ("transport", (fallbackRoute == .chatgptResponses ? VoiceSessionTransport.responses : .dictation).rawValue),
            ("provider", ModelKeys.selectedProvider(in: storage).rawValue),
            ("fallback", "opening_dictation"),
        ])
        openingDictation = Task { [weak self] in
            guard let self else { return }
            defer {
                if session == number {
                    openingDictation = nil
                    waitsForOpeningDictation = false
                }
            }
            let deadline = Task { [time, weak audio = capture.audio] in
                await time.sleep(.seconds(45))
                guard !Task.isCancelled else { return }
                audio?.finishForDictation(session: number, discard: true)
            }
            for await _ in plan.finished {}
            deadline.cancel()
            guard session == number, !Task.isCancelled else { return }
            waitsForOpeningDictation = false
            let audio = releaseOpeningCapture(session: number, forDictation: true)
            phase = .thinking
            beginTurn(at: time.moment())
            let text: String?
            if let audio { text = try? await openingSpeech.transcribe(audio) }
            else { text = nil }
            guard session == number, !Task.isCancelled else { return }
            if let text, !text.isEmpty,
               hasPendingOnDeviceApproval,
               VoiceTaskRelationClassifier.isSpokenAffirmation(text) {
                let notice = AppLocalization.text(LocalizedStringResource("An approval is waiting for you."))
                lines.append(VoiceLine(role: .note, text: notice))
                log.add("voice", "opening dictation refused spoken confirmation while on-device approval waits")
                await openingSpeech.announce(notice)
                if session == number { phase = .off }
            } else if let text, !text.isEmpty, openingSpeech.sendText(text) {
                recordHeard(at: time.moment(), transcript: text)
                let notice = plan.hasUncertainEarlierAudio
                    ? Self.openingUncertainEarlierPart
                    : AppLocalization.text(LocalizedStringResource("Voice couldn’t connect. I’ll handle this as text.", table: "Entry"))
                await openingSpeech.announce(notice)
                if session == number { phase = .off }
            } else {
                let why = text?.isEmpty == false ? Self.openingAudioUnsent : Self.openingSpeechUnavailable
                setLost(why, session: number)
                await openingSpeech.announce(why)
                if session == number { setLost(why, session: number) }
            }
        }
        return true
    }

    /// Poki Anytime runs again after the owner finishes speaking. The separate End control
    /// continues to cancel the recording without submitting a task.
    func finishOpeningDictation() -> Bool {
        guard waitsForOpeningDictation,
              openingCapture?.audio.finishForDictation(session: session) == true else { return false }
        waitsForOpeningDictation = false
        return true
    }

    @discardableResult
    private func releaseOpeningCapture(session number: Int, forDictation: Bool = false) -> AVAudioPCMBuffer? {
        guard number == session, let capture = openingCapture else { return nil }
        openingCapture = nil
        let audio = capture.audio.stopCapture(session: number, forDictation: forDictation)
        holdingMicrophone = false
        return audio
    }

    private func trace(_ event: String) {
        guard let attempt = connectionAttempt else { return }
        log.add("voice", "session \(session) connection \(attempt): \(event)")
    }

    private func closeConnection(_ reason: String) {
        connectionRace?.cancel()
        connectionRace = nil
        guard let link, let attempt = connectionAttempt else { return }
        trace("connection closing: \(reason)")
        connectionAttempt = nil
        connectionOpen = false
        self.link = nil
        link.close()
        log.add("voice", "session \(session) connection \(attempt): connection closed")
    }

    private func saveTranscript() {
        guard let transcript, lines.count >= transcript.from else { return }
        SessionStore.shared.save(voice: transcript.id, started: transcript.started, lines: Array(lines[transcript.from...]), live: link != nil)
    }

    /// The chat the conversation was held in (Poki's chat): when it ends, what was said and done goes
    /// into that chat's history, where it stays, instead of a separate row that the next conversation
    /// or a relaunch would take off the screen.
    var onConversationEnded: (@MainActor (_ lines: [VoiceLine], _ started: Date) -> Void)?

    private func endTranscript() {
        guard let ended = transcript else { return }
        saveTranscript()
        transcript = nil
        let said = lines.count >= ended.from ? Array(lines[ended.from...]) : []
        guard let onConversationEnded, !said.isEmpty else { return }
        onConversationEnded(said, ended.started)
        // Now in the chat's own session: the voice row (kept while it ran, in case Poki closed) goes.
        SessionStore.shared.delete(ended.id)
        lines.removeAll()
    }

    /// Ends the conversation only if the caller still owns the active session.
    func stop(ifOwningSession expectedSession: Int) {
        guard expectedSession == session else { return }
        stop()
    }

    /// Ends the conversation. Calls already running keep running; the next session hears how they ended.
    func stop() {
        guard liveCloseTimeout == nil else { return }
        releaseOpeningCapture(session: session)
        if let dictation {
            dictation.cancel()
            self.dictation = nil
        }
        if usesLive, !usesCodexLive, ready, let link {
            ready = false
            keepOpen()
            stallWatch?.cancel()
            livePlayback?.cancel()
            link.setRemoteVolume(0)
            phase = .off
            liveCloseTimeout = Task { [weak self, time] in
                await time.sleep(.seconds(3))
                guard !Task.isCancelled else { return }
                self?.finishLiveClose("timed out waiting for session.closed")
            }
            if !link.send(["type": "session.close"]) {
                finishLiveClose("could not send session.close")
            }
            return
        }
        finishStop()
    }

    private func finishLiveClose(_ reason: String, confirmed: Bool = false) {
        logLiveClose(reason, confirmed: confirmed)
        finishStop()
    }

    private func logLiveClose(_ reason: String, confirmed: Bool) {
        let usage = liveUsageSeconds.map { "\($0) s" } ?? "unavailable"
        log.add("voice", "Live finalization \(confirmed ? "confirmed" : "unconfirmed") (\(reason)), usage: \(usage)")
    }

    private func finishStop() {
        endSession()
        goalTracker.conversationStopped()
        // A start still connecting sees this and stops where it is.
        session += 1
        phase = .off
        endTranscript()
    }

    /// Drops the connection and the state of its turns; calls already running keep running. The lines of
    /// the conversation are kept for one opened soon after, before the chat takes them.
    private func endSession() {
        if backgroundRecordingGrant?.session == session {
            backgroundRecordingGrant = nil
        }
        releaseOpeningCapture(session: session)
        openingDictation?.cancel()
        openingDictation = nil
        waitsForOpeningDictation = false
        startedCallIDs.removeAll()
        abortedOpeningCallIDs.removeAll()
        endVoiceConnection()
        holdingMicrophone = false
    }

    private func endVoiceConnection() {
        if usesCodexLive {
            codex.stop()
            usesCodexLive = false
        }
        codexBackendBusy = false
        clearCodexHandoff()
        activeCodexTools = 0
        keepOpen()
        openingTiming = nil
        livePlayback?.cancel()
        livePlayback = nil
        loggedLiveInputDuringPlayback = false
        liveCaptions.removeAll()
        liveSpeechStopped = false
        liveDelegations.removeAll()
        liveHasCancellation = false
        liveCallerSpeech = LiveCallerSpeech()
        actionGate = .active
        quietMode = false
        realtimeTurnDisposition = .normal
        codexTurnDisposition = .normal
        codexTurnCancelled = false
        blockedRealtimeResponseID = nil
        cancelNextRealtimeResponse = false
        realtimeResponseIsToolContinuation = false
        dictationDraftLine = false
        liveUsageSeconds = nil
        liveScreenDescription = nil
        liveResultReceipts.removeAll()
        liveContinuationAfter = nil
        liveAwaitingPlayback = false
        interruptedLapse?.cancel()
        interrupted = false
        stallWatch?.cancel()
        stallWatch = nil
        if appAudio != nil {
            lastEnd = nil
            lastLines = []
        } else if ready || liveCloseTimeout != nil, let from = transcript?.from {
            let said = lines[min(from, lines.count)...].filter { $0.role == .you || $0.role == .poki }
            if !said.isEmpty {
                lastEnd = time.now()
                lastLines = said
            }
        }
        liveCloseTimeout?.cancel()
        liveCloseTimeout = nil
        liveCloseWaiters.resumeAll()
        closeConnection("session ended")
        if ready || !calls.isEmpty { hadPriorSession = true }
        hasUserTurnInSession = false
        cancelAllObservationRetries()
        pendingObservationEvents.removeAll()
        latestShownObservation = nil
        startupMode = nil
        startupTemplateVersion = nil
        usesLive = false
        appAudio = nil
        screenItem = nil
        ready = false
        activeResponse = nil
        wantsResponse = false
        manualRealtimeTurns = false
        pendingRealtimeTurns = 0
        committedRealtimeItems.removeAll()
        goalTracker.sessionEnded()
        activeCodexPartialItemID = nil
        activeLivePartialItemID = nil
        deferredTranscriptResponse = false
        awaitingAnswer = false
        requestedAnswer = nil
        callActions.removeAll()
    }

    /// Something is still to be said or done: an answer is expected, being given or about to be asked for,
    /// the person is speaking, or a step is running.
    /// Poki is still on the person's request: it thinks, runs a step, owes an answer or is saying it,
    /// or the person is still speaking. The Live Activity finishes a talk's run of steps when this turns
    /// false, not by a guess at a pause (ESP-954).
    var midTurn: Bool { isOn && (answerDue || phase == .thinking) }

    /// A confirmed Codex backend turn or local phone tool is running.
    private var codexBusy: Bool { codexBackendBusy || activeCodexTools > 0 }

    /// Confirmed Codex work, or a freshly requested handoff awaiting `turnStarted`.
    private var codexWorkPending: Bool { codexBusy || codexHandoffPending }

    private var answerDue: Bool {
        awaitingAnswer || liveAwaitingPlayback || !liveResultReceipts.isEmpty || !observationRetries.isEmpty
            || !pendingObservationEvents.isEmpty
            || activeResponse != nil || wantsResponse || pendingRealtimeTurns > 0
            || phase == .hearing || phase == .speaking || calls.contains { $0.state == .running } || codexWorkPending
    }

    /// The server owes something: the end of the person's speech, an answer, the end of the audio. A step
    /// that is running is not the server's to answer for, and it has its own time limits.
    /// An unconfirmed `handoff_request` must not suppress server stall detection before `turnStarted`.
    private var waitingOnServer: Bool {
        !ready || (awaitingAnswer || liveAwaitingPlayback || !liveResultReceipts.isEmpty || activeResponse != nil || wantsResponse
            || !pendingObservationEvents.isEmpty || pendingRealtimeTurns > 0 || phase == .hearing || phase == .speaking)
            && !calls.contains { $0.state == .running } && !codexBusy
    }

    /// Ends the conversation when the server owes something and has said nothing for `stall` (30 s in the
    /// background). A lost event, or an error that names no request, would otherwise leave the microphone on.
    private func watchForStall(session number: Int) {
        stallWatch?.cancel()
        stallWatch = Task { [weak self, time] in
            var wait = self?.stallLeft() ?? .zero
            while true {
                await time.sleep(wait)
                guard !Task.isCancelled, let self, number == session, isOn else { return }
                let left = stallLeft()
                if left > .zero { wait = left; continue }
                if waitingOnServer {
                    log.add("voice", "the server said nothing for \(inBackground ? Self.backgroundStall : Self.stall) while Poki waited on it: conversation ended")
                    lines.append(VoiceLine(role: .note, text: AppLocalization.text(LocalizedStringResource("The server did not answer. The talk ended."))))
                    if !startOpeningDictation() { stop() }
                    return
                }
                wait = inBackground ? Self.backgroundStall : Self.stall
            }
        }
    }

    /// How much longer the wait for the server may last, counted from the last activity.
    private func stallLeft() -> Duration {
        let limit = inBackground ? Self.backgroundStall : Self.stall
        let passed = time.now().timeIntervalSince(lastActivity)
        return max(.zero, limit - .seconds(passed))
    }

    /// The answer has played and nothing it asked for is still running or still to be said.
    private var idle: Bool { link != nil && ready && !answerDue }

    /// In the background, once completely idle, the conversation waits `backgroundFollowUp` for the person
    /// to go on; if nobody speaks it ends and lets go of the microphone. In the foreground, silence stays open.
    private func endIfDone() {
        guard inBackground, idle, endWindow == nil else { return }
        let number = session
        let openingDelay = openingCapture?.audio.bufferedDuration ?? .zero
        endWindow = Task { [weak self, time] in
            await time.sleep(Self.backgroundFollowUp + openingDelay)
            guard let self, !Task.isCancelled, number == session else { return }
            endWindow = nil
            guard inBackground, idle else { return }
            log.add("voice", "nobody spoke for \(Self.backgroundFollowUp) in the background while idle: conversation ended")
            stop()
        }
    }

    private func keepOpen() {
        endWindow?.cancel()
        endWindow = nil
    }

    private func watchLivePlayback(_ link: VoiceConnection, session number: Int) {
        livePlayback = Task { [weak self] in
            var quiet = 0
            var audible = false
            var suppressedWhileHearing = 0
            while !Task.isCancelled {
                let playing = await link.hasRemoteSpeech()
                guard let self, number == session, !Task.isCancelled else { return }
                let suppressHearingDrain = usesCodexLive && phase == .hearing && audible && suppressedWhileHearing < 3
                if ready && playing && !liveSpeechStopped && !quietMode && !suppressHearingDrain {
                    if !audible {
                        loggedLiveInputDuringPlayback = false
                        trace("reply playback started (remote audio level)")
                        openingCapture?.audio.markRemoteReplied(session: number)
                        audible = true
                    }
                    quiet = 0
                    suppressedWhileHearing = 0
                    keepOpen()
                    let spokenAt = time.moment()
                    lastActivity = spokenAt.date
                    phase = .speaking
                    if usesCodexLive, awaitingAnswer {
                        awaitingAnswer = false
                        recordSpokenAnswer(at: spokenAt)
                    }
                    if liveAwaitingPlayback, !awaitingAnswer, activeResponse == nil {
                        liveAwaitingPlayback = false
                        recordSpokenAnswer(at: spokenAt)
                    }
                } else if suppressHearingDrain {
                    if playing {
                        quiet = 0
                        suppressedWhileHearing += 1
                    } else {
                        quiet += 1
                        if quiet >= 3 {
                            trace("reply playback went quiet (remote audio level)")
                            audible = false
                            quiet = 0
                            suppressedWhileHearing = 0
                        }
                    }
                } else if phase == .speaking || audible {
                    quiet += 1
                    if quiet >= 3 {
                        if audible {
                            trace("reply playback went quiet (remote audio level)")
                            audible = false
                        }
                        quiet = 0
                        suppressedWhileHearing = 0
                        if phase == .speaking {
                            let working = awaitingAnswer || liveAwaitingPlayback || activeResponse != nil
                                || calls.contains { $0.state == .running } || codexWorkPending
                            phase = working ? .thinking : .listening
                            endIfDone()
                        }
                    }
                } else {
                    quiet = 0
                    suppressedWhileHearing = 0
                }
                await time.sleep(.milliseconds(160))
            }
        }
    }

    /// A conversation opened soon after the last one hears what was said last, so it goes on from there.
    private func carryOver(_ link: VoiceConnection) {
        guard let lastEnd, time.now().timeIntervalSince(lastEnd) < Self.carryOver else { return }
        let turns = lastLines.suffix(Self.carriedLines)
        if usesLive {
            link.send(note(liveCarryOver(turns)))
            return
        }
        let said = turns.map { "\($0.role == .you ? "User" : "Poki"): \($0.text)" }.joined(separator: "\n")
        link.send(note("This continues a conversation from a few minutes ago. What was said, oldest first. Use it only as context for what the user says next; do not answer or repeat it.\n" + said))
    }

    private func liveCarryOver(_ turns: ArraySlice<VoiceLine>) -> String {
        let header = "Recent conversation for context only. Do not repeat prior actions or answers."
        var available = Self.liveNoteByteLimit - header.utf8.count
        // Preserve the latest request even when Poki's reply is long.
        var priority = [turns.lastIndex { $0.role == .you }, turns.indices.last].compactMap { $0 }
        if priority.count == 2 && priority[0] == priority[1] { priority.removeLast() }
        func label(for index: Int) -> String { turns[index].role == .you ? "\nUser: " : "\nPoki: " }
        let replyBytes = priority.dropFirst().first.map { label(for: $0).utf8.count + turns[$0].text.utf8.count } ?? 0
        let replyReserve = min(available / 2, replyBytes)
        var kept: [Int: String] = [:]
        for (position, index) in priority.enumerated() {
            let prefix = label(for: index)
            let limit = available - prefix.utf8.count - (position == 0 ? replyReserve : 0)
            let line = prefix + Self.liveExcerpt(turns[index].text, bytes: limit)
            kept[index] = line
            available -= line.utf8.count
        }
        for index in turns.indices.reversed() where kept[index] == nil {
            let line = label(for: index) + turns[index].text
            guard line.utf8.count <= available else { continue }
            kept[index] = line
            available -= line.utf8.count
        }
        return header + turns.indices.compactMap { kept[$0] }.joined()
    }

    // MARK: Dictation

    /// The button pressed: starts the conversation, or (dictating) listens for the next request.
    func press() async {
        if let dictation {
            guard phase != .hearing, phase != .thinking else { return }
            dictationDraftLine = false
            holdingMicrophone = true
            do { try dictation.listen(); phase = .hearing } catch {
                holdingMicrophone = false
                phase = .lost(VoiceError.reason(for: error))
            }
            return
        }
        if !isOn, canTalk { await start() }
    }

    /// The button let go. Realtime knows by itself when you stopped; dictation sends what it heard.
    func released() {
        guard let dictation, phase == .hearing else { return }
        finishDictation(dictation, read: dictation.finish)
    }

    @discardableResult
    func finishDictation(_ dictation: Dictation, read: @escaping @MainActor () async -> String) -> Task<Void, Never> {
        phase = .thinking
        let saidAt = time.moment()
        return Task {
            let text = await read()
            guard self.dictation === dictation else { return }
            holdingMicrophone = false
            if dictationDraftLine, lines.last?.role == .you { lines.removeLast() }
            dictationDraftLine = false
            guard !text.isEmpty else { phase = .listening; return }
            let source = VoiceBehaviorClassifier.source(from: [:], transcript: text)
            let intent = VoiceBehaviorClassifier.classify(text: text, source: source)
            switch intent {
            case .noise:
                log.add("voice", "dictation noise turn ended quietly")
                phase = .listening
                return
            case .nonOwner(let nonOwner):
                lines.append(VoiceLine(role: .you, text: text))
                log.add("voice", "dictation ignored non-owner source: \(nonOwner.rawValue)")
                phase = .listening
                return
            case .quietOnly:
                lines.append(VoiceLine(role: .you, text: text))
                quietMode = true
                dictation.stopSpeaking()
                phase = .listening
                return
            case .command, .progressQuery, .cancelTask:
                quietMode = false
            case .backchannel, .pauseActions, .resumeActions:
                break
            }
            beginTurn(at: saidAt)
            recordHeard(at: time.moment(), transcript: text)
            if lines.last?.text != text { lines.append(VoiceLine(role: .you, text: text)) }
            if hasPendingOnDeviceApproval, VoiceTaskRelationClassifier.isSpokenAffirmation(text) {
                let notice = AppLocalization.text(LocalizedStringResource("An approval is waiting for you."))
                lines.append(VoiceLine(role: .note, text: notice))
                log.add("voice", "dictation refused spoken confirmation while on-device approval waits")
                phase = .listening
                return
            }
            guard let chat = AskPoki.chat else { phase = .lost(VoiceError.noBridge.words); return }
            if chat.running { lines.append(VoiceLine(role: .note, text: AppLocalization.text(LocalizedStringResource("Poki is still on the last task.")))); phase = .listening; return }
            let before = chat.entries.count
            let callsBefore = chat.calls.count
            let chatStarted = time.moment()
            var seenCalls = callsBefore
            var observedBatches: [(records: [CallRecord], observedAt: TurnMoment)] = []
            @MainActor func capturePhoneCalls(at moment: TurnMoment) {
                guard chat.calls.count > seenCalls else { return }
                let batch = chat.calls[seenCalls...].filter {
                    Self.phoneTools.contains($0.name) || $0.name == "get_ios_version"
                }
                seenCalls = chat.calls.count
                if !batch.isEmpty { observedBatches.append((Array(batch), moment)) }
            }
            chat.send(spoken: text)
            while chat.running, self.dictation === dictation {
                capturePhoneCalls(at: time.moment())
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
            guard self.dictation === dictation else { return }
            let chatFinished = time.moment()
            capturePhoneCalls(at: chatFinished)
            let added = chat.entries.dropFirst(before)
            if observedBatches.isEmpty {
                clock.observationSource = .phoneChatLoop
            } else {
                var cursor = chatStarted
                for (batch, observedAt) in observedBatches {
                    let totalMS = batch.reduce(0) { $0 + max(0, $1.ms) }
                    let batchEndDate = max(cursor.date, observedAt.date)
                    let batchStartDate = max(cursor.date, batchEndDate.addingTimeInterval(-Double(totalMS) / 1000.0))
                    let batchEndUptime = max(cursor.uptimeMS ?? 0, observedAt.uptimeMS ?? 0)
                    let rawStartUptime = batchEndUptime >= UInt64(totalMS) ? batchEndUptime - UInt64(totalMS) : 0
                    let batchStartUptime = max(cursor.uptimeMS ?? 0, rawStartUptime)
                    var offsetMS = 0
                    for record in batch {
                        let durationMS = max(0, record.ms)
                        let recordStart = TurnMoment(
                            date: batchStartDate.addingTimeInterval(Double(offsetMS) / 1000.0),
                            uptimeMS: observedAt.uptimeMS != nil ? batchStartUptime + UInt64(offsetMS) : nil
                        )
                        offsetMS += durationMS
                        let recordEnd = TurnMoment(
                            date: batchStartDate.addingTimeInterval(Double(offsetMS) / 1000.0),
                            uptimeMS: observedAt.uptimeMS != nil ? batchStartUptime + UInt64(offsetMS) : nil
                        )
                        let callID = "dictation-\(session)-\(clock.actionCount + 1)"
                        let call = VoiceCall(id: callID, name: record.name, arguments: record.arguments, session: session)
                        let actionIndex = recordActionStart(call: call, actionHost: .phoneLocal, at: recordStart)
                        let state: VoiceCall.State = record.ok ? .done : .failed
                        let obs = VoiceTurnTiming.observationSource(
                            name: record.name, actionHost: .phoneLocal, state: state,
                            output: record.answer, hasScreen: false, usedLiveVision: false
                        )
                        let effective = VoiceTurnTiming.didTakeEffect(
                            name: record.name, arguments: record.arguments, actionHost: .phoneLocal,
                            state: state, output: record.answer
                        )
                        let confirmed = VoiceTurnTiming.isTargetIndependentlyConfirmed(
                            name: record.name, actionHost: .phoneLocal, state: state, output: record.answer,
                            observationSource: obs, target: clock.target,
                            effective: effective, hasPriorEffectiveAction: clock.firstEffectiveAction != nil
                        )
                        let timing = VoiceCallTiming(
                            actionIndex: actionIndex, actionHost: .phoneLocal, observationSource: obs,
                            dispatchMoment: recordStart, endMoment: recordEnd, hostDurationMS: durationMS,
                            bridgeMS: nil, roundtripMS: nil, effective: effective, confirmed: confirmed
                        )
                        recordActionEnd(call: call, state: state, timing: timing)
                        cursor = recordEnd
                    }
                }
            }
            clock.record(.delivered, at: chatFinished)
            let reply = added.compactMap { entry -> String? in if case .poki(let t) = entry.kind { return t }; return nil }.last
                ?? AppLocalization.text(LocalizedStringResource("Done."))
            clock.reply = reply
            lines.append(VoiceLine(role: .poki, text: reply))
            if quietMode || muted {
                phase = .listening
            } else {
                phase = .speaking
                recordSpokenAnswer(at: time.moment())
                dictation.speak(reply.replacingOccurrences(of: "**", with: ""))
            }
        }
    }

    private func startDictation(session number: Int) async {
        let allowed = await Dictation.allowed()
        guard number == session, !Task.isCancelled else { return }
        guard allowed else {
            setLost(AppLocalization.text(LocalizedStringResource("Poki needs the microphone and speech recognition: allow them in Settings › Poki.")), session: number)
            return
        }
        let dictation = Dictation()
        activateDictation(dictation, session: number, listen: dictation.listen)
    }

    func activateDictation(_ dictation: Dictation, session number: Int? = nil, listen: () throws -> Void) {
        bindDictation(dictation)
        holdingMicrophone = true
        do {
            try listen()
            phase = .hearing
            let route = VoiceEntryRoute.dictationRoute(
                chatProvider: ModelKeys.selectedProvider(in: storage),
                chatGPTSignedIn: ChatGPTAccount.isSignedIn(storage: storage)
            )
            sessionEntryRoute = route
            sessionVoiceHost = route.voiceHost
            sessionTurn = 0
            callActions.removeAll()
            emitTiming("entry_selected", at: time.moment(), turn: 0, fields: [
                ("entry_route", route.rawValue),
                ("voice_host", route.voiceHost.rawValue),
                ("default_action_host", VoiceActionHost.phoneLocal.rawValue),
                ("transport", (route == .chatgptResponses ? VoiceSessionTransport.responses : .dictation).rawValue),
                ("provider", ModelKeys.selectedProvider(in: storage).rawValue),
            ])
            log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: VoiceBehaviorSpec.version, mode: .dictation, commitState: .confirmed))
            log.add("voice", "dictation to the chat (no Realtime key or bridge)")
        } catch {
            self.dictation = nil
            holdingMicrophone = false
            log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: VoiceBehaviorSpec.version, mode: .dictation, commitState: .failed, errorCode: Self.startupErrorCode(for: error)))
            setLost(VoiceError.reason(for: error), session: number ?? session)
        }
    }

    private func bindDictation(_ dictation: Dictation) {
        self.dictation = dictation
        dictation.onHeard = { [weak self, weak dictation] text in
            guard let self, let dictation, self.dictation === dictation, self.phase == .hearing else { return }
            if self.dictationDraftLine, self.lines.last?.role == .you { self.lines.removeLast() }
            self.lines.append(VoiceLine(role: .you, text: text))
            self.dictationDraftLine = true
        }
        dictation.onSpoken = { [weak self, weak dictation] in
            guard let self, let dictation, self.dictation === dictation, self.phase == .speaking else { return }
            self.phase = .listening
        }
    }

    /// Stops Poki's voice reply. Anything running on the phone keeps running.
    func stopTalking() {
        if let dictation { dictation.stopSpeaking(); if phase == .speaking { phase = .listening }; return }
        guard let link, liveCloseTimeout == nil else { return }
        trace("reply stop requested by owner")
        if usesLive {
            stopLivePlayback(on: link, note: "The user stopped playback. Stay silent until they speak again.")
            return
        }
        if phase == .speaking { markInterrupted() }
        if activeResponse != nil { link.send(["type": "response.cancel"]) }
        link.send(["type": "output_audio_buffer.clear"])
        // Without this the next answer (say, when a running step finishes) picks the cut-off reply back up.
        if ready { link.send(note(Self.stoppedNote)) }
    }

    private static let stoppedNote = "The user pressed Stop talking. Drop the reply you were giving; do not continue or repeat it. When a running step finishes, report only its result, in one sentence."

    private func stopLivePlayback(on link: VoiceConnection, note message: String, forceNote: Bool = false) {
        let alreadyStopped = liveSpeechStopped
        if phase == .speaking { markInterrupted() }
        liveSpeechStopped = true
        liveAwaitingPlayback = false
        for index in calls.indices where !calls[index].delivered { calls[index].silentResult = true }
        link.setRemoteVolume(0)
        phase = (calls.contains { $0.state == .running } || codexWorkPending) ? .thinking : .listening
        if (!alreadyStopped || forceNote), ready, !usesCodexLive { link.send(note(message)) }
        endIfDone()
    }

    private func quietLiveSpeech(on link: VoiceConnection) {
        let alreadyQuiet = quietMode
        quietMode = true
        if phase == .speaking { markInterrupted() }
        liveAwaitingPlayback = false
        link.setRemoteVolume(0)
        phase = (calls.contains { $0.state == .running } || codexWorkPending) ? .thinking : .listening
        if !alreadyQuiet, ready, !usesCodexLive { link.send(note(VoiceBehaviorNotes.quietLive)) }
        endIfDone()
    }

    #if DEBUG
    /// Recorded speech instead of the microphone, for test runs: 24 kHz mono PCM16, sent as one user turn.
    func say(pcm24k: Data) {
        guard let link, ready else { return }
        // A data channel message carries about 256 KB at most, so speech goes in as parts of 2 seconds.
        let part = 96_000
        var sent = true
        for start in stride(from: 0, to: pcm24k.count, by: part) {
            let audio = pcm24k.subdata(in: start..<min(start + part, pcm24k.count)).base64EncodedString()
            sent = link.send(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [["type": "input_audio", "audio": audio]]]]) && sent
        }
        if !sent { log.add("voice", "the recorded speech did not go out on the data channel") }
        beginUserTurn()
        beginTurn(at: time.moment())
        wantsResponse = true
        flush()
    }
    #endif

    private func closed(_ reason: String, session number: Int, confirmed: Bool = false, lostMessage: String? = nil, note: String? = nil) {
        guard number == session, link != nil else { return }
        if liveCloseTimeout != nil {
            finishLiveClose(reason, confirmed: confirmed)
            return
        }
        if !ready, let mode = startupMode {
            log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: startupTemplateVersion ?? "unknown", mode: mode, commitState: .failed, errorCode: "connection_closed"))
            startupMode = nil
            startupTemplateVersion = nil
        }
        if !confirmed, startOpeningDictation() { return }
        if usesLive && ready { logLiveClose(reason, confirmed: confirmed) }
        endSession()
        session += 1
        setLost(lostMessage ?? TalkState.connectionLost, session: number)
        lines.append(VoiceLine(role: .note, text: note ?? AppLocalization.text(LocalizedStringResource("Connection lost. Nothing is sent again. Talk again to hear how running steps ended."))))
        endTranscript()
        log.add("voice", "connection lost: \(reason)")
    }

    // MARK: Events

    private func clearCodexHandoff() {
        codexHandoffTimeout?.cancel()
        codexHandoffTimeout = nil
        codexHandoffPending = false
    }

    private func beginCodexHandoff(session number: Int) {
        guard !codexBackendBusy else { return }
        codexHandoffPending = true
        codexHandoffTimeout?.cancel()
        codexHandoffTimeout = Task { [weak self, time] in
            await time.sleep(Self.codexHandoffGrace)
            guard let self, !Task.isCancelled, number == session, isOn else { return }
            codexHandoffTimeout = nil
            guard codexHandoffPending else { return }
            codexHandoffPending = false
            log.add("voice", "Codex realtime handoff started no backend turn within \(Self.codexHandoffGrace): returning to idle")
            if phase == .thinking, !answerDue { phase = .listening }
            endIfDone()
        }
    }

    private func handleCodex(_ method: String, params: CodexVoice.JSON, session number: Int) {
        guard number == session, usesCodexLive, let link else { return }
        switch method {
        case "thread/realtime/closed", "thread/realtime/error":
            let needsSignIn = CodexVoice.failure(in: params, fallback: .ended) == .signIn
            closed("the ChatGPT voice session ended", session: number, confirmed: method == "thread/realtime/closed")
            if needsSignIn {
                needsChatGPTSignIn = true
                setLost(CodexVoice.Failure.signIn.localizedDescription, session: number)
            }
        case "thread/realtime/itemAdded":
            guard (params["item"] as? CodexVoice.JSON)?["type"] as? String == "handoff_request" else { return }
            lastActivity = time.now()
            keepOpen()
            beginCodexHandoff(session: number)
            if phase != .speaking && phase != .hearing { phase = .thinking }
        case "poki/backend/turnStarted":
            clearCodexHandoff()
            codexBackendBusy = true
            lastActivity = time.now()
            keepOpen()
            if phase != .speaking && phase != .hearing { phase = .thinking }
        case "poki/backend/turnCompleted":
            clearCodexHandoff()
            codexBackendBusy = false
            codexTurnDisposition = .normal
            codexTurnCancelled = false
            lastActivity = time.now()
            if params["status"] as? String == "failed" {
                awaitingAnswer = false
                let failure = CodexVoice.failure(in: params, fallback: .backendFailed)
                let reason = failure.localizedDescription
                if failure == .signIn { needsChatGPTSignIn = true }
                closed("the ChatGPT voice backend failed", session: number, confirmed: true, lostMessage: reason, note: reason)
                return
            }
            if params["hasSpeech"] as? Bool == true, !quietMode, !liveSpeechStopped {
                awaitingAnswer = true
                keepOpen()
                if phase != .speaking && phase != .hearing { phase = .thinking }
                watchForStall(session: number)
                return
            }
            awaitingAnswer = false
            if phase == .thinking, !answerDue { phase = .listening }
            endIfDone()
        case "poki/backend/error":
            clearCodexHandoff()
            lastActivity = time.now()
            if params["willRetry"] as? Bool == true {
                codexBackendBusy = true
                keepOpen()
                if phase != .speaking && phase != .hearing { phase = .thinking }
            } else {
                codexBackendBusy = false
                awaitingAnswer = false
                let failure = CodexVoice.failure(in: params, fallback: .backendFailed)
                let reason = failure.localizedDescription
                if failure == .signIn { needsChatGPTSignIn = true }
                closed("the ChatGPT voice backend failed", session: number, confirmed: true, lostMessage: reason, note: reason)
            }
        case "thread/realtime/transcript/delta":
            guard params["role"] as? String == "user" else { return }
            let delta = (params["text"] as? String) ?? (params["delta"] as? String) ?? ""
            let deltaSource = VoiceBehaviorClassifier.source(from: params, transcript: delta)
            if !quietMode && !liveSpeechStopped && deltaSource.isInstructional {
                resumeLiveAudio(link)
            }
            lastActivity = time.now()
            keepOpen()
            phase = .hearing
            if appAudio == nil, deltaSource.isInstructional, !delta.isEmpty {
                let itemID: String
                if let existing = activeCodexPartialItemID {
                    itemID = existing
                } else {
                    nextCodexPartialNumber += 1
                    itemID = (params["itemId"] as? String) ?? "codex-partial-\(number)-\(nextCodexPartialNumber)"
                    activeCodexPartialItemID = itemID
                }
                goalTracker.ingestPartialUtterance(text: delta, itemID: itemID, source: defaultUtteranceSource, replace: false)
            }
        case "thread/realtime/transcript/done":
            guard let role = params["role"] as? String else { return }
            let text = params["text"] as? String ?? ""
            if role == "user" {
                let moment = time.moment()
                lastActivity = moment.date
                keepOpen()
                let finishedItemID = activeCodexPartialItemID
                activeCodexPartialItemID = nil
                if text.isEmpty {
                    if appAudio == nil, let finishedItemID {
                        goalTracker.clearPartialUtterance(itemID: finishedItemID)
                    }
                    if phase == .hearing {
                        phase = codexWorkPending ? .thinking : .listening
                        endIfDone()
                    }
                    return
                }
                let source = VoiceBehaviorClassifier.source(from: params, transcript: text)
                let intent = VoiceBehaviorClassifier.classify(text: text, source: source)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let finishedItemID { goalTracker.clearPartialUtterance(itemID: finishedItemID) }
                switch intent {
                case .nonOwner(let nonOwner):
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    if !codexBusy { codexTurnDisposition = .nonOwner(nonOwner) }
                    if phase == .hearing { phase = codexWorkPending ? .thinking : .listening }
                    endIfDone()
                case .noise:
                    trace("noise turn ended quietly without touching running task")
                    if !codexBusy { codexTurnDisposition = .noise }
                    if phase == .hearing { phase = codexWorkPending ? .thinking : .listening }
                    endIfDone()
                case .backchannel:
                    recordCodexUtterance(text, itemID: finishedItemID)
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    if phase == .hearing { phase = codexWorkPending ? .thinking : .listening }
                    endIfDone()
                case .quietOnly:
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    trace("speech quieted by voice command; actions continue")
                    awaitingAnswer = false
                    quietLiveSpeech(on: link)
                case .pauseActions:
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    pausePhoneActions(on: link)
                    if !quietMode && !liveSpeechStopped {
                        resumeLiveAudio(link)
                        awaitingAnswer = true
                        phase = .thinking
                        watchForStall(session: number)
                    } else {
                        awaitingAnswer = false
                        phase = codexWorkPending ? .thinking : .listening
                        endIfDone()
                    }
                case .resumeActions:
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    codexTurnDisposition = .normal
                    codexTurnCancelled = false
                    resumePhoneActions(on: link)
                    if !quietMode {
                        awaitingAnswer = true
                        phase = .thinking
                        watchForStall(session: number)
                    } else {
                        awaitingAnswer = false
                        phase = codexWorkPending ? .thinking : .listening
                        endIfDone()
                    }
                case .progressQuery:
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    handleProgressQuery(on: link)
                    awaitingAnswer = true
                    phase = .thinking
                    watchForStall(session: number)
                case .cancelTask:
                    recordCodexUtterance(text, itemID: finishedItemID)
                    if !trimmed.isEmpty { lines.append(VoiceLine(role: .you, text: trimmed)) }
                    quietMode = false
                    actionGate = .active
                    codexTurnDisposition = .normal
                    if codexWorkPending { codexTurnCancelled = true }
                    for operation in livePhoneOperations.values { operation.cancel() }
                    awaitingAnswer = false
                    stopLivePlayback(on: link, note: "The user stopped the reply and cancelled the phone task. Drop the reply and stay silent until a new request.", forceNote: true)
                case .command:
                    codexTurnDisposition = .normal
                    codexTurnCancelled = false
                    if phase == .speaking { markInterrupted() }
                    beginTurn(at: moment)
                    recordHeard(at: moment, transcript: text)
                    recordCodexUtterance(text, itemID: finishedItemID)
                    restoreAudio(on: link)
                    lines.append(VoiceLine(role: .you, text: text))
                    awaitingAnswer = true
                    phase = .thinking
                    watchForStall(session: number)
                }
            } else if role == "assistant", !text.isEmpty {
                openingCapture?.audio.markRemoteReplied(session: number)
                lines.append(VoiceLine(role: .poki, text: text))
                if clock.delivered != nil { clock.reply += text }
            }
        default:
            break
        }
    }

    private func handle(_ event: [String: Any], session number: Int) {
        guard number == session, let link, let type = event["type"] as? String else { return }
        if type == "session.usage.updated" || type == "session.closed" {
            if let seconds = (event["usage"] as? [String: Any])?["seconds"] as? NSNumber {
                liveUsageSeconds = seconds.doubleValue
            }
            if type == "session.closed" {
                closed(event["reason"] as? String ?? "the Live session ended", session: number, confirmed: true)
            }
            return
        }
        guard liveCloseTimeout == nil else { return }
        lastActivity = time.now()
        switch type {
        case "session.created", "session.started":
            if type == "session.created", !usesLive {
                let audio = (event["session"] as? [String: Any])?["audio"] as? [String: Any]
                let detection = (audio?["input"] as? [String: Any])?["turn_detection"] as? [String: Any]
                manualRealtimeTurns = detection?["create_response"] as? Bool == false
            }
            if !ready, let mode = startupMode {
                log.add("voice", VoiceBehaviorSpec.startupLogLine(templateVersion: startupTemplateVersion ?? "unknown", mode: mode, commitState: .confirmed))
            }
            trace("model session ready")
            let wasConnecting = !ready
            ready = true
            watchForStall(session: number)
            phase = .listening
            if wasConnecting && holdingMicrophone && openingCapture == nil { readyCue() }
            if let appAudio {
                let notes = appAudio.modelNotes(byteLimit: usesLive ? Self.liveNoteByteLimit : nil)
                guard notes.allSatisfy({ link.send(note($0)) }) else {
                    closed("could not send the media context", session: number)
                    return
                }
            }
            guard sendOpeningAudioIfReady() else { return }
            if appAudio == nil {
                carryOver(link)
                catchUp(link)
            }
            endIfDone()
        case "session.input_transcript.delta", "session.output_transcript.delta":
            let role: VoiceLine.Role = type == "session.input_transcript.delta" ? .you : .poki
            guard let text = event["delta"] as? String, !text.isEmpty else { return }
            let start = event["start_ms"] as? Int
            let end = event["end_ms"] as? Int
            keepOpen()
            if role == .you {
                if let end, end > 0 {
                    openingCapture?.audio.confirmRemoteAudio(session: number, endMilliseconds: end)
                }
                if phase == .speaking, !loggedLiveInputDuringPlayback {
                    loggedLiveInputDuringPlayback = true
                    let timing = if let start, let end { " (model audio \(start)–\(end) ms)" } else { "" }
                    trace("model reported input during reply playback\(timing)")
                }
                let audio: Range<Int>? = if let start, let end, start >= 0, end > start { start..<end } else { nil }
                let itemID = event["item_id"] as? String
                if liveCallerSpeech.isReplay(itemID: itemID ?? liveCallerSpeech.itemID, audio: audio) {
                    if !VoiceBehaviorClassifier.isNoise(text) {
                        appendLiveCaption(text, role: .you, start: start ?? 0, end: end ?? 0)
                    }
                    liveCallerSpeech.discardReplay()
                    endIfDone()
                    return
                }
                let explicitSource = VoiceBehaviorClassifier.explicitSource(from: event)
                appendLiveSpeech(text, audio: audio, itemID: itemID, explicitSource: explicitSource)
                if let tag = event["source"] as? String {
                    liveCallerSpeech.goalSource = VoiceUtteranceSource.parse(tag, fallback: defaultUtteranceSource)
                }
                if !VoiceBehaviorClassifier.isNoise(liveCallerSpeech.text) && !VoiceBehaviorClassifier.isIncompleteNoiseTag(liveCallerSpeech.text) {
                    if liveCallerSpeech.captionIndex == nil {
                        appendLiveCaption(liveCallerSpeech.text, role: .you, start: start ?? 0, end: end ?? 0)
                        liveCallerSpeech.captionIndex = liveCaptions[.you]?.index
                    } else {
                        appendLiveCaption(text, role: .you, start: start ?? 0, end: end ?? 0)
                    }
                }
                let detectedSource = VoiceBehaviorClassifier.source(from: event, transcript: liveCallerSpeech.text)
                if !detectedSource.isInstructional { liveCallerSpeech.source = detectedSource }
                if !liveCallerSpeech.source.isInstructional {
                    endIfDone()
                    return
                }
                if !liveCallerSpeech.alreadyHandled {
                    handleLiveClassifiedSpeech(on: link)
                }
            } else {
                appendLiveCaption(text, role: .poki, start: start ?? 0, end: end ?? 0)
                openingCapture?.audio.markRemoteReplied(session: number)
                if clock.delivered != nil { clock.reply += text }
            }
            endIfDone()
        case "session.delegation.created":
            if let offset = event["offset_ms"] as? Int, offset > 0 {
                openingCapture?.audio.confirmRemoteAudio(session: number, endMilliseconds: offset)
            }
            if let old = activeLivePartialItemID {
                goalTracker.clearPartialUtterance(itemID: old)
                activeLivePartialItemID = nil
            }
            if let id = (event["delegation"] as? [String: Any])?["id"] as? String, liveDelegations[id] == nil {
                if liveCallerSpeech.alreadyHandled {
                    liveCallerSpeech.clearPendingSpeech()
                    liveDelegations[id] = .duplicate
                    log.add("voice", "delegation \(id) ignored (duplicate)")
                    return
                }
                let hadTranscript = liveCallerSpeech.pending != nil
                let rawText = liveCallerSpeech.text
                let source = liveCallerSpeech.source
                let itemID = liveCallerSpeech.itemID
                let goalSource = utteranceSource(from: event, fallback: liveCallerSpeech.goalSource)
                let audio = liveCallerSpeech.pending?.audio
                let fallback = liveCallerSpeech.pendingTextReceipt
                liveCallerSpeech.markHandled()
                if !source.isInstructional {
                    liveDelegations[id] = .nonOwner(source)
                    log.add("voice", "delegation \(id) ignored (non-owner: \(source.rawValue))")
                    return
                }
                if VoiceTaskRelationClassifier.isSpokenAffirmation(rawText) {
                    liveDelegations[id] = hasPendingOnDeviceApproval ? .awaitingOnDeviceApproval : .acknowledgment
                    recordCompleteUtterance(rawText, itemID: itemID, delegationID: id, source: goalSource, on: link)
                    return
                }
                if hadTranscript {
                    switch VoiceBehaviorClassifier.classify(text: rawText, source: source) {
                    case .nonOwner(let nonOwner):
                        liveDelegations[id] = .nonOwner(nonOwner)
                        log.add("voice", "delegation \(id) ignored (non-owner: \(nonOwner.rawValue))")
                        return
                    case .noise:
                        liveDelegations[id] = .noise
                        log.add("voice", "delegation \(id) ignored (noise)")
                        return
                    case .backchannel:
                        liveDelegations[id] = .acknowledgment
                        log.add("voice", "delegation \(id) ignored (acknowledgment)")
                        return
                    case .quietOnly, .pauseActions, .progressQuery:
                        liveDelegations[id] = .controlOnly
                        log.add("voice", "delegation \(id) ignored (control)")
                        return
                    case .cancelTask:
                        liveDelegations[id] = .cancelled
                        log.add("voice", "delegation \(id) ignored (cancelled)")
                        return
                    case .resumeActions:
                        actionGate = .active
                        liveHasCancellation = false
                    case .command:
                        break
                    }
                }
                let parts = VoiceBehaviorClassifier.speechParts(rawText)
                let request = parts.filter { !VoiceBehaviorClassifier.backchannels.contains($0) }
                let newRequest = !request.isEmpty && !VoiceBehaviorClassifier.isCancelPhrase(request)
                if liveHasCancellation && !newRequest {
                    liveDelegations[id] = .cancelled
                    log.add("voice", "delegation \(id) ignored (cancelled)")
                } else if let audio {
                    liveDelegations[id] = .awaitingFirstTool(audio: audio, fallback: fallback)
                    log.add("voice", "delegation \(id) created")
                } else {
                    liveDelegations[id] = .active
                    log.add("voice", "delegation \(id) created")
                }
                recordCompleteUtterance(rawText, itemID: itemID, delegationID: id, source: goalSource, on: link)
            }
            link.send(["type": "session.thinking.append", "event_id": UUID().uuidString, "delegation_id": NSNull(), "content": ""])
        case "session.commentary.appended":
            guard let id = event["client_event_id"] as? String,
                  let call = liveResultReceipts.removeValue(forKey: id),
                  let index = calls.firstIndex(where: { $0.id == call }) else { return }
            calls[index].toolDelivery = .delivered
            calls[index].toolDeliverySession = session
            calls[index].delivered = true
            logObservationCorrelation(calls[index], note: "live_reconnect_acked")
            endIfDone()
        case "response.event":
            guard var backend = event["event"] as? [String: Any], let kind = backend["type"] as? String else { return }
            if let state = (event["delegation_id"] as? String).flatMap({ liveDelegations[$0] }),
               !state.canRunTools,
               kind != "response.output_item.done" { return }
            switch kind {
            case "response.completed", "response.failed", "response.incomplete":
                backend["type"] = "response.done"
                backend["live_failed"] = kind != "response.completed"
            case "response.created", "response.output_item.done":
                backend["delegation_id"] = event["delegation_id"]
            default:
                return
            }
            handle(backend, session: number)
        case "input_audio_buffer.speech_started":
            trace("model speech started, reply was playing: \(phase == .speaking)")
            keepOpen()
            beginUserTurn()
            if usesLive {
                if let old = activeLivePartialItemID {
                    goalTracker.clearPartialUtterance(itemID: old)
                    activeLivePartialItemID = nil
                }
                let eventID = event["event_id"] as? String
                if let eventID {
                    guard eventID != liveCallerSpeech.lastStartEvent else { return }
                    liveCallerSpeech.lastStartEvent = eventID
                }
                liveCallerSpeech.hasSpeechStartEvents = true
                let itemID = event["item_id"] as? String
                liveCallerSpeech.recordInput(id: itemID ?? eventID)
                liveCallerSpeech.begin(itemID: itemID)
                endIfDone()
                return
            }
            let startedSource = VoiceBehaviorClassifier.source(from: event)
            realtimeTurnDisposition = startedSource.isInstructional ? .normal : .nonOwner(startedSource)
            blockedRealtimeResponseID = nil
            cancelNextRealtimeResponse = false
            realtimeResponseIsToolContinuation = false
            // Spoken over Poki's answer: the server drops the answer's audio, and the talk says so.
            if phase == .speaking { markInterrupted() }
            phase = .hearing
        case "input_audio_buffer.speech_stopped":
            trace("model speech stopped")
            if let end = event["audio_end_ms"] as? Int, end > 0 {
                openingCapture?.audio.confirmRemoteAudio(session: number, endMilliseconds: end)
            }
            guard !usesLive else { return }
            if !hasUserTurnInSession { beginUserTurn() }
            phase = .thinking
            awaitingAnswer = true
            beginTurn(at: time.moment())
        case "input_audio_buffer.committed":
            if let end = event["audio_end_ms"] as? Int, end > 0 {
                openingCapture?.audio.confirmRemoteAudio(session: number, endMilliseconds: end)
            }
            if usesLive {
                liveCallerSpeech.recordInput(id: (event["item_id"] as? String) ?? (event["event_id"] as? String))
                return
            }
            if !hasUserTurnInSession { beginUserTurn() }
            let committedItem = event["item_id"] as? String
            if appAudio == nil, let committedItem, !committedItem.isEmpty {
                goalTracker.noteCommittedUtterance(itemID: committedItem)
            }
            guard manualRealtimeTurns, let item = committedItem, !item.isEmpty,
                  committedRealtimeItems.insert(item).inserted else { return }
            pendingRealtimeTurns += 1
            flush()
        case "conversation.item.created", "conversation.item.added", "conversation.item.done":
            guard let item = event["item"] as? [String: Any] else { return }
            if type == "conversation.item.added", item["role"] as? String == "user" { recordHeard(at: time.moment()) }
            guard let id = item["id"] as? String else { return }
            let status = item["status"] as? String
            if status == "completed" || (status == nil && type != "conversation.item.added") {
                resolveObservation(eventID: "add-\(id)", rejection: nil, on: link)
            } else if status == "incomplete" {
                resolveObservation(eventID: "add-\(id)", rejection: "incomplete image item", on: link)
            }
        case "conversation.item.input_audio_transcription.delta":
            if appAudio == nil, realtimeTurnDisposition == .normal, let delta = event["delta"] as? String, !delta.isEmpty,
               VoiceBehaviorClassifier.source(from: event, transcript: delta).isInstructional {
                let itemID = (event["item_id"] as? String) ?? "realtime-partial-\(number)"
                goalTracker.ingestPartialUtterance(
                    text: delta,
                    itemID: itemID,
                    source: utteranceSource(from: event),
                    replace: false
                )
            }
        case "conversation.item.input_audio_transcription.completed":
            let itemID = event["item_id"] as? String
            if appAudio == nil, itemID == nil {
                goalTracker.clearPartialUtterance(itemID: "realtime-partial-\(number)")
            }
            if let text = event["transcript"] as? String {
                let existingSource: VoiceInputSource = if case .nonOwner(let prior) = realtimeTurnDisposition { prior } else { .owner }
                let detectedSource = VoiceBehaviorClassifier.source(from: event, transcript: text)
                let effectiveSource = detectedSource.isInstructional ? existingSource : detectedSource
                if !effectiveSource.isInstructional { realtimeTurnDisposition = .nonOwner(effectiveSource) }
                let intent = VoiceBehaviorClassifier.classify(text: text, source: effectiveSource)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, intent != .noise { lines.append(VoiceLine(role: .you, text: trimmed)) }
                switch intent {
                case .command, .backchannel, .cancelTask:
                    if !hasUserTurnInSession { beginUserTurn() }
                    recordHeard(at: time.moment(), transcript: trimmed)
                    recordCompleteUtterance(trimmed, itemID: itemID, delegationID: nil, source: utteranceSource(from: event), on: link)
                default:
                    goalTracker.clearPendingUtterance(itemID: itemID)
                    deferredTranscriptResponse = false
                }
                handleRealtimeTranscript(intent: intent, on: link)
            } else if appAudio == nil {
                goalTracker.clearPendingUtterance(itemID: itemID)
                resumeDeferredTranscriptResponseIfNeeded()
            }
        case "conversation.item.input_audio_transcription.failed":
            if appAudio == nil {
                let itemID = event["item_id"] as? String
                if itemID == nil { goalTracker.clearPartialUtterance(itemID: "realtime-partial-\(number)") }
                goalTracker.clearPendingUtterance(itemID: itemID)
                resumeDeferredTranscriptResponseIfNeeded()
            }
        case "response.created":
            guard !usesLive || !liveSpeechStopped else { return }
            let id = (event["response"] as? [String: Any])?["id"] as? String
            if !usesLive, cancelNextRealtimeResponse {
                cancelNextRealtimeResponse = false
                if !wantsResponse {
                    activeResponse = id
                    if realtimeTurnDisposition != .normal { blockedRealtimeResponseID = id }
                    link.send(["type": "response.cancel"])
                    link.send(["type": "output_audio_buffer.clear"])
                    awaitingAnswer = false
                    requestedAnswer = nil
                    return
                }
            }
            if !usesLive, realtimeTurnDisposition != .normal { blockedRealtimeResponseID = id }
            if usesLive, awaitingAnswer, let id, id == liveContinuationAfter { return }
            if !usesLive, appAudio == nil, let id {
                goalTracker.bindResponse(id, itemID: nil)
            }
            activeResponse = id
            keepOpen()
            awaitingAnswer = false
            requestedAnswer = nil
            liveContinuationAfter = nil
        case "response.done":
            let response = event["response"] as? [String: Any]
            if response?["status"] as? String == "cancelled" {
                let detail = response?["status_details"] as? [String: Any]
                let reason = detail?["reason"] as? String
                let source = switch reason {
                case "turn_detected": "model detected input"
                case "client_cancelled": "client cancellation"
                default: "unspecified"
                }
                trace("model cancelled a response: \(source)")
            }
            if let usage = response?["usage"] as? [String: Any] { clock.add(usage: usage) }
            let doneID = response?["id"] as? String
            if !usesLive, let blocked = blockedRealtimeResponseID, doneID == blocked {
                realtimeTurnDisposition = .normal
                blockedRealtimeResponseID = nil
            }
            if doneID == activeResponse {
                activeResponse = nil
                realtimeResponseIsToolContinuation = false
                if !awaitingAnswer, event["live_failed"] as? Bool == true { liveAwaitingPlayback = false }
            }
            if phase == .thinking, !answerDue { phase = .listening }
            flush()
            endIfDone()
        case "response.output_audio_transcript.done":
            if let text = event["transcript"] as? String, !text.isEmpty {
                openingCapture?.audio.markRemoteReplied(session: number)
                lines.append(VoiceLine(role: .poki, text: text))
                if clock.delivered != nil { clock.reply += text }
            }
        case "output_audio_buffer.started":
            guard (!usesLive || !liveSpeechStopped) && !quietMode else { return }
            trace("reply playback started (model event)")
            openingCapture?.audio.markRemoteReplied(session: number)
            phase = .speaking
            recordSpokenAnswer(at: time.moment())
        case "output_audio_buffer.stopped", "output_audio_buffer.cleared":
            trace(type == "output_audio_buffer.cleared" ? "model cleared reply playback" : "reply playback stopped (model event)")
            // Cleared because the person started speaking over the answer: they are still being heard.
            if phase != .hearing { phase = calls.contains { $0.state == .running } ? .thinking : .listening }
            endIfDone()
        case "response.output_item.done":
            guard let item = event["item"] as? [String: Any], item["type"] as? String == "function_call",
                  let id = item["call_id"] as? String, let name = item["name"] as? String else { return }
            let delegation = event["delegation_id"] as? String
            if appAudio != nil {
                run(VoiceCall(id: id, name: name, arguments: item["arguments"] as? String ?? "{}", session: number,
                              delegation: delegation))
                return
            }
            let responseID = (event["response_id"] as? String) ?? activeResponse
            let binding = goalTracker.resolveBinding(
                delegationID: delegation,
                responseID: responseID,
                speechItemID: nil,
                defaultSource: defaultUtteranceSource
            )
            run(VoiceCall(id: id, name: name, arguments: item["arguments"] as? String ?? "{}", session: number,
                          delegation: delegation, goalID: binding.goalID, goalRevision: binding.revision,
                          utteranceSource: binding.source),
                awaitingUtteranceTranscript: binding.awaitingTranscript)
        case "error":
            let message = ((event["error"] as? [String: Any])?["message"] as? String) ?? "unknown error"
            log.add("voice", "realtime error: \(message)")
            // An error can be all the server sends after the person spoke, or the answer to Poki's own
            // response.create; no answer is coming then. An error about something else, while Poki's
            // request for an answer is out, leaves that answer expected.
            let error = event["error"] as? [String: Any]
            let about = (error?["client_event_id"] ?? error?["event_id"]) as? String
            if let about, let callID = liveResultReceipts.removeValue(forKey: about) {
                if let index = calls.firstIndex(where: { $0.id == callID }) {
                    calls[index].toolDelivery = .failed(reason: message, retryable: true)
                    logObservationCorrelation(calls[index], note: "live_receipt_error")
                }
                endIfDone()
                return
            }
            if let about, pendingObservationEvents[about] != nil {
                resolveObservation(eventID: about, rejection: message, on: link)
                endIfDone()
                return
            }
            if let pending = requestedAnswer, about == pending {
                awaitingAnswer = false
                requestedAnswer = nil
                liveAwaitingPlayback = false
            } else if requestedAnswer == nil, !usesLive || about == nil {
                awaitingAnswer = false
            }
            if manualRealtimeTurns, pendingRealtimeTurns > 0 { flush() }
            endIfDone()
        default:
            break
        }
    }

    // MARK: Turn timing

    private func ensureTurnContext() {
        if clock.entryRoute == nil { clock.entryRoute = sessionEntryRoute }
        if clock.voiceHost == nil { clock.voiceHost = sessionVoiceHost }
        if clock.turn == 0 {
            if sessionTurn == 0 { sessionTurn = 1 }
            clock.turn = sessionTurn
        }
    }

    private func recordEntrySelected(route: VoiceEntryRoute?, token: VoiceBridge.Token, directAccount: VoiceAccount?, subscription: Bool) {
        let defaultHost: VoiceActionHost = subscription
            ? .phoneLocal
            : (Self.phoneTools.isDisjoint(with: Set(token.local_tools)) ? .macTools : .phoneLocal)
        let transport: VoiceSessionTransport = rehearsing
            ? .rehearsal
            : (subscription ? .codexLive : (token.live == true ? .live : .realtime))
        var fields: [(String, String)] = [
            ("entry_route", route?.rawValue ?? "none"),
            ("voice_host", (route?.voiceHost ?? .phoneDirect).rawValue),
            ("default_action_host", defaultHost.rawValue),
            ("transport", transport.rawValue),
            ("model", token.model),
        ]
        if let directAccount {
            let kind: String
            switch directAccount {
            case .openai: kind = "openai"
            case .custom: kind = "custom"
            }
            fields.append(("account", kind))
        }
        emitTiming("entry_selected", at: time.moment(), turn: 0, fields: fields)
    }

    private func beginTurn(at moment: TurnMoment) {
        sessionTurn += 1
        clock = TurnClock(turn: sessionTurn, said: moment, entryRoute: sessionEntryRoute, voiceHost: sessionVoiceHost)
        emitTiming("turn_said", at: moment, turn: clock.turn, fields: [
            ("entry_route", clock.entryRoute?.rawValue ?? "none"),
            ("voice_host", clock.voiceHost?.rawValue ?? "none"),
        ])
    }

    private func refreshTurnSaid(at moment: TurnMoment) {
        ensureTurnContext()
        clock.record(.said, at: moment)
    }

    private func recordHeard(at moment: TurnMoment, transcript: String? = nil) {
        ensureTurnContext()
        if let transcript, let parsedTarget = VoiceTurnTarget.fromUtterance(transcript) {
            clock.target = parsedTarget
        }
        guard clock.heard == nil else { return }
        clock.record(.heard, at: moment)
        var fields: [(String, String)] = []
        if let sinceSaid = clock.ms(.heard) { fields.append(("since_said_ms", "\(sinceSaid)")) }
        emitTiming("turn_heard", at: moment, turn: clock.turn, fields: fields)
    }

    private func recordActionStart(call: VoiceCall, actionHost: VoiceActionHost, at moment: TurnMoment) -> Int {
        ensureTurnContext()
        if clock.call == nil { clock.record(.call, at: moment) }
        if clock.target == nil { clock.target = VoiceTurnTarget.fromToolCall(name: call.name, arguments: call.arguments) }
        clock.actionCount += 1
        let actionIndex = clock.actionCount
        clock.callNames.append(call.name)
        callActions[call.id] = (actionIndex, actionHost, .none)
        var fields: [(String, String)] = [
            ("action", "\(actionIndex)"),
            ("tool", call.name),
            ("call_id", call.id),
            ("action_host", actionHost.rawValue),
        ]
        if let sinceSaid = clock.moments[.said].map({ VoiceTurnTiming.elapsedMS(from: $0, to: moment) }) {
            fields.append(("since_said_ms", "\(sinceSaid)"))
        }
        emitTiming("action_start", at: moment, turn: clock.turn, fields: fields)
        return actionIndex
    }

    private func recordActionEnd(call: VoiceCall, state: VoiceCall.State, timing: VoiceCallTiming) {
        ensureTurnContext()
        clock.record(.toolDone, at: timing.endMoment)
        clock.recordActionHost(timing.actionHost)
        switch timing.actionHost {
        case .phoneLocal:
            clock.phoneLocalMS += timing.hostDurationMS
        case .macTools:
            clock.macToolsMS += timing.bridgeMS ?? timing.hostDurationMS
            clock.macToolsRoundtripMS += timing.roundtripMS ?? timing.hostDurationMS
        case .none, .mixed:
            break
        }
        if timing.observationSource != .none {
            clock.observationSource = timing.observationSource
        }
        callActions[call.id] = (timing.actionIndex, timing.actionHost, timing.observationSource)
        if timing.effective {
            if clock.firstEffectiveAction == nil {
                clock.record(.firstEffectiveAction, at: timing.dispatchMoment)
                var firstFields: [(String, String)] = [
                    ("action", "\(timing.actionIndex)"),
                    ("tool", call.name),
                    ("call_id", call.id),
                    ("action_host", timing.actionHost.rawValue),
                ]
                if let sinceSaid = clock.ms(.firstEffectiveAction) {
                    firstFields.append(("since_said_ms", "\(sinceSaid)"))
                }
                emitTiming("first_effective_action", at: timing.dispatchMoment, turn: clock.turn, fields: firstFields)
            }
            clock.clear(.targetConfirmed)
        }
        var endFields: [(String, String)] = [
            ("action", "\(timing.actionIndex)"),
            ("tool", call.name),
            ("call_id", call.id),
            ("action_host", timing.actionHost.rawValue),
            ("observation_source", timing.observationSource.rawValue),
            ("ok", state == .done ? "true" : "false"),
            ("tool_ms", "\(timing.hostDurationMS)"),
            ("effective", timing.effective ? "true" : "false"),
            ("confirmed", timing.confirmed ? "true" : "false"),
        ]
        if let bridgeMS = timing.bridgeMS { endFields.append(("bridge_ms", "\(bridgeMS)")) }
        if let roundtripMS = timing.roundtripMS { endFields.append(("roundtrip_ms", "\(roundtripMS)")) }
        if let sinceSaid = clock.moments[.said].map({ VoiceTurnTiming.elapsedMS(from: $0, to: timing.endMoment) }) {
            endFields.append(("since_said_ms", "\(sinceSaid)"))
        }
        emitTiming("action_end", at: timing.endMoment, turn: clock.turn, fields: endFields)
        if timing.confirmed, clock.targetConfirmed == nil {
            clock.record(.targetConfirmed, at: timing.endMoment)
            var confirmedFields: [(String, String)] = [
                ("action", "\(timing.actionIndex)"),
                ("tool", call.name),
                ("action_host", timing.actionHost.rawValue),
                ("observation_source", timing.observationSource.rawValue),
            ]
            if let sinceSaid = clock.ms(.targetConfirmed) {
                confirmedFields.append(("since_said_ms", "\(sinceSaid)"))
            }
            if let first = clock.moments[.firstEffectiveAction] {
                confirmedFields.append(("since_first_action_ms", "\(VoiceTurnTiming.elapsedMS(from: first, to: timing.endMoment))"))
            }
            emitTiming("target_confirmed", at: timing.endMoment, turn: clock.turn, fields: confirmedFields)
        }
    }

    private func recordResultDelivered(call: VoiceCall, at moment: TurnMoment) {
        ensureTurnContext()
        clock.record(.delivered, at: moment)
        let info = callActions[call.id]
        var fields: [(String, String)] = [
            ("action", "\(info?.index ?? clock.actionCount)"),
            ("tool", call.name),
            ("call_id", call.id),
            ("action_host", (info?.host ?? clock.actionHost).rawValue),
            ("observation_source", (info?.observationSource ?? clock.observationSource).rawValue),
        ]
        if let sinceSaid = clock.ms(.delivered) { fields.append(("since_said_ms", "\(sinceSaid)")) }
        emitTiming("result_delivered", at: moment, turn: clock.turn, fields: fields)
    }

    private func recordSpokenAnswer(at start: TurnMoment) {
        guard clock.said != nil, clock.delivered != nil, clock.spoken == nil else { return }
        ensureTurnContext()
        clock.record(.spoken, at: start)
        let elapsed = clock.ms(.spoken) ?? 0
        let delivered = clock.ms(.delivered) ?? 0
        lastTurnMS = elapsed
        emitTiming("turn_spoken", at: start, turn: clock.turn, fields: VoiceTurnTiming.summaryFields(for: clock))
        let firstAction = clock.ms(.firstEffectiveAction).map { "\($0) ms" } ?? "none"
        let confirmed = clock.ms(.targetConfirmed).map { "\($0) ms" } ?? "none"
        log.add("voice", "turn: end of speech to spoken result \(elapsed) ms (tool result in \(delivered) ms, first action in \(firstAction), target confirmed in \(confirmed); entry=\(clock.entryRoute?.rawValue ?? "none"), voice_host=\(clock.voiceHost?.rawValue ?? "none"), action_host=\(clock.actionHost.rawValue), observation=\(clock.observationSource.rawValue), phone_local_ms=\(clock.phoneLocalMS), mac_tools_ms=\(clock.macToolsMS), mac_tools_roundtrip_ms=\(clock.macToolsRoundtripMS))")
    }

    private func emitTiming(_ event: String, at moment: TurnMoment, turn: Int, fields: [(String, String)]) {
        log.add(VoiceTurnTiming.logArea, VoiceTurnTiming.line(session: session, turn: turn, at: moment, event: event, fields: fields))
    }

    private func appendLiveCaption(_ text: String, role: VoiceLine.Role, start: Int, end: Int) {
        if let previous = liveCaptions[role], lines.indices.contains(previous.index), start - previous.end < 600 {
            lines[previous.index].text += text
            liveCaptions[role] = (previous.index, max(end, previous.end))
        } else {
            liveCaptions[role] = (lines.count, end)
            lines.append(VoiceLine(role: role, text: text))
        }
    }

    private func stopped(_ call: VoiceCall) -> Bool {
        if abortedOpeningCallIDs.contains(call.id) { return true }
        if livePhoneOperations[call.id]?.isCancelled == true { return true }
        if let goalID = call.goalID, goalTracker.goal(for: goalID)?.stopped == true { return true }
        guard usesLive, call.session == session else { return false }
        // After cancellation, only a tool tied to a new delegation can start.
        guard let id = call.delegation, let state = liveDelegations[id] else { return liveHasCancellation }
        return state == .cancelled
    }

    private func appendLiveSpeech(_ text: String, audio: Range<Int>?, itemID: String?, explicitSource: VoiceInputSource?) {
        if let itemID, itemID != liveCallerSpeech.itemID {
            liveCallerSpeech.begin(itemID: itemID)
        } else if !liveCallerSpeech.hasSpeechStartEvents, liveCallerSpeech.itemID == nil, let audio,
                  liveCallerSpeech.end > 0, audio.lowerBound >= liveCallerSpeech.end {
            let explicitSourceChanged = explicitSource != nil && explicitSource != liveCallerSpeech.source
            let incompletePrev = VoiceBehaviorClassifier.isIncompleteNoiseOrSourcePrefix(liveCallerSpeech.text)
            let preceding = VoiceBehaviorClassifier.speechParts(liveCallerSpeech.text)
            let joined = VoiceBehaviorClassifier.speechParts(liveCallerSpeech.text + text)
            let afterAcknowledgment = preceding.allSatisfy(VoiceBehaviorClassifier.backchannels.contains)
                && !joined.allSatisfy(VoiceBehaviorClassifier.backchannels.contains)
            let afterStop = VoiceBehaviorClassifier.isCancelPhrase(preceding) && !VoiceBehaviorClassifier.isCancelPhrase(joined)
            let prevIntent = VoiceBehaviorClassifier.classify(text: liveCallerSpeech.text, source: liveCallerSpeech.source)
            let joinedIntent = VoiceBehaviorClassifier.classify(text: liveCallerSpeech.text + text, source: explicitSource ?? liveCallerSpeech.source)
            let afterTerminal: Bool = if !incompletePrev {
                switch prevIntent {
                case .noise, .nonOwner, .quietOnly, .pauseActions, .resumeActions, .progressQuery:
                    joinedIntent != prevIntent
                case .backchannel, .cancelTask, .command:
                    false
                }
            } else {
                false
            }
            if explicitSourceChanged || (preceding.isEmpty && !incompletePrev) || afterAcknowledgment || afterStop || afterTerminal || audio.lowerBound - liveCallerSpeech.end >= 600 {
                liveCallerSpeech.begin(itemID: nil)
            }
        }
        liveCallerSpeech.append(text, audio: audio, received: lastActivity)
    }

    private func cancelLiveTask() {
        liveDelegations = liveDelegations.mapValues { $0.canRunTools ? .cancelled : $0 }
        liveHasCancellation = true
        goalTracker.markActiveGoalStopped()
        actionGate = .active
        for operation in livePhoneOperations.values { operation.cancel() }
        activeResponse = nil
        wantsResponse = false
        awaitingAnswer = false
        requestedAnswer = nil
        liveContinuationAfter = nil
        liveAwaitingPlayback = false
    }

    private enum ScreenAttachmentOutcome {
        case none
        case liveDescribed(chars: Int)
        case liveFailed(String)
        case liveUnavailable(String)
        case liveSkipped(String)
        case realtimeImageFailed(String)

        var logTag: String? {
            switch self {
            case .none: nil
            case .liveDescribed(let chars): "desc=ok(\(chars)c)"
            case .liveFailed(let reason): "desc=failed(\(reason))"
            case .liveUnavailable(let reason): "desc=unavailable(\(reason))"
            case .liveSkipped(let reason): "desc=skipped(\(reason))"
            case .realtimeImageFailed(let reason): "image=failed(\(reason))"
            }
        }
    }

    private static func screenFailureNote(_ prefix: String, reason: String) -> String {
        "\n\(prefix): \(reason). Use the screen elements above if available, and tell the user honestly if visual details are missing."
    }

    private func completeControl(_ call: VoiceCall, state: VoiceCall.State, output: String) {
        if state == .failed { goalTracker.recordStepCancelled(callID: call.id) }
        var result = call
        if result.receiptGoalID.isEmpty { result.receiptGoalID = activeGoalID(for: result) }
        result.state = state
        result.output = output
        result.finished = Date()
        let itemEvent = usesLive ? "response.item.create" : "conversation.item.create"
        let sent = ready && link?.send(["type": itemEvent, "item": [
            "type": "function_call_output", "call_id": call.id, "output": output,
        ]]) == true
        result.toolDelivery = sent ? .delivered : .failed(reason: "data channel send failed", retryable: false)
        result.toolDeliverySession = sent ? session : nil
        result.observationDelivery = .skipped(reason: "control")
        result.result = VoiceStepResult.make(goalID: result.receiptGoalID, status: state == .done ? .incomplete : .blocked, message: output, evidenceID: nil)
        result.delivered = sent
        if let index = calls.firstIndex(where: { $0.id == call.id }) { calls[index] = result }
        else { calls.append(result) }
        log.add("voice", "tool \(call.name) \(state == .done ? "done" : "failed") | control: \(Self.sanitizeLogText(output, limit: 120))")
        if phase == .thinking, !answerDue { phase = .listening }
        endIfDone()
    }

    private static let stoppedStep = "The user cancelled the task. This step did not run."

    private func resumeLiveAudio(_ link: VoiceConnection) {
        guard liveSpeechStopped else { return }
        liveSpeechStopped = false
        link.setRemoteVolume(muted || quietMode ? 0 : 1)
    }

    private func pausePhoneActions(on link: VoiceConnection) {
        let alreadyPaused = actionGate == .paused
        trace("phone actions paused by voice command")
        actionGate = .paused
        for operation in livePhoneOperations.values { operation.cancel() }
        if !alreadyPaused, ready, !usesCodexLive { link.send(note(VoiceBehaviorNotes.paused)) }
    }

    private func resumePhoneActions(on link: VoiceConnection) {
        trace("phone actions resumed by voice command")
        actionGate = .active
        liveSpeechStopped = false
        link.setRemoteVolume(muted || quietMode ? 0 : 1)
        if ready, !usesCodexLive { link.send(note(VoiceBehaviorNotes.resumed)) }
    }

    private func handleProgressQuery(on link: VoiceConnection) {
        trace("progress query recognized; task continues")
        if phase == .speaking { markInterrupted() }
        restoreAudio(on: link)
        if ready, !usesCodexLive { link.send(note(VoiceBehaviorNotes.progress)) }
    }

    private func restoreAudio(on link: VoiceConnection) {
        liveSpeechStopped = false
        quietMode = false
        link.setRemoteVolume(muted ? 0 : 1)
    }

    private func beginUserTurn() {
        hasUserTurnInSession = true
        currentGoalSequence += 1
        currentGoalID = "g-\(session)-\(currentGoalSequence)"
    }

    private func activeGoalID(for call: VoiceCall) -> String {
        if let goalID = call.goalID { return goalID.rawValue }
        if hasUserTurnInSession { return currentGoalID }
        return "g-\(call.session)-\(call.sequence)"
    }

    private func handleLiveClassifiedSpeech(on link: VoiceConnection) {
        if VoiceBehaviorClassifier.isIncompleteNoiseOrSourcePrefix(liveCallerSpeech.text) { return }
        if quietMode, VoiceBehaviorClassifier.isQuietPreservingControlPrefix(liveCallerSpeech.text) { return }
        let intent = VoiceBehaviorClassifier.classify(text: liveCallerSpeech.text, source: liveCallerSpeech.source)
        switch intent {
        case .nonOwner, .noise, .backchannel:
            return
        case .cancelTask:
            trace("reply stop requested by recognized voice command")
            quietMode = false
            actionGate = .active
            if appAudio == nil { cancelLiveTask() }
            let stopped = appAudio == nil ? "The user stopped the reply and cancelled the phone task." : "The user stopped the reply."
            stopLivePlayback(on: link, note: stopped + " Drop the reply and stay silent until a new request.", forceNote: true)
        case .quietOnly:
            trace("speech quieted by voice command; actions continue")
            quietLiveSpeech(on: link)
        case .pauseActions:
            pausePhoneActions(on: link)
        case .resumeActions:
            resumePhoneActions(on: link)
        case .progressQuery:
            handleProgressQuery(on: link)
        case .command:
            if phase == .speaking { markInterrupted() }
            restoreAudio(on: link)
            beginUserTurn()
            if appAudio == nil, !VoiceTaskRelationClassifier.isSpokenAffirmation(liveCallerSpeech.text) {
                let partialID = liveCallerSpeech.itemID ?? "live-partial-\(session)"
                activeLivePartialItemID = partialID
                goalTracker.ingestPartialUtterance(text: liveCallerSpeech.text, itemID: partialID,
                                                  source: liveCallerSpeech.goalSource ?? defaultUtteranceSource, replace: true)
            }
            let moment = time.moment()
            if !answerDue, phase != .thinking { beginTurn(at: moment) }
            else if clock.call == nil { refreshTurnSaid(at: moment) }
            recordHeard(at: moment, transcript: liveCallerSpeech.text)
        }
    }

    private func suppressRealtimeTurnReply(on link: VoiceConnection, cancelActive: Bool) {
        if manualRealtimeTurns, pendingRealtimeTurns > 0 { pendingRealtimeTurns -= 1 }
        if cancelActive, !realtimeResponseIsToolContinuation {
            if activeResponse != nil {
                link.send(["type": "response.cancel"])
                link.send(["type": "output_audio_buffer.clear"])
            } else if awaitingAnswer || requestedAnswer != nil {
                cancelNextRealtimeResponse = true
                link.send(["type": "output_audio_buffer.clear"])
            }
        }
        if !wantsResponse && !realtimeResponseIsToolContinuation {
            awaitingAnswer = false
            if !cancelNextRealtimeResponse { requestedAnswer = nil }
        }
        phase = calls.contains { $0.state == .running } ? .thinking : .listening
        endIfDone()
    }

    private func handleRealtimeTranscript(intent: VoiceTurnIntent, on link: VoiceConnection) {
        switch intent {
        case .nonOwner(let source):
            realtimeTurnDisposition = .nonOwner(source)
            blockedRealtimeResponseID = activeResponse
            suppressRealtimeTurnReply(on: link, cancelActive: false)
        case .noise:
            trace("noise turn ended quietly without touching running task")
            realtimeTurnDisposition = .noise
            blockedRealtimeResponseID = activeResponse
            suppressRealtimeTurnReply(on: link, cancelActive: true)
        case .quietOnly:
            trace("speech quieted by voice command; actions continue")
            quietMode = true
            if phase == .speaking { markInterrupted() }
            link.setRemoteVolume(0)
            suppressRealtimeTurnReply(on: link, cancelActive: true)
            if ready { link.send(note(VoiceBehaviorNotes.quietRealtime)) }
        case .pauseActions:
            pausePhoneActions(on: link)
        case .resumeActions:
            resumePhoneActions(on: link)
        case .progressQuery:
            handleProgressQuery(on: link)
        case .cancelTask:
            quietMode = false
            actionGate = .active
            realtimeTurnDisposition = .normal
            blockedRealtimeResponseID = nil
            cancelNextRealtimeResponse = false
        case .command:
            realtimeTurnDisposition = .normal
            blockedRealtimeResponseID = nil
            cancelNextRealtimeResponse = false
            restoreAudio(on: link)
        case .backchannel:
            realtimeTurnDisposition = .normal
            blockedRealtimeResponseID = nil
        }
    }

    /// Runs a call once. The same call_id again (a repeated event) is ignored.
    private func run(_ call: VoiceCall, awaitingUtteranceTranscript: Bool = false) {
        guard !calls.contains(where: { $0.id == call.id }) else { return }
        if appAudio != nil {
            refuseMediaTool(call)
            return
        }
        if !usesLive {
            switch realtimeTurnDisposition {
            case .normal: break
            case .nonOwner(let source):
                completeControl(call, state: .failed, output: source.refusal)
                return
            case .noise:
                completeControl(call, state: .failed, output: VoiceBehaviorNotes.noiseStep)
                return
            }
        }
        if usesLive, let refusal = call.delegation.flatMap({ liveDelegations[$0] })?.refusal {
            completeControl(call, state: .failed, output: refusal)
            return
        }
        if usesLive, call.name == VoiceDirect.cancelCurrentTask {
            trace("phone task cancellation requested by model tool")
            if call.delegation.flatMap({ liveDelegations[$0] }) != .cancelled { cancelLiveTask() }
            completeControl(call, state: .done, output: "Cancelled further steps. A phone action already running may finish.")
            return
        }
        if actionGate == .paused {
            trace("phone tool blocked while actions are paused: \(call.name)")
            completeControl(call, state: .failed, output: VoiceBehaviorNotes.pausedStep)
            return
        }
        if stopped(call) {
            completeControl(call, state: .failed, output: Self.stoppedStep)
            return
        }
        var call = call
        nextCallSequence += 1
        call.sequence = nextCallSequence
        call.receiptGoalID = activeGoalID(for: call)
        call.silentResult = usesLive && liveSpeechStopped
        if hadPriorSession && !hasUserTurnInSession && Self.isMutatingAction(call.name, arguments: call.arguments),
           let prior = calls.last(where: {
               $0.session < call.session
                   && $0.name == call.name
                   && Self.canonicalArguments($0.arguments) == Self.canonicalArguments(call.arguments)
                   && $0.state != .failed
           }) {
            call.state = .done
            call.output = "This action already ran before reconnecting (call \(prior.id)). Do not run it again; use the previous result."
            call.observationRequirement = .structuredOnly
            call.observationDelivery = .skipped(reason: "duplicate_after_reconnect")
            call.result = VoiceStepResult.make(goalID: call.receiptGoalID, status: .blocked, message: call.output, evidenceID: nil)
            call.finished = Date()
            calls.append(call)
            logObservationCorrelation(call, note: "duplicate_blocked")
            deliver(calls.count - 1)
            return
        }
        let proposal = VoiceToolProposal(
            call: call,
            goalID: call.goalID,
            goalRevision: call.goalRevision,
            source: call.utteranceSource ?? defaultUtteranceSource,
            awaitingUtteranceTranscript: awaitingUtteranceTranscript
        )
        switch goalTracker.admit(proposal, session: session) {
        case .allow(let goalID, let revision):
            call.goalID = goalID
            call.receiptGoalID = goalID.rawValue
            call.goalRevision = revision
        case .deny(let reason, let code, let goalID, let revision):
            log.add("voice", "goal gate denied \(call.name) (\(call.id), goal \(goalID?.rawValue ?? "none") r\(revision ?? 0)): \(code.rawValue)")
            completeControl(call, state: .failed, output: reason)
            let waitForTranscript = code == .awaitingUtteranceTranscript
                || (code == .partialUtteranceRequiresCompletion && awaitingUtteranceTranscript)
            if waitForTranscript, !usesLive {
                deferredTranscriptResponse = true
            }
            if code != .goalStopped, code != .unauthorizedSource, !waitForTranscript,
               (!usesLive || !liveSpeechStopped) {
                wantsResponse = true
                flush()
            }
            return
        }
        calls.append(call)
        let local = localTools.contains(call.name)
        let localMacTool = local && macForward.handlesTool(call.name)
        let bridge = bridge
        let callActionHost: VoiceActionHost = localMacTool ? .macTools : (local ? .phoneLocal : (bridge != nil ? .macTools : .none))
        let actionIndex = recordActionStart(call: call, actionHost: callActionHost, at: time.moment())
        let turnForCall = clock.turn
        let targetForCall = clock.target
        let hadPriorEffective = clock.firstEffectiveAction != nil
        phase = .thinking
        lines.append(VoiceLine(role: .tool, text: Self.describe(call)))
        let goalTag = call.goalID.map { " [goal \($0) r\(call.goalRevision ?? 1)]" } ?? ""
        log.add("voice", "tool \(call.name)\(goalTag) \(call.arguments)")
        let live = usesLive
        let describeScreen = liveScreenDescription
        Task {
            if stopped(call) {
                completeControl(call, state: .failed, output: Self.stoppedStep)
                return
            }
            if live, call.session == session, let id = call.delegation {
                if case .awaitingFirstTool(let audio, let fallback) = liveDelegations[id] {
                    // Two delegations can arrive before either tool starts.
                    if fallback != nil && liveCallerSpeech.executedAudio.contains(where: audio.overlaps) {
                        liveDelegations[id] = .duplicate
                    } else {
                        liveCallerSpeech.executedAudio.insert(audio)
                        if let fallback { liveCallerSpeech.remember(fallback) }
                        liveDelegations[id] = .active
                    }
                }
                if let refusal = liveDelegations[id]?.refusal {
                    completeControl(call, state: .failed, output: refusal)
                    return
                }
            }
            let operation = PhoneOperationCancellation()
            livePhoneOperations[call.id] = operation
            defer { livePhoneOperations.removeValue(forKey: call.id) }
            startedCallIDs.insert(call.id)
            openingCapture?.audio.markPhoneActionStarted(session: call.session)
            var state = VoiceCall.State.done
            var output: String
            var screen: Data?
            var dispatchMoment = time.moment()
            var hostDurationMS = 0
            var bridgeMS: Int? = nil
            var roundtripMS: Int? = nil
            var checkedTap = call.name != "tap_text"
            var bridgeObservationSource: String? = nil
            var bridgeEffective: Bool? = nil
            var bridgeConfirmed: Bool? = nil
            var waitingForOwner = false
            var deviceGeneration: UInt64 = 0
            var actionFinishedAt: Date?
            var evidenceSourceAt: Date?
            var pendingEvidenceID: String?
            var staleRejected = false
            if localMacTool {
                dispatchMoment = time.moment()
                let answer = await callMacForwardTool(name: call.name, arguments: call.arguments)
                hostDurationMS = VoiceTurnTiming.elapsedMS(from: dispatchMoment, to: time.moment())
                output = answer.text.count > 6000 ? String(answer.text.prefix(6000)) + "…" : answer.text
                if answer.failed { state = .failed }
            } else if local, Self.phoneTools.contains(call.name) {
                dispatchMoment = time.moment()
                var answer = await runPhoneToolResult(call.name, arguments: call.arguments, cancellation: operation)
                hostDurationMS = VoiceTurnTiming.elapsedMS(from: dispatchMoment, to: time.moment())
                waitingForOwner = answer.waitingForOwner
                deviceGeneration = answer.actionGeneration
                actionFinishedAt = answer.actionFinishedAt
                evidenceSourceAt = answer.evidenceSourceAt ?? Self.parseReadTimestamp(in: answer.text)
                if answer.screenshotIsStale || Self.isStaleFromTimestamps(answer) {
                    answer.screen = nil
                    answer.evidenceID = nil
                    staleRejected = true
                    for _ in 0..<Self.maxStaleReobservations {
                        guard call.session == session, !stopped(call) else { break }
                        let fresh = await runPhoneToolResult("look", arguments: "{}", cancellation: operation)
                        if !fresh.failed, !fresh.screenshotIsStale,
                           !Self.isStaleFromTimestamps(fresh, against: actionFinishedAt),
                           let freshScreen = fresh.screen, !freshScreen.isEmpty {
                            answer.screen = freshScreen
                            answer.screenshotIsStale = false
                            evidenceSourceAt = fresh.evidenceSourceAt ?? Self.parseReadTimestamp(in: fresh.text)
                            deviceGeneration = max(deviceGeneration, fresh.actionGeneration)
                            pendingEvidenceID = fresh.evidenceID ?? "obs-\(UUID().uuidString.prefix(8).lowercased())"
                            staleRejected = false
                            break
                        }
                    }
                }
                output = answer.text.count > 6000 ? String(answer.text.prefix(6000)) + "…" : answer.text
                screen = answer.screen
                if pendingEvidenceID == nil, let screen, !screen.isEmpty, !staleRejected {
                    pendingEvidenceID = answer.evidenceID ?? "obs-\(UUID().uuidString.prefix(8).lowercased())"
                }
                if answer.failed { state = .failed }
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state = .failed
                    output = "error: \(call.name) returned empty output"
                }
            } else if local {
                dispatchMoment = time.moment()
                output = Self.localTool(call.name)
                hostDurationMS = VoiceTurnTiming.elapsedMS(from: dispatchMoment, to: time.moment())
            } else if let bridge {
                var macRoundtripMS = 0
                do {
                    let firstStart = time.moment()
                    dispatchMoment = firstStart
                    var result = try await bridge.run(
                        callID: call.id, name: call.name, arguments: call.arguments,
                        targetCondition: targetForCall?.jsonPayload, afterAction: hadPriorEffective
                    )
                    macRoundtripMS += VoiceTurnTiming.elapsedMS(from: firstStart, to: time.moment())
                    if let ms = result.ms { bridgeMS = (bridgeMS ?? 0) + ms }
                    var note = ""
                    if result.state == "check", let target = result.target {
                        if stopped(call) {
                            completeControl(call, state: .failed, output: Self.stoppedStep)
                            return
                        }
                        // A tap: Poki's approval rules first, and the owner's OK on the phone when they ask for it.
                        let app = result.app
                        let pendingReason = SensitivityRules().voiceStepReason(
                            label: target.says,
                            appBundleID: app?.bundle_id,
                            appName: app?.name
                        ) ?? (target.says.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "tapping an unreadable control" : nil)
                        let pendingApprovalID = "bridge-tap-\(call.id)"
                        if let pendingReason {
                            setPendingOnDeviceApproval(id: pendingApprovalID, reason: pendingReason)
                        }
                        defer {
                            if pendingReason != nil {
                                clearPendingOnDeviceApproval(id: pendingApprovalID)
                            }
                        }
                        let clearance = await clearTap(target.says, app?.bundle_id, app?.name)
                        if stopped(call) {
                            completeControl(call, state: .failed, output: Self.stoppedStep)
                            return
                        }
                        if clearance.mayTap {
                            if case .approved(let why) = clearance { note = "The user allowed it on the phone (\(why)). "; log.add("voice", "tap approved: \(why)") }
                            var checked = ["text": target.text]
                            checked["app"] = app?.bundle_id
                            checkedTap = true
                            let tapStart = time.moment()
                            dispatchMoment = tapStart
                            let sameTurn = call.session == session && clock.turn == turnForCall
                            let tapTarget = sameTurn ? (clock.target ?? targetForCall) : targetForCall
                            let tapAfterAction = sameTurn ? (hadPriorEffective || clock.firstEffectiveAction != nil) : hadPriorEffective
                            result = try await bridge.run(
                                callID: call.id, name: call.name, arguments: call.arguments, checked: checked,
                                targetCondition: tapTarget?.jsonPayload, afterAction: tapAfterAction
                            )
                            macRoundtripMS += VoiceTurnTiming.elapsedMS(from: tapStart, to: time.moment())
                            if let ms = result.ms { bridgeMS = (bridgeMS ?? 0) + ms }
                        } else {
                            checkedTap = false
                            result = Self.refused(clearance)
                            waitingForOwner = true
                            log.add("voice", "tap not sent: \(result.output)")
                        }
                    }
                    bridgeObservationSource = result.observation_source
                    bridgeEffective = result.effective_action
                    bridgeConfirmed = result.target_confirmed
                    roundtripMS = macRoundtripMS
                    hostDurationMS = bridgeMS ?? macRoundtripMS
                    output = note + result.output
                    if VoicePhoneResult.detectWaitingForOwner(in: output) { waitingForOwner = true }
                    if result.state != "done" { state = .failed }
                } catch {
                    macRoundtripMS += VoiceTurnTiming.elapsedMS(from: dispatchMoment, to: time.moment())
                    roundtripMS = macRoundtripMS
                    hostDurationMS = bridgeMS ?? macRoundtripMS
                    // The bridge may have run it; never send it again. The model hears that the outcome is unknown.
                    output = "unknown: the bridge did not answer (\(error.localizedDescription)); the action may have run. Read the screen before trying again."
                    state = .failed
                }
            } else {
                output = "error: no voice bridge"
                state = .failed
            }
            if actionFinishedAt == nil, Self.isMutatingAction(call.name, arguments: call.arguments) {
                actionFinishedAt = time.now()
            }
            let rawToolOutput = output
            var screenOutcome = ScreenAttachmentOutcome.none
            let screenBytes = screen?.count
            var deliveredScreenURL: String?
            var observationDelivery: VoiceDeliveryStatus = .skipped(reason: "no_screenshot")
            let observationRequirement: VoiceObservationRequirement = (screen != nil || staleRejected) ? .visualConfirmation : .structuredOnly
            if staleRejected {
                let reason = "stale pre-action screenshot rejected"
                output += Self.screenFailureNote(live ? "Current screen description failed" : "Screenshot unavailable", reason: reason)
                screenOutcome = live ? .liveFailed(reason) : .realtimeImageFailed(reason)
                observationDelivery = .failed(reason: reason, retryable: false)
                pendingEvidenceID = nil
            } else if live, let screen {
                if let describeScreen {
                    if call.session != session || !ready || stopped(call) {
                        let reason = stopped(call) ? "cancelled" : "session closed"
                        screenOutcome = .liveSkipped(reason)
                        observationDelivery = .skipped(reason: reason)
                        pendingEvidenceID = nil
                    } else {
                        switch VoiceScreen.encodeDataURL(screen) {
                        case .ok(let image):
                            do {
                                let description = try await describeScreen(image).trimmingCharacters(in: .whitespacesAndNewlines)
                                if description.isEmpty {
                                    let reason = "screen description returned empty text"
                                    output += Self.screenFailureNote("Current screen description failed", reason: reason)
                                    screenOutcome = .liveFailed(reason)
                                    observationDelivery = .failed(reason: reason, retryable: false)
                                    pendingEvidenceID = nil
                                } else {
                                    output += "\nCurrent screen description: " + description
                                    screenOutcome = .liveDescribed(chars: description.count)
                                    observationDelivery = .delivered
                                    pendingEvidenceID = pendingEvidenceID ?? "desc-\(call.id)"
                                }
                            } catch {
                                let reason = Self.screenDescriptionFailureReason(for: error)
                                output += Self.screenFailureNote("Current screen description failed", reason: reason)
                                screenOutcome = .liveFailed(reason)
                                observationDelivery = .failed(reason: reason, retryable: false)
                                pendingEvidenceID = nil
                            }
                        case .empty:
                            let reason = "screenshot image was empty"
                            output += Self.screenFailureNote("Current screen description failed", reason: reason)
                            screenOutcome = .liveFailed(reason)
                            observationDelivery = .failed(reason: reason, retryable: false)
                            pendingEvidenceID = nil
                        case .invalidImage(let bytes):
                            let reason = "screenshot (\(bytes) bytes) could not be encoded as JPEG"
                            output += Self.screenFailureNote("Current screen description failed", reason: reason)
                            screenOutcome = .liveFailed(reason)
                            observationDelivery = .failed(reason: reason, retryable: false)
                            pendingEvidenceID = nil
                        case .tooLarge(let bytes):
                            let reason = "screenshot (\(bytes) bytes) exceeded the upload size limit after compression"
                            output += Self.screenFailureNote("Current screen description failed", reason: reason)
                            screenOutcome = .liveFailed(reason)
                            observationDelivery = .failed(reason: reason, retryable: false)
                            pendingEvidenceID = nil
                        }
                    }
                } else {
                    output += "\nScreenshot descriptions require an HTTPS voice bridge. Use the screen elements."
                    screenOutcome = .liveUnavailable("HTTPS voice bridge required")
                    observationDelivery = .skipped(reason: "https_bridge_required")
                    pendingEvidenceID = nil
                }
            } else if !live, let screen {
                let imageLimit = VoiceScreen.base64Limit(forMaxMessageBytes: link?.maxDataChannelMessageBytes)
                switch VoiceScreen.encodeDataURL(screen, limit: imageLimit) {
                case .ok(let image):
                    deliveredScreenURL = image
                    observationDelivery = .pending
                    pendingEvidenceID = pendingEvidenceID ?? "obs-\(UUID().uuidString.prefix(8).lowercased())"
                case .empty:
                    let reason = "screenshot image was empty"
                    output += Self.screenFailureNote("Screenshot unavailable", reason: reason)
                    screenOutcome = .realtimeImageFailed(reason)
                    observationDelivery = .failed(reason: reason, retryable: false)
                    pendingEvidenceID = nil
                case .invalidImage(let bytes):
                    let reason = "screenshot (\(bytes) bytes) could not be encoded as JPEG"
                    output += Self.screenFailureNote("Screenshot unavailable", reason: reason)
                    screenOutcome = .realtimeImageFailed(reason)
                    observationDelivery = .failed(reason: reason, retryable: false)
                    pendingEvidenceID = nil
                case .tooLarge(let bytes):
                    let reason = "screenshot (\(bytes) bytes) exceeded the data channel size limit after compression"
                    output += Self.screenFailureNote("Screenshot unavailable", reason: reason)
                    screenOutcome = .realtimeImageFailed(reason)
                    observationDelivery = .failed(reason: reason, retryable: false)
                    pendingEvidenceID = nil
                }
            }
            let endMoment = time.moment()
            let usedLiveVision: Bool
            if case .liveDescribed = screenOutcome { usedLiveVision = true } else { usedLiveVision = false }
            let observationSource = VoiceTurnTiming.observationSource(
                name: call.name, actionHost: callActionHost, state: state,
                output: output, hasScreen: screen != nil, usedLiveVision: usedLiveVision,
                bridgeSource: bridgeObservationSource
            )
            let effective = VoiceTurnTiming.didTakeEffect(
                name: call.name, arguments: call.arguments, actionHost: callActionHost,
                state: state, output: output, checkedTap: checkedTap, bridgeEffective: bridgeEffective
            )
            let sameTurn = call.session == session && clock.turn == turnForCall
            let resolvedTarget = sameTurn ? (clock.target ?? targetForCall) : targetForCall
            let resolvedHadPriorEffective = sameTurn ? (hadPriorEffective || clock.firstEffectiveAction != nil) : hadPriorEffective
            let confirmed = VoiceTurnTiming.isTargetIndependentlyConfirmed(
                name: call.name, actionHost: callActionHost, state: state, output: output,
                observationSource: observationSource, target: resolvedTarget,
                effective: effective, hasPriorEffectiveAction: resolvedHadPriorEffective,
                bridgeConfirmed: bridgeConfirmed
            )
            let callTiming = VoiceCallTiming(
                actionIndex: actionIndex, actionHost: callActionHost, observationSource: observationSource,
                dispatchMoment: dispatchMoment, endMoment: endMoment, hostDurationMS: hostDurationMS,
                bridgeMS: bridgeMS, roundtripMS: roundtripMS, effective: effective, confirmed: confirmed
            )
            let stepResult = Self.classifyStepResult(
                call: call,
                state: state,
                rawToolOutput: rawToolOutput,
                waitingForOwner: waitingForOwner,
                localPhoneTool: local && Self.phoneTools.contains(call.name),
                live: live,
                observationRequirement: observationRequirement,
                observationDelivery: observationDelivery,
                screenOutcome: screenOutcome,
                pendingEvidenceID: pendingEvidenceID
            )
            finish(call.id, state: state, output: output, rawToolOutput: rawToolOutput,
                   screenDataURL: deliveredScreenURL, screenBytes: screenBytes, screenOutcome: screenOutcome,
                   deviceGeneration: deviceGeneration, actionFinishedAt: actionFinishedAt,
                   evidenceSourceAt: evidenceSourceAt, observationRequirement: observationRequirement,
                   observationDelivery: observationDelivery, pendingEvidenceID: pendingEvidenceID, result: stepResult,
                   timing: callTiming)
        }
    }

    private static let mediaToolRefusal = "This is a media question. Phone tools are unavailable. Answer the user's question from the media excerpt."

    private func runPhoneToolResult(_ name: String, arguments: String, cancellation: PhoneOperationCancellation?) async -> VoicePhoneResult {
        guard appAudio == nil else {
            log.add("voice", "tool refused during media questions")
            return VoicePhoneResult(text: Self.mediaToolRefusal, failed: true, screen: nil)
        }
        if let phoneToolResult {
            return await phoneToolResult(name, arguments, cancellation)
        }
        return VoicePhoneResult(await phoneTool(name, arguments, cancellation))
    }

    private func refuseMediaTool(_ call: VoiceCall) {
        log.add("voice", "tool refused during media questions")
        let item: [String: Any] = ["type": "function_call_output", "call_id": call.id,
                                  "output": Self.mediaToolRefusal]
        let event = usesLive ? "response.item.create" : "conversation.item.create"
        if link?.send(["type": event, "item": item]) == true, !usesLive {
            wantsResponse = true
            flush()
        }
    }

    private func finish(_ id: String, state: VoiceCall.State, output: String, rawToolOutput: String? = nil,
                        screenDataURL: String? = nil, screenBytes: Int? = nil, screenOutcome: ScreenAttachmentOutcome = .none,
                        deviceGeneration: UInt64 = 0, actionFinishedAt: Date? = nil, evidenceSourceAt: Date? = nil,
                        observationRequirement: VoiceObservationRequirement = .structuredOnly,
                        observationDelivery: VoiceDeliveryStatus = .skipped(reason: "no_screenshot"),
                        pendingEvidenceID: String? = nil, result: VoiceStepResult? = nil,
                        timing: VoiceCallTiming? = nil) {
        guard let index = calls.firstIndex(where: { $0.id == id }) else { return }
        let outcome = goalTracker.recordStepFinished(callID: id, state: state, output: rawToolOutput ?? output)
        calls[index].state = state
        calls[index].outcomeUnknown = outcome == .unknown
        calls[index].output = output
        calls[index].screenDataURL = screenDataURL
        calls[index].deviceGeneration = deviceGeneration
        calls[index].actionFinishedAt = actionFinishedAt
        calls[index].evidenceSourceAt = evidenceSourceAt
        calls[index].observationRequirement = observationRequirement
        calls[index].observationDelivery = observationDelivery
        calls[index].pendingEvidenceID = pendingEvidenceID
        calls[index].result = result
        let endMoment = timing?.endMoment ?? time.moment()
        calls[index].finished = endMoment.date
        if let timing {
            recordActionEnd(call: calls[index], state: state, timing: timing)
        } else {
            clock.record(.toolDone, at: endMoment)
        }
        let summary = Self.summarizeToolOutput(tool: calls[index].name, rawOutput: rawToolOutput ?? output,
                                               outputChars: output.count, state: state,
                                               screenBytes: screenBytes, screenOutcome: screenOutcome)
        let label = outcome == .unknown ? "unknown" : (state == .done ? "done" : "failed")
        log.add("voice", "tool \(calls[index].name) \(label) | \(summary)")
        logObservationCorrelation(calls[index], note: "finished")
        if calls[index].silentResult {
            if phase == .thinking, !answerDue { phase = .listening }
            endIfDone()
            return
        }
        deliver(index)
    }

    private static func startupErrorCode(for error: Error) -> String {
        if let voiceError = error as? VoiceError {
            switch voiceError {
            case .realtime(let code, _):
                switch code {
                case 400: return "upstream_bad_request"
                case 401, 403: return "upstream_auth"
                case 429: return "upstream_rate_limit"
                case 500...: return "upstream_server_error"
                case 400..<500: return "upstream_client_error"
                default: return "upstream_error"
                }
            case .bridge(let code, _):
                switch code {
                case 404: return "bridge_not_found"
                case 400: return "bridge_bad_request"
                case 401, 403: return "bridge_auth"
                case 429: return "bridge_rate_limit"
                case 500...: return "bridge_server_error"
                case 400..<500: return "bridge_client_error"
                default: return "bridge_error"
                }
            case .noBridge: return "no_bridge"
            case .appAudioNeedsKeyOrBridge: return "app_audio_needs_key_or_bridge"
            case .timeout: return "timeout"
            case .noPath: return "no_path"
            case .noWebRTC: return "no_webrtc"
            case .noOffer: return "no_offer"
            }
        }
        if let codexError = error as? CodexVoice.Failure {
            switch codexError {
            case .unavailable: return "codex_unavailable"
            case .signIn: return "codex_sign_in"
            case .ended: return "codex_ended"
            case .timedOut: return "codex_timed_out"
            case .backendFailed: return "codex_backend_failed"
            }
        }
        if let urlError = error as? URLError {
            return urlError.code == .timedOut ? "timeout" : "network_error"
        }
        return "startup_error"
    }

    private static func sanitizeLogText(_ text: String, limit: Int) -> String {
        let scrubbed = VoiceDirect.scrubSecrets(text)
        let compact = scrubbed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard compact.count > limit else { return compact }
        return String(compact.prefix(limit)) + "…"
    }

    private static func screenDescriptionFailureReason(for error: Error) -> String {
        if let voiceError = error as? VoiceError {
            switch voiceError {
            case .realtime(let code, let reason):
                let clean = sanitizeLogText(reason, limit: 140)
                switch code {
                case 400: return "vision request was rejected (400: \(clean))"
                case 401, 403: return "authentication failed (\(code): \(clean))"
                case 404: return "vision model or endpoint unavailable (404: \(clean))"
                case 408, 504: return "vision service timed out (\(code): \(clean))"
                case 429: return "rate limit reached (429: \(clean))"
                case 502 where clean.localizedCaseInsensitiveContains("no screen description"):
                    return "empty screen description (\(clean))"
                default: return "vision service failed (\(code): \(clean))"
                }
            case .bridge(let code, let reason):
                let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                let clean = sanitizeLogText(trimmed?.isEmpty == false ? trimmed! : "no reason given", limit: 140)
                if (300..<400).contains(code) {
                    return "the HTTPS voice bridge redirected the screenshot request, which Poki blocks"
                }
                if code == 400 {
                    return "the voice bridge rejected the screenshot request (400: \(clean))"
                }
                if code == 404 {
                    let lower = trimmed?.lowercased() ?? ""
                    if lower.isEmpty || lower == "not found" || lower == "unknown token" {
                        return "the voice bridge address or token was not recognized (404)"
                    }
                    return "upstream or bridge endpoint unavailable (404: \(clean))"
                }
                return "the voice bridge failed (\(code): \(clean))"
            default:
                return sanitizeLogText(voiceError.localizedDescription, limit: 180)
            }
        }
        if error is DecodingError {
            return "the voice bridge returned an unreadable screen description response"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "the screenshot description request timed out"
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return "could not reach the screenshot description server (network error)"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return "TLS connection failed for screenshot description"
            default:
                return sanitizeLogText(urlError.localizedDescription, limit: 180)
            }
        }
        return sanitizeLogText(error.localizedDescription, limit: 180)
    }

    private static func summarizeToolOutput(tool: String, rawOutput: String, outputChars: Int, state: VoiceCall.State,
                                            screenBytes: Int?, screenOutcome: ScreenAttachmentOutcome) -> String {
        let lines = rawOutput.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let isElementLine: (String) -> Bool = { line in
            guard let space = line.firstIndex(of: " "), space != line.startIndex else { return false }
            return line[..<space].allSatisfy(\.isASCII) && line[..<space].allSatisfy(\.isNumber)
        }
        let elementCount = lines.filter(isElementLine).count
        var metrics = ["chars=\(outputChars)", "elements=\(elementCount)", "screen=\(screenBytes.map { "\($0)B" } ?? "none")"]
        if let tag = screenOutcome.logTag { metrics.append(tag) }

        var headers: [String] = []
        for line in lines {
            if isElementLine(line) { break }
            if line.hasPrefix("app: ") {
                let appHeader = line.components(separatedBy: "   read:").first ?? line
                headers.append(sanitizeLogText(appHeader, limit: 100))
            } else if line.hasPrefix("poki: ") {
                let firstSentence = line.firstIndex(of: ".").map { String(line[...$0]) } ?? line
                headers.append(sanitizeLogText(firstSentence, limit: 100))
            } else if line.hasPrefix("screen: ") {
                headers.append(sanitizeLogText(line, limit: 80))
            } else if line.hasPrefix("screenshot: none") {
                headers.append(sanitizeLogText(line, limit: 100))
            } else if line.hasPrefix("error: ") || line.hasPrefix("not_sent: ") || line.hasPrefix("unknown: ") {
                headers.append(sanitizeLogText(line, limit: 160))
            }
        }
        if headers.isEmpty {
            if state == .failed, let first = lines.first(where: { !$0.isEmpty }) {
                headers.append(sanitizeLogText(first, limit: 160))
            } else if tool == "get_ios_version", let first = lines.first(where: { !$0.isEmpty }) {
                headers.append(sanitizeLogText(first, limit: 120))
            }
        }
        let metricText = metrics.joined(separator: " ")
        return headers.isEmpty ? metricText : "\(metricText) | \(headers.joined(separator: "; "))"
    }

    /// Hands a finished call to the model: as its function_call_output in the session that asked, or as a
    /// note in a later session. Tool delivery and observation delivery are tracked separately so a failed
    /// screenshot retries image-only without re-sending input or repeating function_call_output.
    private func deliver(_ index: Int) {
        guard appAudio == nil, let link, ready, !calls[index].delivered,
              !calls[index].silentResult, calls[index].state != .running else { return }
        let call = calls[index]
        let sameSession = call.session == session
        if usesLive && !sameSession {
            reportLiveReconnect(call, on: link)
            return
        }
        if !usesLive, let imageURL = calls[index].screenDataURL {
            if calls[index].observationSession != session {
                calls[index].observationSession = session
                calls[index].observationRetryCount = 0
                calls[index].observationDelivery = .pending
            }
            if pendingObservationEvents.values.contains(where: { $0.callID == call.id }) { return }
            let imageSent = calls[index].observationDelivery == .delivered || show(imageURL, for: index, on: link)
            if imageSent, calls[index].observationDelivery == .pending { return }
            calls[index].result = Self.classifyStepResult(
                call: calls[index], state: call.state, rawToolOutput: call.output,
                waitingForOwner: call.result?.status == .needsOwnerInput,
                localPhoneTool: localTools.contains(call.name) && Self.phoneTools.contains(call.name), live: false,
                observationRequirement: call.observationRequirement,
                observationDelivery: calls[index].observationDelivery, screenOutcome: .none,
                pendingEvidenceID: calls[index].pendingEvidenceID
            )
            if !imageSent {
                calls[index].observationDelivery = .failed(reason: "data channel send failed", retryable: true)
                calls[index].observationRetryCount += 1
                if calls[index].observationRetryCount <= Self.maxObservationRetries {
                    lastActivity = time.now()
                    logObservationCorrelation(calls[index], note: "obs_retry_\(calls[index].observationRetryCount)")
                    scheduleObservationRetry(for: call.id, session: session)
                    return
                }
                cancelObservationRetry(for: call.id)
                let blockedMessage = "Screenshot delivery failed after \(Self.maxObservationRetries) retries. Do not announce completion."
                let blockedResult = VoiceStepResult.make(goalID: calls[index].receiptGoalID, status: .blocked, message: blockedMessage, evidenceID: nil)
                calls[index].observationDelivery = .failed(reason: "data channel send failed after \(Self.maxObservationRetries) retries", retryable: false)
                calls[index].screenDataURL = nil
                calls[index].pendingEvidenceID = nil
                calls[index].result = blockedResult
                logObservationCorrelation(calls[index], note: "obs_exhausted")
                _ = link.send(note("Screenshot delivery failed for \(call.name) (\(call.id)) after retries; the post-action image did not reach the model. Do not announce completion.\n\(blockedResult.wireFooter)"))
            }
        }

        let toolAlreadyDeliveredInSession = calls[index].toolDelivery == .delivered && calls[index].toolDeliverySession == session
        if !toolAlreadyDeliveredInSession {
            let itemEvent = usesLive ? "response.item.create" : "conversation.item.create"
            let payload = wireOutput(for: calls[index])
            let stepState = call.outcomeUnknown ? "has an unknown outcome" : (call.state == .done ? "finished" : "failed")
            let reconnect = "While the connection was down, \(call.name) \(call.arguments) \(stepState). It already ran; do not run it again. Tell the user in one sentence how it ended. Result: \(payload)"
            let sent = sameSession
                ? link.send(["type": itemEvent, "item": ["type": "function_call_output", "call_id": call.id, "output": payload]])
                : link.send(note(reconnect, spoken: true))
            guard sent else {
                calls[index].toolDelivery = .failed(reason: "data channel send failed", retryable: true)
                logObservationCorrelation(calls[index], note: "tool_send_failed")
                return
            }
            calls[index].toolDelivery = .delivered
            calls[index].toolDeliverySession = session
        }

        cancelObservationRetry(for: call.id)
        if !usesLive, sameSession {
            realtimeTurnDisposition = .normal
            blockedRealtimeResponseID = nil
            cancelNextRealtimeResponse = false
        }
        calls[index].delivered = true
        calls[index].screenDataURL = nil
        let deliveredMoment = time.moment()
        lastActivity = deliveredMoment.date
        recordResultDelivered(call: call, at: deliveredMoment)
        logObservationCorrelation(calls[index], note: "delivered")
        if stopped(call) {
            endIfDone()
            return
        }
        wantsResponse = sameSession || !usesLive
        flush()
    }

    private func reportLiveReconnect(_ call: VoiceCall, on link: VoiceConnection) {
        let id = "reconnect-\(call.id)"
        guard liveResultReceipts[id] == nil else { return }
        let raw = call.output.utf8
        let result = raw.count <= 360 ? call.output
            : String(decoding: raw.prefix(176), as: UTF8.self) + " … " + String(decoding: raw.suffix(176), as: UTF8.self)
        let status = call.outcomeUnknown ? "has an unknown outcome" : (call.state == .done ? "finished" : "failed")
        var event = note("A previous \(call.name) step \(status). Do not repeat it. Report this result in one sentence: \(result)", spoken: true)
        event["event_id"] = id
        guard link.send(event) else { return }
        liveResultReceipts[id] = call.id
        lastActivity = time.now()
        keepOpen()
    }

    /// A function_call_output carries text only, so its required screenshot is sent first in a
    /// user message. Only the latest stays: the one before is deleted after the new one is sent, and a
    /// late older call never overwrites newer evidence.
    private func show(_ image: String, for index: Int, on link: VoiceConnection) -> Bool {
        let call = calls[index]
        if isSupersededByNewerObservation(call) {
            calls[index].observationDelivery = .skipped(reason: "superseded_by_newer_observation")
            calls[index].screenDataURL = nil
            logObservationCorrelation(calls[index], note: "obs_superseded")
            return true
        }
        let id = "screen-\(UUID().uuidString.prefix(8).lowercased())"
        let eventID = "add-\(id)"
        let item: [String: Any] = ["id": id, "type": "message", "role": "user", "content": [["type": "input_image", "image_url": image]]]
        guard link.send(["type": "conversation.item.create", "event_id": eventID, "item": item]) else {
            log.add("voice", "screenshot not sent (\(image.count) characters)")
            return false
        }
        pendingObservationEvents[eventID] = (callID: call.id, itemID: id)
        latestShownObservation = (sequence: call.sequence, generation: call.deviceGeneration, sourceAt: call.evidenceSourceAt)
        calls[index].observationDelivery = .pending
        logObservationCorrelation(calls[index], note: "obs_sent")
        return true
    }

    private func resolveObservation(eventID: String, rejection: String?, on link: VoiceConnection) {
        guard let pending = pendingObservationEvents.removeValue(forKey: eventID),
              let index = calls.firstIndex(where: { $0.id == pending.callID }) else { return }
        if let rejection {
            let message = "Screenshot was rejected by the server: \(rejection)"
            calls[index].observationDelivery = .failed(reason: rejection, retryable: false)
            calls[index].pendingEvidenceID = nil
            calls[index].screenDataURL = nil
            calls[index].output += "\n\(message). Do not announce completion."
            calls[index].result = VoiceStepResult.make(goalID: calls[index].receiptGoalID, status: .blocked,
                                                       message: message, evidenceID: nil)
            logObservationCorrelation(calls[index], note: "obs_server_error")
        } else if isSupersededByNewerObservation(calls[index]) {
            _ = link.send(["type": "conversation.item.delete", "item_id": pending.itemID, "event_id": "delete-\(pending.itemID)"])
        } else {
            if let old = screenItem {
                _ = link.send(["type": "conversation.item.delete", "item_id": old, "event_id": "delete-\(old)"])
            }
            screenItem = pending.itemID
            calls[index].observationDelivery = .delivered
            logObservationCorrelation(calls[index], note: "obs_confirmed")
        }
        deliver(index)
    }

    private func scheduleObservationRetry(for callID: String, session number: Int) {
        observationRetries[callID]?.cancel()
        keepOpen()
        observationRetries[callID] = Task { [weak self, time] in
            await time.sleep(Self.observationRetryDelay)
            guard let self, !Task.isCancelled else { return }
            self.observationRetries.removeValue(forKey: callID)
            guard self.session == number, self.ready, self.link != nil,
                  let index = self.calls.firstIndex(where: { $0.id == callID }),
                  !self.calls[index].delivered else { return }
            self.deliver(index)
        }
    }

    private func cancelObservationRetry(for callID: String) {
        observationRetries.removeValue(forKey: callID)?.cancel()
    }

    private func cancelAllObservationRetries() {
        for task in observationRetries.values { task.cancel() }
        observationRetries.removeAll()
    }

    private func isSupersededByNewerObservation(_ call: VoiceCall) -> Bool {
        guard let latest = latestShownObservation else { return false }
        if call.deviceGeneration < latest.generation { return true }
        if call.deviceGeneration == latest.generation, call.sequence < latest.sequence { return true }
        if let callAt = call.evidenceSourceAt, let latestAt = latest.sourceAt, callAt < latestAt { return true }
        return false
    }

    private func wireOutput(for call: VoiceCall) -> String {
        guard let footer = call.result?.wireFooter else { return call.output }
        return call.output + "\n" + footer
    }

    private func logObservationCorrelation(_ call: VoiceCall, note: String) {
        let actionAt = call.actionFinishedAt.map { Self.isoTimestamp($0) } ?? "none"
        let evidenceAt = call.evidenceSourceAt.map { Self.isoTimestamp($0) } ?? "none"
        let status = call.result?.status.rawValue ?? "pending"
        let evidence = call.result?.evidenceID ?? call.pendingEvidenceID ?? "none"
        log.add("voice", "delivery(\(note)) session=\(session) call=\(call.id) goal=\(call.receiptGoalID) gen=\(call.deviceGeneration) actionAt=\(actionAt) evidenceAt=\(evidenceAt) req=\(call.observationRequirement.rawValue) toolDelivery=\(call.toolDelivery.logTag) obsDelivery=\(call.observationDelivery.logTag) status=\(status) evidence=\(evidence)")
    }

    private static func isStaleFromTimestamps(_ result: VoicePhoneResult, against referenceFinishedAt: Date? = nil) -> Bool {
        guard let finishedAt = referenceFinishedAt ?? result.actionFinishedAt,
              let sourceAt = result.evidenceSourceAt else { return false }
        return sourceAt.timeIntervalSince(finishedAt) < -0.05
    }

    private static func classifyStepResult(
        call: VoiceCall,
        state: VoiceCall.State,
        rawToolOutput: String,
        waitingForOwner: Bool,
        localPhoneTool: Bool,
        live: Bool,
        observationRequirement: VoiceObservationRequirement,
        observationDelivery: VoiceDeliveryStatus,
        screenOutcome: ScreenAttachmentOutcome,
        pendingEvidenceID: String?
    ) -> VoiceStepResult {
        let summary = sanitizeLogText(rawToolOutput, limit: 160)
        if waitingForOwner {
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: .needsOwnerInput, message: summary, evidenceID: pendingEvidenceID)
        }
        if state == .failed {
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: .blocked, message: summary, evidenceID: nil)
        }
        if case .failed(let reason, _) = observationDelivery {
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: .blocked, message: reason, evidenceID: nil)
        }
        let hasUnconfirmedEffect = rawToolOutput.contains("send check: not confirmed")
            || rawToolOutput.contains("touch effect: unconfirmed")
            || rawToolOutput.contains("may have been delivered")
            || rawToolOutput.contains("screenshot omitted:")
        if hasUnconfirmedEffect || VoiceStepOutcome.classify(state: state, output: rawToolOutput) == .unknown {
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: .incomplete, message: summary, evidenceID: nil)
        }
        if observationRequirement == .visualConfirmation {
            if live {
                if case .liveDescribed = screenOutcome {
                    return VoiceStepResult.make(goalID: call.receiptGoalID, status: .verifiedCompleted, message: summary, evidenceID: pendingEvidenceID ?? "desc-\(call.id)")
                }
                return VoiceStepResult.make(goalID: call.receiptGoalID, status: .incomplete, message: summary, evidenceID: nil)
            }
            let delivered = observationDelivery == .delivered
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: delivered ? .verifiedCompleted : .incomplete,
                                        message: summary, evidenceID: delivered ? pendingEvidenceID : nil)
        }
        if localPhoneTool && isMutatingAction(call.name, arguments: call.arguments) {
            return VoiceStepResult.make(goalID: call.receiptGoalID, status: .incomplete, message: summary, evidenceID: nil)
        }
        return VoiceStepResult.make(goalID: call.receiptGoalID, status: .verifiedCompleted, message: summary, evidenceID: pendingEvidenceID ?? "struct-\(call.id)")
    }

    private static func isMutatingAction(_ name: String, arguments: String) -> Bool {
        switch name {
        case "look", "read_screen", "get_ios_version", VoiceDirect.cancelCurrentTask:
            return false
        case "open_app", "open_settings", "tap_text", "go_home":
            return true
        case "do":
            guard let data = arguments.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return true
            }
            if let actions = object["actions"] as? [Any], !actions.isEmpty { return true }
            return object["finish"] as? Bool == true
        default:
            return true
        }
    }

    private static func canonicalArguments(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let sorted = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(decoding: sorted, as: UTF8.self)
    }

    private static func parseReadTimestamp(in output: String) -> Date? {
        guard let range = output.range(of: #"read:\s*\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z"#, options: .regularExpression) else {
            return nil
        }
        let token = output[range].replacingOccurrences(of: #"^read:\s*"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: token) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: token)
    }

    private static func isoTimestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// A new session after a drop: say what already ran, so the model reports it instead of asking again.
    private func catchUp(_ link: VoiceConnection) {
        if let recovery = goalTracker.recoveryNote(forSession: session) {
            link.send(note(recovery, spoken: false))
        }
        let running = calls.filter { $0.state == .running && !$0.silentResult }
        if !running.isEmpty {
            let steps = running.map { usesLive ? $0.name : "\($0.name) \($0.arguments)" }
            link.send(note("Before the connection dropped, these were started and are still running. Their results will follow. Do not start them again: " + steps.joined(separator: ", ")))
        }
        for index in calls.indices where calls[index].state != .running && !calls[index].delivered { deliver(index) }
    }

    /// Asks for a response once none is active (the API takes one at a time).
    private func flush() {
        guard wantsResponse || pendingRealtimeTurns > 0,
              usesLive || (activeResponse == nil && requestedAnswer == nil), ready, let link else { return }
        let id = UUID().uuidString
        var event: [String: Any] = ["type": "response.create", "event_id": id]
        if appAudio != nil, !usesLive { event["response"] = ["tool_choice": "none"] }
        guard link.send(event) else { return }
        if wantsResponse {
            cancelNextRealtimeResponse = false
            realtimeResponseIsToolContinuation = !usesLive
        }
        wantsResponse = false
        if pendingRealtimeTurns > 0 { pendingRealtimeTurns -= 1 }
        awaitingAnswer = true
        requestedAnswer = id
        if usesLive {
            liveContinuationAfter = activeResponse
            liveAwaitingPlayback = !quietMode
            keepOpen()
        }
        lastActivity = time.now()
    }

    // MARK: Test runs (development builds only)

    #if DEBUG
    /// `-pokiVoiceLink "poki://voice?test=1-20"`: each turn opens a fresh session, plays recorded utterance n from the bridge
    /// over the data channel (no microphone, Poki's voice muted), waits for the spoken result and reports
    /// the turn to the bridge.
    func runTest(_ numbers: ClosedRange<Int>) async {
        guard let bridge else { phase = .lost(VoiceError.noBridge.words); return }
        muted = true
        // Test runs have no microphone, so no voice-chat audio session keeps Poki running while a step
        // brings another app to the front; a silent one does, as for a Poki session.
        let awake = KeepAlive()
        try? awake.start()
        defer { awake.stop() }
        log.add("voice", "test run \(numbers.lowerBound)-\(numbers.upperBound) started")
        for n in numbers {
            stop()
            var report: [String: Any] = ["n": n, "device": Self.localTool("get_ios_version")]
            await start(microphone: false)
            if await until(10, { self.ready }), let pcm = try? await bridge.utterance(n) {
                say(pcm24k: pcm)
                let ok = await until(40, { self.clock.spoken != nil && !self.clock.reply.isEmpty && self.activeResponse == nil })
                report["ok"] = ok
                if let route = clock.entryRoute { report["entry_route"] = route.rawValue }
                if let host = clock.voiceHost { report["voice_host"] = host.rawValue }
                report["action_host"] = clock.actionHost.rawValue
                report["observation_source"] = clock.observationSource.rawValue
                report["host_ms"] = [
                    "phone_local": clock.phoneLocalMS,
                    "mac_tools": clock.macToolsMS,
                    "mac_tools_roundtrip": clock.macToolsRoundtripMS,
                ]
                report["calls"] = clock.callNames
                report["reply"] = clock.reply
                report["tokens"] = clock.tokens
                report["ms"] = [
                    "said": clock.ms(.said),
                    "heard": clock.ms(.heard),
                    "call": clock.ms(.call),
                    "first_effective_action": clock.ms(.firstEffectiveAction),
                    "toolDone": clock.ms(.toolDone),
                    "target_confirmed": clock.ms(.targetConfirmed),
                    "delivered": clock.ms(.delivered),
                    "spoken": clock.ms(.spoken),
                ].compactMapValues { $0 }
            } else {
                report["ok"] = false
                report["error"] = { if case .lost(let why) = self.phase { return why } else { return "no session" } }()
            }
            stop()
            try? await bridge.report(report)
        }
        log.add("voice", "test run finished")
    }

    private func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private static func range(_ text: String) -> ClosedRange<Int>? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard let first = parts.first, let last = parts.last, first >= 1, last >= first, last <= 99 else { return nil }
        return first...last
    }
    #endif

    private static func refused(_ clearance: TapClearance) -> VoiceBridge.ToolResult {
        let output: String
        switch clearance {
        case .declined(let why): output = "not_sent: the user declined on the phone (\(why)). Nothing was tapped."
        case .unanswered(let why): output = "not_sent: the user did not allow it on the phone in time (\(why)). Nothing was tapped."
        case .refused(let why): output = "not_sent: \(why). Nothing was tapped."
        case .clear, .approved: output = ""
        }
        return VoiceBridge.ToolResult(state: "failed", output: output)
    }

    private func note(_ text: String, spoken: Bool = false) -> [String: Any] {
        if usesLive {
            // Every token consumes at least one byte.
            return ["type": spoken ? "session.commentary.append" : "session.instructions.append",
                    "delegation_id": NSNull(), "content": Self.utf8Prefix(text, bytes: Self.liveNoteByteLimit)]
        }
        return ["type": "conversation.item.create", "item": ["type": "message", "role": "system", "content": [["type": "input_text", "text": text]]]]
    }

    private static func liveExcerpt(_ text: String, bytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        let separator = " … "
        let budget = limit - separator.utf8.count
        let head = utf8Prefix(text, bytes: budget / 2)
        let tail = text.utf8.suffix(budget - budget / 2).drop { $0 & 0xC0 == 0x80 }
        return head + separator + String(decoding: tail, as: UTF8.self)
    }

    private static func utf8Prefix(_ text: String, bytes limit: Int) -> String {
        let bytes = text.utf8
        guard let end = bytes.index(bytes.startIndex, offsetBy: limit, limitedBy: bytes.endIndex) else { return text }
        var boundary = end
        while boundary != bytes.endIndex, bytes[boundary] & 0xC0 == 0x80 {
            bytes.formIndex(before: &boundary)
        }
        return String(decoding: bytes[..<boundary], as: UTF8.self)
    }

    private static func describe(_ call: VoiceCall) -> String {
        switch call.name {
        case "get_ios_version": AppLocalization.text(LocalizedStringResource("Reading the iOS version"))
        case "open_settings": AppLocalization.text(LocalizedStringResource("Opening Settings"))
        case "read_screen": AppLocalization.text(LocalizedStringResource("Reading the screen"))
        case "open_app": AppLocalization.text(LocalizedStringResource("Opening an app"))
        case "tap_text": AppLocalization.text(LocalizedStringResource("Tapping"))
        case "go_home": AppLocalization.text(LocalizedStringResource("Going Home"))
        case "look": AppLocalization.text(LocalizedStringResource("Looking at the screen"))
        case "do": AppLocalization.text(LocalizedStringResource("Using the phone"))
        default: MacForwardRuntime.describeTool(call.name)
        }
    }

    /// PokiCore's tools, answered on this phone through the runner.
    static let phoneTools: Set<String> = ["look", "do", "open_app"]

    /// Tools the phone answers itself. They change nothing.
    static func localTool(_ name: String) -> String {
        switch name {
        case "get_ios_version":
            var info = utsname()
            uname(&info)
            let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return #"{"model":"\#(machine)","ios_version":"\#(UIDevice.current.systemVersion)"}"#
        default:
            return "error: \(name) is not a phone tool"
        }
    }

    private var defaultUtteranceSource: VoiceUtteranceSource {
        rehearsing ? .silentTest : .ownerMicrophone
    }

    private func utteranceSource(from event: [String: Any], fallback: VoiceUtteranceSource? = nil) -> VoiceUtteranceSource {
        VoiceUtteranceSource.parse(event["source"] as? String, fallback: fallback ?? defaultUtteranceSource)
    }

    private func recordCompleteUtterance(
        _ text: String,
        itemID: String?,
        delegationID: String?,
        source: VoiceUtteranceSource,
        on link: VoiceConnection
    ) {
        guard appAudio == nil else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let record = goalTracker.ingestCompleteUtterance(
            text: trimmed,
            itemID: itemID,
            delegationID: delegationID,
            source: source,
            at: time.now()
        )
        let goalLabel = record.goalID.map { "\($0) r\(record.revision ?? 1)" } ?? "none"
        log.add("voice", "utterance [\(record.source.rawValue)] relation=\(record.relation.rawValue) goal=\(goalLabel) scope=\(record.replacementScope.rawValue) fresh=\(record.needsFreshEvidence)")
        if record.relation == .stop {
            if usesLive {
                cancelLiveTask()
            } else {
                for operation in livePhoneOperations.values { operation.cancel() }
                wantsResponse = false
                if activeResponse != nil { link.send(["type": "response.cancel"]) }
                link.send(["type": "output_audio_buffer.clear"])
            }
        }
        if let update = goalTracker.revisionNote(for: record) {
            link.send(note(update, spoken: false))
        }
        if !usesLive, deferredTranscriptResponse {
            deferredTranscriptResponse = false
            if record.relation != .stop, record.source.authorizesDeviceWork {
                wantsResponse = true
                flush()
            }
        }
    }

    private func resumeDeferredTranscriptResponseIfNeeded() {
        guard !usesLive, deferredTranscriptResponse else { return }
        deferredTranscriptResponse = false
        wantsResponse = true
        flush()
    }

    private func recordCodexUtterance(_ text: String, itemID: String? = nil) {
        guard appAudio == nil else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let record = goalTracker.ingestCompleteUtterance(
            text: trimmed,
            itemID: itemID,
            delegationID: nil,
            source: defaultUtteranceSource,
            at: time.now()
        )
        let goalLabel = record.goalID.map { "\($0) r\(record.revision ?? 1)" } ?? "none"
        log.add("voice", "utterance [\(record.source.rawValue)] relation=\(record.relation.rawValue) goal=\(goalLabel) scope=\(record.replacementScope.rawValue) fresh=\(record.needsFreshEvidence)")
        if record.relation == .stop {
            for operation in livePhoneOperations.values { operation.cancel() }
        }
    }
}

extension VoiceModel {
    /// Production entry point bound to `.live` storage and the singleton `CodexVoice.shared` bridge.
    convenience init(clearTap: @escaping @MainActor (String, String?, String?) async -> TapClearance,
                     phoneTool: @escaping @MainActor (String, String, PhoneOperationCancellation?) async -> PhoneAnswer,
                     holdMicrophone: @escaping @MainActor (Bool) -> Void = { _ in },
                     readyCue: @escaping @MainActor () -> Void = { VoiceReadyCue.play() },
                     connection: @escaping @MainActor (@escaping @MainActor ([String: Any]) -> Void, @escaping @MainActor (String) -> Void) -> VoiceConnection = { VoiceLink(onEvent: $0, onClosed: $1) },
                     time: VoiceClock = VoiceClock(),
                     openingSpeech: OpeningSpeech = .system,
                     recentAppAudio: @escaping @MainActor () async -> AppAudioContext? = { await AppAudioContext.recent() }) {
        self.init(clearTap: clearTap, phoneTool: phoneTool, holdMicrophone: holdMicrophone,
                  readyCue: readyCue, connection: connection, time: time,
                  openingSpeech: openingSpeech, recentAppAudio: recentAppAudio,
                  codex: CodexVoice.shared, storage: .live)
    }
}

@MainActor
private struct UnavailableSubscriptionVoice: SubscriptionVoice {
    func prepare(onEvent: @escaping (String, [String: Any]) -> Void, onTool: @escaping (String, String) async -> PhoneAnswer) async throws {
        throw CodexVoice.Failure.unavailable
    }

    func start(offer: String) async throws -> String {
        throw CodexVoice.Failure.unavailable
    }

    func stop() {}
}
