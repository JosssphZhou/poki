import Foundation

/// A copy of the owner's settings in the Keychain, so they survive an update, a reinstall or a
/// sideloading tool that re-signs the app with a fresh container (UserDefaults lives in the container;
/// Keychain items outlive it). At launch, any setting missing from UserDefaults is put back from the
/// copy; while Poki runs, every change to a setting rewrites the copy. Development switches (`poki…`
/// launch arguments) are never kept.
enum SettingsVault {
    private static let account = "settings.v1"
    /// The settings kept: exact keys and prefixes.
    private static let keys: Set<String> = ["setup", "relayAddress", "relayEnabled", "voiceBridge", "wantsOn", "automationPath", "chatEngine", "appearance", AppLocalization.key, AppInterfaceSize.defaultsKey, WhatsNew.seenVersionKey, ComposerSettingsView.modelKey]
    private static let prefixes = ["chat.", "voice.", "models.", "idleStopSeconds"]

    private static func kept(_ key: String) -> Bool { keys.contains(key) || prefixes.contains { key.hasPrefix($0) } }

    /// Restores missing settings, then backs up any values that exist only on this installation.
    static func restore() {
        let data: Data?
        do { data = try Keychain.read(account) } catch { return }
        let saved = settings(in: data)
        let defaults = UserDefaults.standard
        var restored = 0
        for (key, value) in saved where kept(key) && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
            restored += 1
        }
        save(ifChangedFrom: saved)
        if restored > 0 { NSLog("Poki: restored %d settings from the Keychain", restored) }
    }

    /// The current kept settings, written to the Keychain.
    static func save() {
        do { save(ifChangedFrom: settings(in: try Keychain.read(account))) } catch { return }
    }

    private static func settings(in data: Data?) -> [String: Any] {
        guard let data, let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return saved
    }

    private static func save(ifChangedFrom saved: [String: Any]) {
        let settings = UserDefaults.standard.dictionaryRepresentation().filter { kept($0.key) }
        guard !settings.isEmpty, !NSDictionary(dictionary: saved).isEqual(to: settings),
              let data = try? PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0) else { return }
        try? Keychain.write(data, account: account)
    }

    nonisolated(unsafe) private static var observer: NSObjectProtocol?
    nonisolated(unsafe) private static var pending: DispatchWorkItem?

    /// Saves a second after the last change to UserDefaults.
    static func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            pending?.cancel()
            let work = DispatchWorkItem { save() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
    }
}
