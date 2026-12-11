import Foundation
import Observation
import SwiftUI

/// Background Lab switch (Settings › Advanced › Testing Options › Lab › Work in the Background). Off by default.
/// It is a marker file excluded from backups and kept out of SettingsVault, so a fresh install, a
/// reinstall and a restore from a backup all start with it off. Thread-safe: the background route reads
/// it on InProcessWDA's worker queue and PokiCore reads it on its own tasks.
final class BackgroundLabSwitch: @unchecked Sendable {
    static let shared = BackgroundLabSwitch(directory: defaultDirectory)

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Lab", isDirectory: true)
    }

    let file: URL
    private let lock = NSLock()
    private var on: Bool
    private var epoch = 0

    init(directory: URL) {
        file = directory.appendingPathComponent("background-on")
        on = FileManager.default.fileExists(atPath: file.path)
    }

    var isOn: Bool { lock.withLock { on } }
    /// Changes whenever the switch goes off or a background session ends: a step that began under an
    /// earlier one sends nothing.
    var session: Int { lock.withLock { epoch } }

    /// Turns the switch on or off and says where it ended up. A marker that cannot be written leaves it off.
    @discardableResult
    func set(_ value: Bool) -> Bool {
        var stored = false
        if value {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: file, options: .atomic)
                var url = file
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
                stored = true
            } catch {
                try? FileManager.default.removeItem(at: file)
            }
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        lock.withLock {
            on = stored
            epoch += 1
        }
        return stored
    }

    /// Ends the current background session: steps still on their way send nothing.
    func endSession() { lock.withLock { epoch += 1 } }
}

/// What Settings shows about Background Lab: the switch, the app a background session is using, and
/// whether this iPhone answered that background steps are not available yet.
@MainActor @Observable
final class BackgroundLab {
    static let shared = BackgroundLab()

    private(set) var isOn: Bool
    /// The app the current background session last read or acted in. Nil when no session is active.
    private(set) var activeApp: String?
    /// The automation session could not serve a background step on this iPhone in this launch.
    private(set) var unavailable = false
    /// Forgets PokiCore's looks (AppModel sets it).
    @ObservationIgnored var onEnd: (@MainActor () -> Void)?
    @ObservationIgnored private let storage: BackgroundLabSwitch

    init(storage: BackgroundLabSwitch = .shared) {
        self.storage = storage
        isOn = storage.isOn
    }

    func set(_ value: Bool) {
        isOn = storage.set(value)
        if !isOn { end() }
    }

    /// Stop, the switch going off, or a task ending: no later step uses this session's apps or numbers.
    func end() {
        storage.endSession()
        PKBackground.shared().endSession()
        onEnd?()
        activeApp = nil
    }

    func served(_ bundle: String) {
        guard isOn else { return }
        activeApp = bundle
        unavailable = false
    }

    func markUnavailable() { unavailable = true }
}

/// Settings › Advanced › Testing Options › Lab: the Background Lab switch, what a session is using, and its Stop.
struct BackgroundLabSection: View {
    @State private var lab = BackgroundLab.shared
    var body: some View {
        Section {
            Toggle("Work in the Background", isOn: Binding(get: { lab.isOn }, set: { lab.set($0) }))
                .accessibilityIdentifier("testing.backgroundLab")
            if lab.isOn, lab.unavailable {
                Text("Not available on this iPhone yet")
                    .font(.allo(.footnote)).foregroundStyle(Color(.secondaryLabel))
            } else if lab.isOn, let app = lab.activeApp {
                LabeledContent("In Use") { Text(verbatim: AppName.display(app) ?? app) }
                Button("End Background Session", role: .destructive) { lab.end() }
            }
        } header: {
            Group {
                Text("Lab")
            }
            .settingsHeader()
        } footer: {
            Group {
                Text("Off by default. Poki can read an open app and use a few of its controls while you use another app.")
            }
            .settingsFooter()
        }
    }
}

