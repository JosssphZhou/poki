import AVFoundation
import Foundation
import NaturalLanguage
import PokiCore

/// The page a reading can come from: its identity and the one script call that returns its text.
/// Separate from the browser so a reading can be tested with a page that answers while a task stops.
@MainActor
protocol SpeechPage: AnyObject {
    var isOpen: Bool { get }
    var url: URL? { get }
    var title: String { get }
    func call(_ body: String, _ arguments: [String: Any]) async throws -> Any?
}

extension PokiBrowser: SpeechPage {}

/// The task that asked for a reading. Stopping it stops the reading that task started, and a page read
/// that task is still waiting for cannot start one when it answers. A reading another caller started,
/// or one left playing by a task that finished normally, is not stopped.
@MainActor
final class SpeechOwner {
    private(set) var isCancelled = false

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        SpeechReader.shared.stop(ownedBy: self)
    }
}

/// Reads an article aloud with AVSpeechSynthesizer. The text comes from Poki's own browser (the page's
/// main text, captured with its URL and title) or from `text`. Long articles are spoken in chunks; the
/// page's URL and title are checked between chunks, so a page that changed is not read on as if it
/// were the same article. Only one reading runs at a time, and `action: stop` stops it. A reading
/// outlives the tool call and the task that started it unless its owner stops it.
enum SpeechTools {
    private static let textLimit = 100_000

    static let specs: [ToolSpec] = [
        .make("read_aloud",
              "Read an article aloud. action start (default) reads the current page in Poki's browser, or the text passed in text. The page's URL and title are checked between chunks; if the page changes, reading stops. action stop stops the current reading.",
              [
                "action": ["type": "string", "enum": ["start", "stop"]],
                "text": ["type": "string", "description": "The article text (up to 100,000 characters); omit to read the current Poki browser page."],
                "rate": ["type": "number", "minimum": 0.1, "maximum": 1.0, "description": "Speech rate; 0.5 is the system default."],
              ], []),
    ]

    @MainActor private static let reader = SpeechReader.shared

    @MainActor static func perform(_ arguments: String, owner: SpeechOwner? = nil,
                                   page browserPage: (any SpeechPage)? = nil) async -> PokiCore.ToolAnswer {
        let args = ToolArgs(arguments)
        let action = (args.string("action") ?? "start").lowercased()
        if action == "stop" {
            let wasReading = reader.isReading
            reader.stop()
            return NativeToolAnswer.ok(wasReading ? "stopped: reading aloud stopped." : "stopped: nothing was being read aloud.")
        }
        guard action == "start" else {
            return NativeToolAnswer.invalid("action must be start or stop; nothing was read")
        }
        if reader.isReading {
            return NativeToolAnswer.ambiguous("something is already being read aloud. Ask the owner whether to stop it first, or call read_aloud with action stop; nothing new was started.")
        }
        let page = browserPage ?? PokiBrowser.shared
        let source: SpeechReader.Source
        // The read count before the page call. A stop meanwhile (the owner's Stop, or read_aloud with
        // action stop) means the text that arrives must not start playing.
        var waitingSince: Int?
        if let text = args.string("text"), !text.isEmpty {
            guard text.count <= textLimit else {
                return NativeToolAnswer.invalid("text is longer than \(textLimit) characters; nothing was read. Pass an article text or read a page.")
            }
            source = .text(title: nil, url: nil, body: text)
        } else {
            guard page.isOpen else {
                return NativeToolAnswer.empty("nothing is open in Poki's browser. Open the article with web_open, or pass its text; nothing was read.")
            }
            let generation = reader.stopCount
            waitingSince = generation
            let body: String
            do {
                body = try await page.call("return (document.body && document.body.innerText) || ''", [:]) as? String ?? ""
            } catch {
                if readingWasStopped(owner) {
                    return NativeToolAnswer.empty("the reading was stopped while the page's text was being read; nothing was read aloud.")
                }
                return NativeToolAnswer.failed("the page's text could not be read: \(error.localizedDescription)")
            }
            guard !readingWasStopped(owner), generation == reader.stopCount else {
                return NativeToolAnswer.empty("the reading was stopped while the page's text was being read; nothing was read aloud.")
            }
            // Read the page identity after the call, so a navigation during it cannot pair old text
            // with a new page's title.
            guard page.isOpen, let url = page.url else {
                return NativeToolAnswer.empty("the page closed while its text was being read; nothing was read.")
            }
            let title = page.title
            let clean = body.replacingOccurrences(of: #"\n\s*\n\s*\n"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 20 else {
                return NativeToolAnswer.empty("the page did not give enough visible text to read; nothing was read.")
            }
            let capped = clean.count > textLimit ? String(clean.prefix(textLimit)) : clean
            source = .browser(title: title, url: url, body: capped)
        }
        guard !readingWasStopped(owner) else {
            return NativeToolAnswer.empty("the task stopped before the reading began; nothing was read aloud.")
        }
        let rate = Float(min(1.0, max(0.1, args.double("rate") ?? 0.5)))
        let started = reader.start(source, rate: rate, owner: owner, waitingSince: waitingSince)
        guard started else {
            return NativeToolAnswer.unavailable("the speech synthesizer could not start on this iPhone; nothing was read.")
        }
        let title = source.title.map { "“\($0)”" } ?? "the text"
        return NativeToolAnswer.ok("reading: \(title), \(source.body.count) characters. It continues after this task finishes unless the owner stops this task; call read_aloud with action stop to stop it.")
    }

