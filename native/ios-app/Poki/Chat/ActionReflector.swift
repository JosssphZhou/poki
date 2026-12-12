import Foundation
import PokiCore

/// Result of comparing the screen before and after a `do` action.
enum ActionVerdict: String, Sendable, Equatable {
    case worked = "WORKED"
    case noChange = "NO_CHANGE"
    case wrongScreen = "WRONG_SCREEN"
}

struct ReflectionResult: Sendable, Equatable {
    let verdict: ActionVerdict
    let reason: String
}

/// Thread-safe snapshot of the most recent screen observation in `PiLoop`.
final class LastObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var screen: String?
    private var jpeg: Data?

    func reset() {
        lock.withLock {
            screen = nil
            jpeg = nil
        }
    }

    func update(screen: String?, jpeg: Data?) {
        lock.withLock {
            if let screen, !screen.isEmpty { self.screen = screen }
            if let jpeg { self.jpeg = jpeg }
        }
    }

    func current() -> (screen: String?, jpeg: Data?) {
        lock.withLock { (screen, jpeg) }
    }
}

/// Tracks consecutive failed/stalled `do` actions so `PiLoop` can warn the agent
/// and trigger replanning after 2 failures instead of waiting 6 identical steps.
final class ReflectorTracker: @unchecked Sendable {
    nonisolated static let escalateThreshold = 2

    private let lock = NSLock()
    private var consecutiveFailures = 0

    func reset() {
        lock.withLock { consecutiveFailures = 0 }
    }

    @discardableResult
    func record(_ verdict: ActionVerdict) -> Int {
        lock.withLock {
            switch verdict {
            case .worked:
                consecutiveFailures = 0
            case .noChange, .wrongScreen:
                consecutiveFailures += 1
            }
            return consecutiveFailures
        }
    }

    var shouldEscalate: Bool {
        lock.withLock { consecutiveFailures >= Self.escalateThreshold }
    }

    func annotation(for result: ReflectionResult, failures: Int) -> String? {
        switch result.verdict {
        case .worked:
            return nil
        case .noChange:
            if failures >= Self.escalateThreshold {
                return "\n[Denetçi: Üst üste \(failures) adım ekranı değiştirmedi (\(result.reason)). Mevcut yaklaşımı bırak, farklı buton veya yol dene.]"
            }
            return "\n[Denetçi: Ekran değişmedi (\(result.reason)). Aynı yere tekrar basma.]"
        case .wrongScreen:
            if failures >= Self.escalateThreshold {
                return "\n[Denetçi: Üst üste \(failures) adım beklenmeyen sonuç verdi (\(result.reason)). Geri dönüp planı yenile.]"
            }
            return "\n[Denetçi: Beklenmeyen ekran veya pencere açıldı (\(result.reason)).]"
        }
    }
}

/// On-device post-action reflector inspired by MobileAgent's ActionReflector.
/// Uses zero-cost text comparison first, then Poki's existing on-device `BacktapeWriter`
/// (Apple Intelligence / local MLX Qwen) without sending data to the cloud.
enum ActionReflector {
    private static let instructions = """
    You check whether a mobile UI action worked.
    Compare BEFORE screen, ACTION, and AFTER screen.
    Reply with EXACTLY one line in this format:
    WORKED | <short reason>
    NO_CHANGE | <short reason>
    WRONG_SCREEN | <short reason>
    """

    static func evaluate(
        actionArguments: String,
        beforeScreen: String?,
        afterScreen: String?,
        isError: Bool
    ) async -> ReflectionResult {
        if isError {
            return ReflectionResult(verdict: .noChange, reason: "araç hata döndürdü")
        }

        guard let before = normalized(beforeScreen), let after = normalized(afterScreen) else {
            return ReflectionResult(verdict: .worked, reason: "karşılaştırma verisi yok")
        }

        // 1) Fast local rule (0 ms, 0 tokens): identical screen -> no change.
        if before == after {
            return ReflectionResult(verdict: .noChange, reason: "ekran metni birebir aynı kaldı")
        }

        // 2) On-device model check via Poki's existing BacktapeWriter.
        let available = await MainActor.run { BacktapeWriter.available }
        guard available else {
            return ReflectionResult(verdict: .worked, reason: "ekran değişti")
        }

        let prompt = """
        ACTION: \(actionArguments.prefix(240))
        BEFORE:
        \(before.prefix(900))
        AFTER:
        \(after.prefix(900))
        """

        guard let raw = await BacktapeWriter.ask(prompt, instructions: instructions) else {
            return ReflectionResult(verdict: .worked, reason: "ekran değişti")
        }

        return parse(raw)
    }

    nonisolated static func parse(_ raw: String) -> ReflectionResult {
        let firstLine = raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

        let parts = firstLine.split(separator: "|", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let tag = parts.first?.uppercased() ?? ""
        let reason = parts.count > 1 && !parts[1].isEmpty ? parts[1] : "yerel denetçi kararı"

        if tag.contains("NO_CHANGE") {
            return ReflectionResult(verdict: .noChange, reason: reason)
        }
        if tag.contains("WRONG_SCREEN") {
            return ReflectionResult(verdict: .wrongScreen, reason: reason)
        }
        return ReflectionResult(verdict: .worked, reason: reason)
    }

    nonisolated private static func normalized(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
