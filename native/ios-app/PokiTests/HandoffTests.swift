import CryptoKit
import XCTest
@testable import Poki

/// The installer on the Mac (bin/install-iphone.mjs) and Poki talk through Documents/PokiSetup/.
/// These run Poki's side with what the installer writes: a hello it can read, a model key sealed to
/// the phone's key, and Poki turning on by itself after a Poki Setup install.
@MainActor
final class HandoffTests: XCTestCase {
    private var defaultsSnapshot: DefaultsSnapshot?
    private var savedOpenAIKey: String?

    override func setUp() async throws {
        defaultsSnapshot = DefaultsSnapshot(keys: ["chat.provider", "wantsOn"])
        savedOpenAIKey = ModelKeys.key(.openai)
        PokiHandoff.forget()
    }

    override func tearDown() async throws {
        PokiHandoff.forget()
        defaultsSnapshot?.restore()
        defaultsSnapshot = nil
        if let key = savedOpenAIKey { try ModelKeys.save(key, for: .openai) } else { ModelKeys.remove(.openai) }
    }

    private func hello() throws -> [String: Any] {
        try TestJSON.decodeObject(Data(contentsOf: PokiHandoff.helloFile))
    }

    /// What src/install/model-key.mjs writes, made here with the same construction.
    private func sealed(_ secret: String, provider: String, to publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
        let sender = P256.KeyAgreement.PrivateKey()
        let epk = sender.publicKey.x963Representation
        let header = ["schema": ModelKeySeal.schema, "key_id": ModelKeySeal.keyID(publicKey), "provider": provider,
                      "bundle_id": Bundle.main.bundleIdentifier ?? "", "expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(600))]
        let key = try sender.sharedSecretFromKeyAgreement(with: publicKey)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: epk + publicKey.x963Representation, sharedInfo: Data(ModelKeySeal.schema.utf8), outputByteCount: 32)
        let aad = Data(["schema", "key_id", "provider", "bundle_id", "expires_at"].map { header[$0]! }.joined(separator: "\n").utf8)
        let box = try AES.GCM.seal(try TestJSON.encodeObject(["secret": secret]), using: key, authenticating: aad)
        var envelope = header
        envelope["epk"] = epk.base64URL
        envelope["nonce"] = Data(box.nonce).base64URL
        envelope["ct"] = (box.ciphertext + box.tag).base64URL
        return try TestJSON.encodeObject(envelope)
    }

    /// A model key the installer sealed to this phone is taken once: it becomes the chat's key, the file
    /// goes, the hello says which key took it, and the next hello offers a new key.
    func testASealedModelKeyIsTakenOnceAndTheHelloSaysSo() throws {
        do {
            try Keychain.write(Data("probe".utf8), account: "handoff.probe")
            Keychain.delete("handoff.probe")
        } catch {
            throw XCTSkip("this test host has no keychain (an unsigned build): \(error)")
        }
        let model = TestAppFactory.makeApp()
        model.handoffTick()
        let offer = try XCTUnwrap(try hello()["model_key"] as? [String: String])
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: XCTUnwrap(Data(base64URL: XCTUnwrap(offer["public_key"]))))
        XCTAssertEqual(offer["key_id"], ModelKeySeal.keyID(publicKey))
        let secret = "sk-proj-FAKEhandoffKEY0123456789"
        try sealed(secret, provider: "openai", to: publicKey).write(to: PokiHandoff.sealedKeyFile)

