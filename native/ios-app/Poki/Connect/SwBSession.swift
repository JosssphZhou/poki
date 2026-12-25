import Foundation
import Observation
import SwBKit

enum SwBFailure: Error {
    case invalidAddress, unavailable, invalidArguments, missingConversation, finishedWithoutReply, timeout
}

protocol SwBMessaging: Sendable {
    func send(to agent: String, body: String, project: String?, title: String?) async throws -> SwBSendReceipt
    func inbox(sinceCursor: Int?, conversation: String?, limit: Int, project: String?, peek: Bool) async throws -> SwBInbox
    func reply(conversation: String, body: String, final: Bool) async throws -> SwBSendReceipt
    func wait(conversation: String?, timeout: TimeInterval?, project: String?) async throws -> SwBInbox
}

extension SwBClient: SwBMessaging {}

struct SwBInboxEntry: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let cursor: Int
    let handle: String
    let kind: String
    let inReplyTo: String?
    let sender: String?
    let owner: String
    let trust: String?
    let text: String?

    init(_ message: SwBMessage) {
        id = message.id
        cursor = message.cursor
        handle = message.handle
        kind = message.kind
        inReplyTo = message.inReplyTo
        sender = message.sender?.agent ?? message.sender?.label
        owner = message.owner
        trust = message.trust ?? message.sender?.trust
        text = message.text
    }
}

final class SwBConnectionTokens: TokenStore, @unchecked Sendable {
    private let store: any TokenStore
    private let lock = NSLock()
    private var revoked = false
    private var saved = false

    init(_ store: any TokenStore) { self.store = store }

    func load(for serverURL: URL) throws -> Data? {
        try lock.withLock { revoked ? nil : try store.load(for: serverURL) }
    }

    func save(_ data: Data, for serverURL: URL) throws {
        try lock.withLock {
            guard !revoked else { throw SwBFailure.unavailable }
            try store.save(data, for: serverURL)
            saved = true
        }
    }

    func remove(for serverURL: URL) throws {
        try lock.withLock { try store.remove(for: serverURL) }
    }

    func revoke(for serverURL: URL, onlyIfSaved: Bool = false) throws {
        try lock.withLock {
            if saved || !onlyIfSaved { try store.remove(for: serverURL) }
            revoked = true
        }
    }
}

@MainActor @Observable
final class SwBSession {
    static let shared = SwBSession()
    enum Status: Equatable { case disconnected, connecting, connected, unavailable }

    private(set) var status = Status.disconnected
    private(set) var server: URL?
    private(set) var messages: [SwBInboxEntry] = []
    private(set) var busy = false
    private(set) var revision = 0
    private(set) var foreground = false
    private var client: SwBClient?
    private var tokens: SwBConnectionTokens?
    private var inboxCursor = 0
    private let defaults: UserDefaults
    private let keychain: any TokenStore
    private let inboxURL: URL
    private static let addressKey = "swb.serverAddress"

    private struct SavedInbox: Codable {
        let server: URL
        let cursor: Int
        let messages: [SwBInboxEntry]
    }

    init(defaults: UserDefaults = .standard,
         keychain: any TokenStore = KeychainTokenStore(service: "\(Bundle.main.bundleIdentifier ?? "Poki").swb"),
         inboxURL: URL = URL.applicationSupportDirectory.appending(path: "SwB/Inbox.json")) {
        self.defaults = defaults
        self.keychain = keychain
        self.inboxURL = inboxURL
        if let saved = defaults.string(forKey: Self.addressKey), let address = try? Self.address(saved) {
            server = address
            status = .unavailable
            installClient(for: address)
            if let data = try? Data(contentsOf: inboxURL),
               let inbox = try? JSONDecoder().decode(SavedInbox.self, from: data), inbox.server == address {
                messages = Array(inbox.messages.prefix(100))
                inboxCursor = inbox.cursor
            }
        }
    }