    /// The task that asked for this reading was stopped, or the call's task was cancelled.
    @MainActor private static func readingWasStopped(_ owner: SpeechOwner?) -> Bool {
        owner?.isCancelled == true || Task.isCancelled
    }
}

/// One reading at a time. The synthesizer keeps the owner's audio session and the page identity is
/// checked after each chunk, so a navigation cannot silently continue an article under a new page.
@MainActor
final class SpeechReader: NSObject, AVSpeechSynthesizerDelegate {
    enum Source {
        case browser(title: String?, url: URL, body: String)
        case text(title: String?, url: URL?, body: String)

        var title: String? {
            switch self {
            case .browser(let title, _, _), .text(let title, _, _): return title
            }
        }
        var body: String {
            switch self {
            case .browser(_, _, let body), .text(_, _, let body): return body
            }
        }
    }

    static let shared = SpeechReader()
    private let synthesizer = AVSpeechSynthesizer()
    private(set) var isReading = false
    /// The task whose reading is playing; its Stop stops this reading, no other task's Stop does.
    private(set) var activeOwner: SpeechOwner?
    /// Every stop advances this. A page read that began before a stop compares it and does not start.
    private(set) var stopCount = 0
    /// The utterance whose completion may advance this reading. A callback from an older reading
    /// compares against this and is ignored, even after a new reading has started.
    private(set) var activeUtterance: AVSpeechUtterance?
    private var chunks: [String] = []
    private var next = 0
    private var identity: (url: URL?, title: String?)?
    private var rate: Float = 0.5
    private var stopped = false

    override private init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = false
    }

    func start(_ source: Source, rate: Float, owner: SpeechOwner? = nil, waitingSince generation: Int? = nil) -> Bool {
        guard !Task.isCancelled, owner?.isCancelled != true else { return false }
        guard generation == nil || generation == stopCount else { return false }
        let body = source.body
        guard !body.isEmpty else { return false }
        let chunks = Self.chunks(of: body)
        guard !chunks.isEmpty else { return false }
        self.chunks = chunks
        next = 0
        stopped = false
        activeUtterance = nil
        activeOwner = owner
        self.rate = rate
        sourceIdentity = source
        switch source {
        case .browser(let title, let url, _): identity = (url, title)
        case .text(let title, let url, _): identity = (url, title)
        }
        isReading = true
        speakNext()
        return true
    }

    func stop() {
        stopCount += 1
        activeOwner = nil
        stopped = true
        isReading = false
        chunks = []
        activeUtterance = nil
        sourceIdentity = nil
        identity = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// The owner's Stop: only the reading that owner started ends. A reading another caller started,
    /// or one left playing by a task that finished normally, has a different owner (or none).
    func stop(ownedBy owner: SpeechOwner) {
        guard activeOwner === owner else { return }
        stop()
    }

    private func speakNext() {
        guard !stopped, isReading else { return }
        guard next < chunks.count else {
            isReading = false
            activeUtterance = nil
            activeOwner = nil
            return
        }
        let utterance = AVSpeechUtterance(string: chunks[next])
        utterance.rate = rate
        utterance.voice = Self.voice(for: chunks[next])
        next += 1
        activeUtterance = utterance
        synthesizer.speak(utterance)
    }

    private func pageChanged() -> Bool {
        guard case .browser(_, let url, _)? = sourceIdentity, let identity else { return false }
        let browser = PokiBrowser.shared
        return !browser.isOpen || browser.url?.absoluteString != url.absoluteString || browser.title != identity.title
    }

    /// The identity of the current source; for passed-in text there is no page to check.
    private var sourceIdentity: Source?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard !self.stopped, self.isReading,
                  let active = self.activeUtterance, ObjectIdentifier(active) == id else { return }
            if self.pageChanged() {
                self.stop()
                AppLog.shared.add("speech", "the page changed while reading; stopped")
                return
            }
            self.speakNext()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let active = self.activeUtterance, ObjectIdentifier(active) == id else { return }
            self.activeUtterance = nil
            self.isReading = false
            self.stopped = true
            self.chunks = []
            self.activeOwner = nil
            self.sourceIdentity = nil
            self.identity = nil
            AppLog.shared.add("speech", "speech was interrupted; reading stopped")
        }
    }

    private static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else {
            return AVSpeechSynthesisVoice(language: "en-US")
        }
        let tag: String
        if language == .simplifiedChinese {
            tag = "zh-CN"
        } else if language == .traditionalChinese {
            tag = "zh-TW"
        } else if language == .japanese {
            tag = "ja-JP"
        } else if language == .korean {
            tag = "ko-KR"
        } else if language == .english {
            tag = "en-US"
        } else {
            tag = language.rawValue
        }
        return AVSpeechSynthesisVoice(language: tag) ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private static func chunks(of text: String, limit: Int = 1200) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var chunks: [String] = []
        var current = ""
        for paragraph in normalized.components(separatedBy: "\n") {
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if current.count + trimmed.count + 1 <= limit {
                current += (current.isEmpty ? "" : "\n") + trimmed
                continue
            }
            if !current.isEmpty { chunks.append(current); current = "" }
            var remaining = trimmed
            while remaining.count > limit {
                let cut = remaining.index(remaining.startIndex, offsetBy: limit)
                // Prefer a sentence end before the hard cut.
                let prefix = remaining[..<cut]
                if let last = prefix.lastIndex(where: { ".!?。！？".contains($0) }), prefix.distance(from: prefix.startIndex, to: last) > limit / 2 {
                    let end = remaining.index(after: last)
                    chunks.append(String(remaining[..<end]))
                    remaining = String(remaining[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    chunks.append(String(prefix))
                    remaining = String(remaining[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            current = remaining
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
