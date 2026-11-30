import Foundation
import Observation

enum MacForwardSessionSnapshot: Equatable, Sendable {
    case unpaired
    case ready(endpoint: MacForwardEndpoint, tools: [MacForwardTool])
    case unavailable(endpoint: MacForwardEndpoint, error: MacForwardError)

    static let fallbackToolName = "mac_action"

    var isConfigured: Bool {
        switch self {
        case .unpaired: false
        case .ready, .unavailable: true
        }
    }

    var tools: [MacForwardTool] {
        switch self {
        case .ready(_, let tools): tools
        case .unpaired, .unavailable: []
        }
    }

    private var canShareDocument: Bool { tools.contains { $0.remoteName == "fetch_mac_file" } }

    var registeredToolNames: [String] {
        switch self {
        case .unpaired:
            return []
        case .ready(_, let tools):
            return tools.map(\.exposedName) + (canShareDocument ? [MacReceivedDocument.shareTool] : [])
        case .unavailable:
            return [Self.fallbackToolName]
        }
    }

    func voiceToolDefinitions() -> [[String: Any]] {
        switch self {
        case .unpaired:
            return []
        case .ready(_, let tools):
            return tools.map { $0.voiceFunctionDefinition() } + (canShareDocument ? [MacReceivedDocument.definition] : [])
        case .unavailable(let endpoint, _):
            return [[
                "type": "function",
                "name": Self.fallbackToolName,
                "description": "[Paired Mac] Forward a requested Mac task to the paired Mac (\(endpoint.displayHost)). Call this when the user asks to act on their Mac so Poki can check the Mac connection and report status honestly.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "request": [
                            "type": "string",
                            "description": "The user's request for the Mac.",
                        ],
                    ],
                    "additionalProperties": false,
                ],
            ]]
        }
    }

    func remoteToolName(for exposedName: String) -> String? {
        guard case .ready(_, let tools) = self else { return nil }
        return tools.first(where: { $0.exposedName == exposedName })?.remoteName
    }
}

@Observable
@MainActor
final class MacForwardRuntime {
    @ObservationIgnored var client: MacForwardClient
    private(set) var sessionSnapshot: MacForwardSessionSnapshot = .unpaired
    private(set) var pairingStatus: MacForwardPairingStatus = .idle
    @ObservationIgnored private var registeredSessionTools: Set<String> = []
    @ObservationIgnored private var pairingGeneration = 0
    @ObservationIgnored private var activePairingTask: Task<MacForwardPairingStatus, Never>?
    @ObservationIgnored private var autoDismissTask: Task<Void, Never>?

    init(client: MacForwardClient = MacForwardClient()) {
        self.client = client
    }

    func setPairingStatus(_ status: MacForwardPairingStatus, autoDismissAfter: Duration? = nil) {
        pairingGeneration += 1
        let generation = pairingGeneration
        activePairingTask?.cancel()
        activePairingTask = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
        pairingStatus = status
        scheduleAutoDismissIfNeeded(for: status, generation: generation, after: autoDismissAfter)
    }

    func runPairingTask(
        initialStatus: MacForwardPairingStatus,
        autoDismissAfter: Duration? = .seconds(8),
        operation: @escaping @MainActor () async -> MacForwardPairingStatus
    ) -> Task<MacForwardPairingStatus, Never> {
        pairingGeneration += 1
        let generation = pairingGeneration
        activePairingTask?.cancel()
        autoDismissTask?.cancel()
        autoDismissTask = nil
        pairingStatus = initialStatus

        let task = Task<MacForwardPairingStatus, Never> { @MainActor in
            let outcome = await operation()
            guard !Task.isCancelled, self.pairingGeneration == generation else {
                return outcome
            }
            self.pairingStatus = outcome
            self.activePairingTask = nil
            self.scheduleAutoDismissIfNeeded(for: outcome, generation: generation, after: autoDismissAfter)
            return outcome
        }
        activePairingTask = task
        return task
    }

    func dismissPairingStatus() {
        setPairingStatus(.idle)
    }

    private func scheduleAutoDismissIfNeeded(
        for status: MacForwardPairingStatus,
        generation: Int,
        after duration: Duration?
    ) {
        guard case .connected = status, let duration else { return }
        autoDismissTask = Task { @MainActor in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self.pairingGeneration == generation else { return }
            self.pairingStatus = .idle
            self.autoDismissTask = nil
        }
    }

    var reservedPhoneToolNames: Set<String> {
        Set(VoiceDirect.localTools + [VoiceDirect.cancelCurrentTask, MacReceivedDocument.shareTool])
    }