    static func address(_ entered: String) throws -> URL {
        let value = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty,
              (scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))),
              parts.user == nil, parts.password == nil, parts.percentEncodedQuery == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443),
              parts.percentEncodedPath.split(separator: "/").allSatisfy({ segment in
                  guard let decoded = segment.removingPercentEncoding else { return false }
                  return decoded != "." && decoded != ".." && !decoded.contains("/") && !decoded.contains("\\")
              })
        else { throw SwBFailure.invalidAddress }
        parts.scheme = scheme
        if !host.contains(":") { parts.host = host }
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url else { throw SwBFailure.invalidAddress }
        return url
    }

    func connect(address entered: String, authenticate: (SwBClient) async throws -> Void) async throws {
        guard foreground, !busy, server == nil else { throw SwBFailure.unavailable }
        let address = try Self.address(entered)
        let tokens = SwBConnectionTokens(keychain)
        let client = SwBClient(serverURL: address, tokenStore: tokens)
        busy = true
        status = .connecting
        defer { busy = false }
        do {
            try await authenticate(client)
            try Task.checkCancellation()
            try await Self.verify(client)
            try Task.checkCancellation()
        } catch {
            do {
                try tokens.revoke(for: address, onlyIfSaved: true)
                status = .disconnected
            } catch {
                save(address, client: client, tokens: tokens)
                status = .unavailable
            }
            await client.disconnect()
            throw error
        }
        save(address, client: client, tokens: tokens)
        status = .connected
    }

    func disconnect() async throws {
        guard !busy, let server, let tokens else { return }
        busy = true
        defer { busy = false }
        do { try FileManager.default.removeItem(at: inboxURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
        try tokens.revoke(for: server)
        let client = client
        self.client = nil
        self.tokens = nil
        self.server = nil
        defaults.removeObject(forKey: Self.addressKey)
        inboxCursor = 0
        messages = []
        status = .disconnected
        revision += 1
        await client?.disconnect()
    }

    func setForeground(_ foreground: Bool) {
        self.foreground = foreground
    }

    func listen() async {
        guard foreground, !busy, let client else { return }
        while isCurrent(client) {
            do {
                try await Self.verify(client)
                guard isCurrent(client) else { return }
                status = .connected
                try await catchUp(client)
                for await message in client.messages() {
                    guard isCurrent(client) else { return }
                    receive([message], through: message.cursor)
                }
            } catch {}
            guard isCurrent(client) else { return }
            status = .unavailable
            await client.disconnect()
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func messageClient() throws -> SwBClient {
        guard foreground, status == .connected, !busy, let client else { throw SwBFailure.unavailable }
        return client
    }

    func isCurrent(_ client: SwBClient) -> Bool {
        foreground && !Task.isCancelled && self.client === client
    }

    func receive(_ incoming: [SwBMessage], through cursor: Int? = nil) {
        var seen = Set(messages.map(\.id))
        let new = incoming.filter { seen.insert($0.id).inserted }.map(SwBInboxEntry.init)
        if !new.isEmpty {
            messages = Array((messages + new).sorted { $0.cursor > $1.cursor }.prefix(100))
        }
        let previousCursor = inboxCursor
        inboxCursor = max(inboxCursor, cursor ?? 0)
        if !new.isEmpty || inboxCursor != previousCursor { saveInbox() }
    }

    private func saveInbox() {
        guard let server else { return }
        do {
            var directory = inboxURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            let data = try JSONEncoder().encode(SavedInbox(server: server, cursor: inboxCursor, messages: messages))
            try data.write(to: inboxURL, options: [.atomic, .completeFileProtection])
        } catch {}
    }

    private func catchUp(_ client: SwBClient) async throws {
        while isCurrent(client) {
            let cursor = inboxCursor
            let inbox = try await client.inbox(sinceCursor: cursor, peek: true)
            guard isCurrent(client), !inbox.items.isEmpty, inbox.cursor > cursor else { return }
            receive(inbox.items, through: inbox.cursor)
            if inbox.items.count < 50 { return }
        }
    }

    private func installClient(for server: URL) {
        let tokens = SwBConnectionTokens(keychain)
        self.tokens = tokens
        client = SwBClient(serverURL: server, tokenStore: tokens)
    }

    private func save(_ address: URL, client: SwBClient, tokens: SwBConnectionTokens) {
        defaults.set(address.absoluteString, forKey: Self.addressKey)
        server = address
        self.client = client
        self.tokens = tokens
        revision += 1
    }

    private static func verify(_ client: SwBClient) async throws {
        let tools = try await client.capabilities().toolNames
        guard Set(["send", "wait", "inbox", "reply"]).isSubset(of: tools) else { throw SwBFailure.unavailable }
    }
}