        model.handoffTick()
        XCTAssertEqual(ModelKeys.key(.openai), secret)
        XCTAssertEqual(ModelKeys.selectedProvider, .openai)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PokiHandoff.sealedKeyFile.path), "the sealed file is gone")
        let after = try hello()
        XCTAssertEqual((after["imported"] as? [String: String])?["key_id"], offer["key_id"])
        XCTAssertNotEqual((after["model_key"] as? [String: String])?["key_id"], offer["key_id"], "a key pair opens one sealed key")
        XCTAssertFalse(String(decoding: try Data(contentsOf: PokiHandoff.helloFile), as: UTF8.self).contains(secret))
        XCTAssertFalse(model.log.text.contains(secret), "the log names the provider, never the key")

        // The same file again (a copy someone kept) no longer opens: its phone key is gone.
        try sealed(secret, provider: "openai", to: publicKey).write(to: PokiHandoff.sealedKeyFile)
        ModelKeys.remove(.openai)
        model.handoffTick()
        XCTAssertNil(ModelKeys.key(.openai))
        XCTAssertFalse(FileManager.default.fileExists(atPath: PokiHandoff.sealedKeyFile.path))
    }

    /// The hello tells the installer whether the local connection answers, and the one sentence for the
    /// person when it does not.
    func testTheHelloSaysWhetherTheLocalConnectionAnswers() throws {
        let model = TestAppFactory.makeApp()
        model.loopback.simulate(.off)
        model.handoffTick()
        let off = try XCTUnwrap(try hello()["loopback"] as? [String: Any])
        XCTAssertEqual(off["working"] as? Bool, false)
        XCTAssertEqual(off["say"] as? String, model.loopbackSentence)
        XCTAssertTrue(model.loopbackSentence.contains("Connect to this iPhone") || model.loopbackSentence.contains("10.7.0.1"))
        model.loopback.simulate(.working(ms: 9))
        model.handoffTick()
        XCTAssertEqual((try hello()["loopback"] as? [String: Any])?["working"] as? Bool, true)
    }

    /// Installed by Poki Setup (its signing key waits in the container) and never turned on or off: Poki
    /// turns on by itself. Without Poki Setup's install, a new Poki waits for the owner.
    func testAPokiSetupInstallTurnsPokiOnByItself() throws {
        try XCTSkipIf(FileManager.default.fileExists(atPath: SelfSigner.handedIdentity.path), "Pending Poki Setup identity")
        UserDefaults.standard.removeObject(forKey: "wantsOn")
        XCTAssertFalse(TestAppFactory.makeApp().wantsOn)

        try installSetupIdentityFixture(at: SelfSigner.handedIdentity)
        UserDefaults.standard.removeObject(forKey: "wantsOn")
        XCTAssertTrue(TestAppFactory.makeApp().wantsOn)

        UserDefaults.standard.set(false, forKey: "wantsOn")
        XCTAssertFalse(TestAppFactory.makeApp().wantsOn, "an owner who turned Poki off keeps it off")
    }
}

extension XCTestCase {
    func installSetupIdentityFixture(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fixture = Data("{}".utf8)
        try fixture.write(to: url, options: .withoutOverwriting)
        let created = try FileManager.default.attributesOfItem(atPath: url.path)
        let number = try XCTUnwrap(created[.systemFileNumber] as? NSNumber)
        let modified = try XCTUnwrap(created[.modificationDate] as? Date)
        addTeardownBlock {
            guard let current = try? FileManager.default.attributesOfItem(atPath: url.path),
                  current[.systemFileNumber] as? NSNumber == number,
                  current[.modificationDate] as? Date == modified,
                  current[.size] as? Int == fixture.count else { return }
            try FileManager.default.removeItem(at: url)
        }
    }
}

final class SetupIdentityFixtureTests: XCTestCase {
    func testExistingIdentitySurvivesFixtureSetupAndCleanup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("identity.json")
        let original = Data("existing fixture".utf8)
        try original.write(to: file)
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: folder) }
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
        XCTAssertThrowsError(try installSetupIdentityFixture(at: file))
    }

    func testReplacementSurvivesCleanup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("identity.json")
        let replacement = Data("replacement".utf8)
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: folder) }
            XCTAssertEqual(try Data(contentsOf: file), replacement)
        }
        try installSetupIdentityFixture(at: file)
        try replacement.write(to: file, options: .atomic)
    }

    func testTemporaryIdentityIsRemovedAfterUse() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("identity.json")
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: folder) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        try installSetupIdentityFixture(at: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("{}".utf8))
    }
}
