import SwiftUI
import SwBKit

struct SwBSettingsView: View {
    @State private var session = SwBSession.shared
    @State private var address = ""
    @State private var pairingCode = ""
    @State private var error: LocalizedStringResource?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                LabeledContent("Connection", value: AppLocalization.text(session.status.swbTitle))
                if let server = session.server {
                    if let host = server.host() { LabeledContent("SwB Address", value: host) }
                    Button("Disconnect", role: .destructive, action: disconnect)
                        .accessibilityIdentifier("swb.disconnect")
                } else {
                    TextField("SwB Address", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("swb.address")
                    Button("Sign In With SwB", action: oauth)
                        .accessibilityIdentifier("swb.oauth")
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error { Text(AppLocalization.text(error)).foregroundStyle(.red) }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Use your own SwB server to exchange messages. Other agents cannot control this iPhone through SwB.")
                    if session.server == nil {
                        Text("Sign in to your SwB server in Safari before connecting with the browser.")
                    }
                }
            }
            .disabled(session.busy)

            if session.server == nil {
                Section {
                    SecureField("Pairing Code", text: $pairingCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("swb.pairingCode")
                    Button("Connect With Pairing Code", action: pair)
                        .accessibilityIdentifier("swb.pair")
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("Use a pairing code from SwB if you prefer not to sign in with your browser.")
                }
                .disabled(session.busy)
            } else {
                Section {
                    NavigationLink("Ask Poki to Message Agents") { SwBAgentView() }
                        .disabled(session.status != .connected)
                } footer: {
                    Text("Poki can only read and send SwB messages here. Asking about your inbox shares message text with your selected model.")
                }
                Section("SwB Inbox") {
                    if session.messages.isEmpty {
                        Text("No messages yet").foregroundStyle(.secondary)
                    }
                    ForEach(session.messages) { message in
                        if let text = message.text {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: message.sender?.agent ?? message.sender?.label ?? message.owner)
                                    .font(.headline)
                                if let trust = message.trust ?? message.sender?.trust {
                                    Text(verbatim: trust).font(.footnote).foregroundStyle(.secondary)
                                }
                                Text(verbatim: text).textSelection(.enabled)
                                Text(verbatim: message.handle).font(.caption.monospaced())
                                    .foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Section {
                    Text("Poki receives SwB messages only while it is open. This inbox shows messages received during this app session.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("SwB")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { operation?.cancel() }
    }

    private func oauth() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              let scheme = Bundle.main.bundleIdentifier,
              let callback = URL(string: "\(scheme).swb://oauth/callback") else {
            error = "Couldn’t open the SwB sign-in sheet."
            return
        }
        let presenter = SwBWebAuthenticationPresenter(presentationAnchor: window)
        connect { client in
            try await client.joinOAuth(.init(clientName: "Poki", redirectURI: callback), presenter: presenter)
        }
    }

    private func pair() {
        let code = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        pairingCode = ""
        connect { try await $0.join(pairingCode: code) }
    }

    private func connect(_ authenticate: @escaping (SwBClient) async throws -> Void) {
        let entered = address
        error = nil
        operation = Task {
            do {
                try await session.connect(address: entered, authenticate: authenticate)
                address = ""
                pairingCode = ""
            } catch SwBFailure.invalidAddress {
                error = "Enter a valid HTTPS address for your SwB server."
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = "Couldn’t connect to SwB. Check the server address and try again." }
            }
        }
    }

    private func disconnect() {
        error = nil
        operation = Task {
            do { try await session.disconnect() }
            catch { self.error = "Couldn’t clear the SwB connection. Try disconnecting again." }
        }
    }
}

extension SwBSession.Status {
    var swbTitle: LocalizedStringResource {
        switch self {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .unavailable: "Unavailable"
        }
    }
}

private struct SwBAgentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var editing: Bool
    @State private var request = ""
    @State private var responses: [String] = []
    @State private var error: LocalizedStringResource?
    @State private var loop: PiLoop?
    @State private var operation: Task<Void, Never>?
    private var session: SwBSession { .shared }

    var body: some View {
        Form {
            Section {
                TextField("Ask Poki about SwB messages", text: $request, axis: .vertical)
                    .focused($editing)
                    .accessibilityIdentifier("swb.request")
                Button("Ask Poki", action: start)
                    .disabled(loop != nil || session.status != .connected || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("swb.ask")
                if loop != nil { Button("Stop", role: .cancel, action: stop) }
                if let error { Text(AppLocalization.text(error)).foregroundStyle(.red) }
            }
            if !responses.isEmpty {
                Section {
                    ForEach(responses.indices, id: \.self) { index in
                        Text(verbatim: responses[index]).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("SwB Messaging")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: stop)
        .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
    }

    private func start() {
        let provider = ModelKeys.selectedProvider
        let available = provider.signsIn ? ChatGPTAccount.signedIn
            : ModelKeys.key(provider) != nil || provider == .custom && ModelKeys.hasUsableKey
        guard available, let model = provider.piModel(ModelKeys.selectedModel) else {
            error = "Set up a model in Settings before asking Poki to use SwB."
            return
        }
        guard let client = try? session.messageClient() else { return }
        let session = session
        let tools = SwBAgentTools(client: client, available: { session.isCurrent(client) },
                                  readCache: { session.messages }, display: { session.receive($0) })
        let loop = PiLoop(provider: provider, model: model, tools: SwBAgentTools.specs, perform: tools.perform)
        let prompt = request
        self.loop = loop
        editing = false
        request = ""
        responses = []
        error = nil
        operation = Task {
            let outcome = await loop.run(prompt, instructions: SwBAgentTools.instructions, maxTurns: 3) {
                responses.append($0)
            }
            if !Task.isCancelled, outcome != .done {
                error = "Poki couldn’t finish this SwB request."
            }
            self.loop = nil
            operation = nil
        }
    }

    private func stop() {
        operation?.cancel()
        loop?.stop()
    }
}