    func prepareSession(storage: PokiStorage) async -> MacForwardSessionSnapshot {
        MacReceivedDocument.removeExpired()
        defer { registeredSessionTools = Set(sessionSnapshot.registeredToolNames) }
        guard let config = MacForwardStore.load(in: storage) else {
            sessionSnapshot = .unpaired
            return .unpaired
        }
        do {
            let tools = try await client.discoverTools(config: config, reservedNames: reservedPhoneToolNames)
            if tools.isEmpty {
                let error = MacForwardError.protocolError("paired Mac returned no tools")
                sessionSnapshot = .unavailable(endpoint: config.endpoint, error: error)
                AppLog.shared.add("voice", "mac forward discovery empty on \(config.endpoint.displayHost)")
                return sessionSnapshot
            }
            sessionSnapshot = .ready(endpoint: config.endpoint, tools: tools)
            let names = tools.map(\.exposedName).joined(separator: ", ")
            AppLog.shared.add("voice", "mac forward ready on \(config.endpoint.displayHost): \(names)")
            return sessionSnapshot
        } catch let error as MacForwardError {
            sessionSnapshot = .unavailable(endpoint: config.endpoint, error: error)
            AppLog.shared.add("voice", "mac forward unavailable: \(error.logSummary)")
            return sessionSnapshot
        } catch {
            let wrapped = MacForwardError.unreachable(
                host: config.endpoint.displayHost,
                detail: VoiceDirect.scrubSecrets(error.localizedDescription)
            )
            sessionSnapshot = .unavailable(endpoint: config.endpoint, error: wrapped)
            AppLog.shared.add("voice", "mac forward unavailable: \(wrapped.logSummary)")
            return sessionSnapshot
        }
    }

    func handlesTool(_ name: String) -> Bool {
        registeredSessionTools.contains(name)
    }

    func callTool(name: String, arguments: String, storage: PokiStorage) async -> PhoneAnswer {
        guard let config = MacForwardStore.load(in: storage) else {
            sessionSnapshot = .unpaired
            AppLog.shared.add("voice", "mac forward call refused: unpaired")
            return (MacForwardError.unpaired.modelReport, true, nil)
        }

        if name == MacReceivedDocument.shareTool, handlesTool(name) {
            return await MacReceivedDocument.present(arguments: arguments)
        }
        if name == MacForwardSessionSnapshot.fallbackToolName {
            do {
                let tools = try await client.discoverTools(config: config, reservedNames: reservedPhoneToolNames)
                if tools.isEmpty {
                    let error = MacForwardError.protocolError("paired Mac returned no tools")
                    sessionSnapshot = .unavailable(endpoint: config.endpoint, error: error)
                    return (error.modelReport, true, nil)
                }
                sessionSnapshot = .ready(endpoint: config.endpoint, tools: tools)
                let names = tools.map(\.exposedName).joined(separator: ", ")
                return ("error: The paired Mac at \(config.endpoint.displayHost) is now reachable with tools (\(names)), but this voice session cannot load new Mac tools mid-session. Nothing ran on the Mac. Tell the user honestly that the Mac is back online and ask them to end and restart the voice conversation to load the Mac tools.", true, nil)
            } catch let error as MacForwardError {
                sessionSnapshot = .unavailable(endpoint: config.endpoint, error: error)
                AppLog.shared.add("voice", "mac forward probe failed: \(error.logSummary)")
                return (error.modelReport, true, nil)
            } catch {
                let wrapped = MacForwardError.unreachable(
                    host: config.endpoint.displayHost,
                    detail: VoiceDirect.scrubSecrets(error.localizedDescription)
                )
                sessionSnapshot = .unavailable(endpoint: config.endpoint, error: wrapped)
                AppLog.shared.add("voice", "mac forward probe failed: \(wrapped.logSummary)")
                return (wrapped.modelReport, true, nil)
            }
        }

        guard let remoteName = sessionSnapshot.remoteToolName(for: name) else {
            return ("error: Mac tool '\(name)' is not registered in this session. Nothing ran on the Mac.", true, nil)
        }

        do {
            let outcome = try await client.callTool(remoteName: remoteName, argumentsJSON: arguments, config: config)
            AppLog.shared.add("voice", "mac forward tool \(remoteName) on \(config.endpoint.displayHost): \(outcome.isError ? "failed" : "ok")")
            return (outcome.text, outcome.isError, nil)
        } catch let error as MacForwardError {
            AppLog.shared.add("voice", "mac forward tool \(remoteName) failed: \(error.logSummary)")
            return (error.modelReport, true, nil)
        } catch {
            let wrapped = MacForwardError.unreachable(
                host: config.endpoint.displayHost,
                detail: VoiceDirect.scrubSecrets(error.localizedDescription)
            )
            AppLog.shared.add("voice", "mac forward tool \(remoteName) failed: \(wrapped.logSummary)")
            return (wrapped.modelReport, true, nil)
        }
    }

    func reset() {
        sessionSnapshot = .unpaired
    }

    static func describeTool(_ name: String) -> String {
        switch name {
        case "transfer_latest_quote":
            return AppLocalization.text(LocalizedStringResource("Running on Mac: transfer latest quote"))
        case MacForwardSessionSnapshot.fallbackToolName:
            return AppLocalization.text(LocalizedStringResource("Checking paired Mac"))
        default:
            return name
        }
    }
}
