import SwiftUI
import UIKit

enum MacSettingsSymbols {
    static let mac = "laptopcomputer"
    static let scanQR = "qrcode.viewfinder"
    static let localNetworkDenied = "wifi.exclamationmark"
    static let offline = "wifi.slash"
    static let warning = "exclamationmark.triangle"
    static let warningFill = "exclamationmark.triangle.fill"
    static let nearbyEmpty = "dot.radiowaves.left.and.right"
    static let manualEntry = "keyboard"
    static let refresh = "arrow.clockwise"
    static let unpair = "personalhotspot.slash"
    static let selected = "checkmark.circle.fill"
    static let unselected = "circle"
    static let clearField = "xmark.circle.fill"

    static let all: [String] = [
        mac, scanQR, localNetworkDenied, offline, warning, warningFill,
        nearbyEmpty, manualEntry, refresh, unpair, selected, unselected, clearField,
    ]
}

enum MacPairingRoute: Hashable {
    case manual(MacForwardDiscoveredMac?)
}

enum MacSettingsHomeRowState: Equatable {
    case unpaired
    case paired(name: String, connected: Bool)
    case offline
    case credentialsExpired

    var value: String {
        switch self {
        case .unpaired:
            return AppLocalization.text(LocalizedStringResource("Not Paired"))
        case .paired(let name, _):
            return name
        case .offline:
            return AppLocalization.text(LocalizedStringResource("Unable to Connect"))
        case .credentialsExpired:
            return AppLocalization.text(LocalizedStringResource("Credentials Expired"))
        }
    }

    var warns: Bool {
        switch self {
        case .offline, .credentialsExpired:
            return true
        case .unpaired, .paired:
            return false
        }
    }

    var dot: Color? {
        switch self {
        case .paired(_, true):
            return Tint.green
        case .unpaired, .paired(_, false), .offline, .credentialsExpired:
            return nil
        }
    }

    static func resolve(
        config: MacForwardConfig?,
        probeState: MacForwardProbeState
    ) -> MacSettingsHomeRowState {
        guard let config else { return .unpaired }
        guard let result = probeState.result(for: config.endpoint) else {
            return .paired(name: config.displayName, connected: false)
        }
        switch result.outcome {
        case .connected:
            return .paired(name: config.displayName, connected: true)
        case .failed(.unauthorized):
            return .credentialsExpired
        case .failed:
            return .offline
        }
    }
}

enum MacSettingsViewState: Equatable {
    case unpaired
    case pairedChecking(config: MacForwardConfig, previous: MacForwardProbeResult?)
    case pairedUnchecked(config: MacForwardConfig)
    case pairedOnline(config: MacForwardConfig, toolCount: Int, checkedAt: Date)
    case pairedOffline(config: MacForwardConfig, failure: MacForwardProbeFailure, checkedAt: Date)
    case pairedUnauthorized(config: MacForwardConfig, checkedAt: Date)

    static func resolve(
        config: MacForwardConfig?,
        probeState: MacForwardProbeState
    ) -> MacSettingsViewState {
        guard let config else { return .unpaired }
        switch probeState {
        case .idle:
            return .pairedUnchecked(config: config)
        case .checking(let target, let previous):
            if target == config.endpoint {
                return .pairedChecking(config: config, previous: previous)
            }
            return .pairedUnchecked(config: config)
        case .finished(let result):
            guard result.endpoint == config.endpoint else {
                return .pairedUnchecked(config: config)
            }
            switch result.outcome {
            case .connected(let toolCount):
                return .pairedOnline(config: config, toolCount: toolCount, checkedAt: result.checkedAt)
            case .failed(.unauthorized):
                return .pairedUnauthorized(config: config, checkedAt: result.checkedAt)
            case .failed(let failure):
                return .pairedOffline(config: config, failure: failure, checkedAt: result.checkedAt)
            }
        }
    }
}

enum MacForwardProbeCopy {
    static func offlineBanner(for failure: MacForwardProbeFailure) -> String {
        switch failure {
        case .localNetworkDenied:
            return AppLocalization.text(LocalizedStringResource("Local Network access is off for Poki. Turn on Local Network in Settings to find and connect to your Mac."))
        case .unauthorized:
            return unauthorizedBanner()
        case .forbidden:
            return AppLocalization.text(LocalizedStringResource("Mac refused the connection request (HTTP 403)."))
        case .redirectBlocked:
            return AppLocalization.text(LocalizedStringResource("Mac returned an unexpected redirect, which Poki blocks."))
        case .protocolError, .httpStatus:
            return AppLocalization.text(LocalizedStringResource("Mac returned an unexpected response."))
        case .unreachable:
            return AppLocalization.text(LocalizedStringResource("Unable to connect to Mac. Make sure the Poki service is running on your Mac and both devices are on the same network."))
        }
    }

    static func unauthorizedBanner() -> String {
        AppLocalization.text(LocalizedStringResource("Mac rejected the access credentials (token revoked or expired). Scan a QR code to pair again."))
    }

    static func toolsReadyText(_ count: Int) -> String {
        AppLocalization.text(LocalizedStringResource("\(count) ready"))
    }

    static func lastCheckedText(from date: Date, now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 {
            return AppLocalization.text(LocalizedStringResource("Just now"))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLocalization.locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

@Observable
@MainActor
final class MacPairingManualModel {
    var serverAddress: String
    var pairingCode: String
    var selectedMacName: String?
    private(set) var isSubmitting = false
    private(set) var failure: MacForwardPairingFailure?

    init(preselected: MacForwardDiscoveredMac? = nil) {
        serverAddress = preselected?.baseURLString ?? ""
        pairingCode = ""
        selectedMacName = preselected?.displayName
    }

    var isAddressError: Bool {
        failure == .link(.missingURL) || failure == .link(.invalidURL)
    }

    var isCodeError: Bool {
        switch failure {
        case .codeExpired, .codeAlreadyUsed, .codeInvalid, .link(.missingCode), .link(.invalidCode):
            return true
        default:
            return false
        }
    }

    var isLocalNetworkDenied: Bool {
        if case .localNetworkDenied = failure { return true }
        return false
    }

    var codeFieldBadge: String? {
        failure.flatMap(MacForwardPairingCopy.codeFieldBadge)
    }

    var errorMessage: String? {
        failure.map(MacForwardPairingCopy.manualFailureReason)
    }

    func selectNearbyMac(_ mac: MacForwardDiscoveredMac) {
        serverAddress = mac.baseURLString
        selectedMacName = mac.displayName
        if isAddressError {
            failure = nil
        }
    }

    func didEditAddress() {
        if isAddressError {
            failure = nil
        }
    }

    func didEditCode() {
        if isCodeError {
            failure = nil
        }
    }

    @discardableResult
    func submit(using voice: VoiceModel) async -> MacForwardConfig? {
        guard !isSubmitting else { return nil }
        let link: MacForwardPairingLink
        switch MacForwardPairingLink.makeManualLink(
            urlString: serverAddress,
            codeString: pairingCode,
            macName: selectedMacName
        ) {
        case .success(let value):
            link = value
        case .failure(let error):
            failure = .link(error)
            return nil
        }

        isSubmitting = true
        failure = nil
        defer { isSubmitting = false }

        do {
            let config = try await voice.pairMacForward(
                baseURL: link.baseURL,
                code: link.code,
                label: "iPhone",
                fallbackMacName: link.macName
            )
            _ = await voice.probeMacForwardConnection()
            return config
        } catch {
            failure = MacForwardPairingFailure.classify(error, fallbackHost: link.endpoint.displayHost)
            return nil
        }
    }
}

@Observable
@MainActor
final class MacPairingScanState {
    var isScannerPresented = false
    private(set) var scanError: MacForwardPairingFailure?
    private(set) var isPairingFromScan = false

    func beginScan() {
        scanError = nil
        isScannerPresented = true
    }

    func clearError() {
        scanError = nil
    }

    func handleScannedURL(
        _ url: URL,
        using voice: VoiceModel,
        onPaired: (() -> Void)? = nil
    ) async {
        guard case .valid(let link) = MacForwardPairingLink.parse(url) else {
            if case .invalid(let error) = MacForwardPairingLink.parse(url) {
                scanError = .link(error)
            }
            return
        }
        isPairingFromScan = true
        scanError = nil
        defer { isPairingFromScan = false }
        do {
            _ = try await voice.pairMacForward(
                baseURL: link.baseURL,
                code: link.code,
                label: "iPhone",
                fallbackMacName: link.macName
            )
            _ = await voice.probeMacForwardConnection()
            onPaired?()
        } catch {
            scanError = MacForwardPairingFailure.classify(error, fallbackHost: link.endpoint.displayHost)
        }
    }
}

struct MacPairingSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var discovery: MacForwardDiscovery
    @State private var discoveryToken: UUID?
    @State private var scanState: MacPairingScanState
    @State private var presentManualEntry = false
    @State private var unpairConfirmPresented = false
    @State private var now = Date()

    init(
        discovery: MacForwardDiscovery? = nil,
        scanState: MacPairingScanState? = nil
    ) {
        _discovery = State(initialValue: discovery ?? MacForwardDiscovery())
        _scanState = State(initialValue: scanState ?? MacPairingScanState())
    }

    private var currentConfig: MacForwardConfig? {
        model.voice.observedMacForwardConfig
    }

    private var viewState: MacSettingsViewState {
        MacSettingsViewState.resolve(config: currentConfig, probeState: model.voice.macForward.probeState)
    }

    var body: some View {
        @Bindable var scanState = scanState
        List {
            switch viewState {
            case .unpaired:
                unpairedContent
            case .pairedOnline(let config, let toolCount, let checkedAt):
                pairedOnlineContent(config: config, toolCount: toolCount, checkedAt: checkedAt, isChecking: false)
            case .pairedChecking(let config, let previous):
                if case .connected(let count) = previous?.outcome, let checkedAt = previous?.checkedAt {
                    pairedOnlineContent(config: config, toolCount: count, checkedAt: checkedAt, isChecking: true)
                } else if case .failed(.unauthorized) = previous?.outcome, let checkedAt = previous?.checkedAt {
                    pairedUnauthorizedContent(config: config, checkedAt: checkedAt)
                } else if case .failed(let failure) = previous?.outcome, let checkedAt = previous?.checkedAt {
                    pairedOfflineContent(config: config, failure: failure, checkedAt: checkedAt, isChecking: true)
                } else {
                    pairedCheckingInitialContent(config: config)
                }
            case .pairedUnchecked(let config):
                pairedCheckingInitialContent(config: config)
            case .pairedOffline(let config, let failure, let checkedAt):
                pairedOfflineContent(config: config, failure: failure, checkedAt: checkedAt, isChecking: false)
            case .pairedUnauthorized(let config, let checkedAt):
                pairedUnauthorizedContent(config: config, checkedAt: checkedAt)
            }
        }
        .navigationTitle(AppLocalization.text("Mac"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: MacPairingRoute.self) { route in
            Group {
                switch route {
                case .manual(let preselected):
                    MacPairingManualView(discovery: discovery, preselected: preselected)
                }
            }
            .settingsPage()
        }
        .navigationDestination(isPresented: $presentManualEntry) {
            MacPairingManualView(discovery: discovery, preselected: nil)
                .settingsPage()
        }
        .sheet(isPresented: $scanState.isScannerPresented) {
            MacPairingScannerSheet { url in
                Task {
                    await scanState.handleScannedURL(url, using: model.voice) {
                        now = Date()
                    }
                }
            }
        }
        .confirmationDialog(
            AppLocalization.text("Unpair from Mac?"),
            isPresented: $unpairConfirmPresented,
            titleVisibility: .visible
        ) {
            Button(AppLocalization.text("Unpair"), role: .destructive) {
                scanState.clearError()
                model.voice.clearMacForward()
            }
            Button(AppLocalization.text("Cancel"), role: .cancel) {}
        } message: {
            Text("The saved service address and access credentials on this iPhone will be removed.")
        }
        .onAppear {
            now = Date()
            syncDiscoveryLifecycle()
            if currentConfig != nil {
                Task { await model.voice.probeMacForwardConnectionIfNeeded() }
            }
        }
        .onDisappear {
            endDiscoverySession()
        }
        .onChange(of: model.voice.macForward.configRevision) { _, _ in
            now = Date()
            syncDiscoveryLifecycle()
            if currentConfig != nil {
                scanState.clearError()
                Task { await model.voice.probeMacForwardConnectionIfNeeded() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            now = Date()
            if currentConfig == nil {
                discovery.retryIfPermissionDenied()
            } else if case .pairedOffline(_, .localNetworkDenied, _) = viewState {
                Task { await model.voice.probeMacForwardConnection() }
            }
        }
    }

    // MARK: - State 1: Unpaired

    @ViewBuilder
    private var unpairedContent: some View {
        if discovery.state == .permissionDenied {
            Section {
                MacAlertBanner(
                    tone: .amber,
                    symbol: MacSettingsSymbols.localNetworkDenied,
                    message: AppLocalization.text(LocalizedStringResource("Local Network access is off for Poki. Turn on Local Network in Settings to find and connect to your Mac.")),
                    showsSettingsAction: true,
                    onRetry: { discovery.restart() }
                )
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("mac.settings.localNetworkDenied")
        }

        if let scanError = scanState.scanError {
            scanErrorSection(scanError)
        }

        Section {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    SettingsIcon(symbol: MacSettingsSymbols.mac, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect Mac")
                            .font(.allo(.headline, .semibold))
                            .foregroundStyle(Color(.label))
                        Text("Use Mac tools and files")
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    MacStepRow(number: "1") {
                        Text(Self.terminalCommandStepText())
                            .font(.allo(.subheadline))
                            .foregroundStyle(Color(.secondaryLabel))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    MacStepRow(number: "2") {
                        Text("Scan the QR code, or select a nearby Mac to enter the pairing code")
                            .font(.allo(.subheadline))
                            .foregroundStyle(Color(.secondaryLabel))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                MacPrimaryButton(
                    title: "Scan QR Code to Pair",
                    symbol: MacSettingsSymbols.scanQR,
                    busy: scanState.isPairingFromScan,
                    disabled: scanState.isPairingFromScan
                ) {
                    scanState.beginScan()
                }
                .accessibilityIdentifier("mac.settings.scan")
            }
            .padding(.vertical, 4)
        }

        if !discovery.macs.isEmpty || discovery.state != .permissionDenied {
            Section {
                if !discovery.macs.isEmpty {
                    ForEach(discovery.macs) { mac in
                        NavigationLink(value: MacPairingRoute.manual(mac)) {
                            HStack(spacing: SettingsRowMetrics.iconSpacing) {
                                SettingsIcon(symbol: MacSettingsSymbols.mac)
                                    .padding(.vertical, SettingsRowMetrics.iconLineInset)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: mac.displayName)
                                        .font(.allo(.body, .medium))
                                        .foregroundStyle(Color(.label))
                                        .lineLimit(1)
                                    Text(verbatim: mac.endpoint.displayHost)
                                        .font(.allo(.footnote))
                                        .foregroundStyle(Color(.secondaryLabel))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Text("Pair")
                                    .font(.allo(.subheadline, .medium))
                                    .foregroundStyle(Tint.blueText)
                            }
                        }
                        .accessibilityIdentifier("mac.settings.nearby.\(mac.id)")
                    }
                } else {
                    HStack(spacing: SettingsRowMetrics.iconSpacing) {
                        if discovery.state == .searching {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: SettingsRowMetrics.iconSize, height: SettingsRowMetrics.iconSize)
                        } else {
                            SettingsIcon(symbol: MacSettingsSymbols.nearbyEmpty, neutral: true)
                        }
                        Text(discovery.state == .searching ? LocalizedStringKey("Searching…") : LocalizedStringKey("No nearby Macs found"))
                            .font(.allo(.subheadline))
                            .foregroundStyle(Color(.secondaryLabel))
                        Spacer(minLength: 0)
                    }
                    .accessibilityIdentifier("mac.settings.nearbyEmpty")
                }
            } header: {
                HStack {
                    SettingsHeader("Nearby Macs")
                    Spacer()
                    if discovery.state == .searching {
                        Text("Searching…")
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                            .textCase(nil)
                    } else {
                        Button("Refresh") { discovery.restart() }
                            .font(.allo(.footnote, .medium))
                            .foregroundStyle(Tint.blueText)
                            .textCase(nil)
                    }
                }
                .settingsHeader()
            }
        }

        Section {
            NavigationLink(value: MacPairingRoute.manual(nil)) {
                SettingsRow(title: "Enter Address and Code Manually", symbol: "keyboard")
            }
            .accessibilityIdentifier("mac.settings.manual")
        }
    }

    // MARK: - State 3: Paired Online & Checking

    @ViewBuilder
    private func pairedCheckingInitialContent(config: MacForwardConfig) -> some View {
        Section {
            pairedDeviceHeaderRow(
                name: config.displayName,
                iconTone: .accent,
                badge: .checking
            )
            LabeledContent("Service Address") {
                Text(verbatim: config.endpoint.displayHost)
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } header: {
            Group { SettingsHeader("Paired Device") }.settingsHeader()
        }

        pairedManagementSection(isChecking: true)
        unpairSectionWithFooter
    }

    @ViewBuilder
    private func pairedOnlineContent(
        config: MacForwardConfig,
        toolCount: Int,
        checkedAt: Date,
        isChecking: Bool
    ) -> some View {
        if let scanError = scanState.scanError {
            scanErrorSection(scanError)
        }

        Section {
            pairedDeviceHeaderRow(
                name: config.displayName,
                iconTone: .accent,
                badge: isChecking ? .checking : .connected
            )
            LabeledContent("Service Address") {
                Text(verbatim: config.endpoint.displayHost)
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Available Tools") {
                Text(verbatim: MacForwardProbeCopy.toolsReadyText(toolCount))
                    .font(.allo(.subheadline, .medium))
                    .foregroundStyle(Tint.greenInk)
            }
            .accessibilityIdentifier("mac.settings.toolsCount")
            LabeledContent("Last Checked") {
                Text(verbatim: MacForwardProbeCopy.lastCheckedText(from: checkedAt, now: now))
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .accessibilityIdentifier("mac.settings.lastChecked")
        } header: {
            Group { SettingsHeader("Paired Device") }.settingsHeader()
        }

        pairedManagementSection(isChecking: isChecking)
        unpairSectionWithFooter
    }

    @ViewBuilder
    private func pairedManagementSection(isChecking: Bool) -> some View {
        Section {
            Button {
                scanState.clearError()
                now = Date()
                Task { await model.voice.probeMacForwardConnection() }
            } label: {
                HStack(spacing: SettingsRowMetrics.iconSpacing) {
                    SettingsIcon(symbol: "arrow.clockwise")
                        .padding(.vertical, SettingsRowMetrics.iconLineInset)
                    Text("Check Connection")
                        .font(.allo(.body))
                        .foregroundStyle(Tint.blueText)
                    Spacer(minLength: 8)
                    if isChecking {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isChecking)
            .accessibilityIdentifier("mac.settings.checkConnection")

            NavigationLink(value: MacPairingRoute.manual(nil)) {
                SettingsRow(title: "Pair Again", symbol: "qrcode.viewfinder")
            }
            .accessibilityIdentifier("mac.settings.pairAgain")
        } header: {
            Group { SettingsHeader("Connection Management") }.settingsHeader()
        }
    }

    @ViewBuilder
    private var unpairSectionWithFooter: some View {
        Section {
            Button(role: .destructive) {
                unpairConfirmPresented = true
            } label: {
                HStack(spacing: SettingsRowMetrics.iconSpacing) {
                    MacDestructiveIcon(symbol: MacSettingsSymbols.unpair)
                    Text("Unpair")
                        .font(.allo(.body))
                        .foregroundStyle(Tint.red)
                    Spacer(minLength: 0)
                }
            }
            .accessibilityIdentifier("mac.settings.unpair")
        } footer: {
            Group {
                Text("Unpairing removes the saved Mac address and access credentials from this iPhone.")
            }
            .settingsFooter()
        }
    }

    // MARK: - State 4a: Offline / Unreachable

    @ViewBuilder
    private func pairedOfflineContent(
        config: MacForwardConfig,
        failure: MacForwardProbeFailure,
        checkedAt: Date,
        isChecking: Bool
    ) -> some View {
        let localDenied: Bool = {
            if case .localNetworkDenied = failure { return true }
            return false
        }()

        if let scanError = scanState.scanError {
            scanErrorSection(scanError)
        }

        Section {
            MacAlertBanner(
                tone: .amber,
                symbol: localDenied ? "wifi.exclamationmark" : "wifi.slash",
                message: MacForwardProbeCopy.offlineBanner(for: failure),
                showsSettingsAction: localDenied,
                onRetry: nil
            )
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("mac.settings.offlineBanner")

        Section {
            pairedDeviceHeaderRow(
                name: config.displayName,
                iconTone: .warning,
                badge: isChecking ? .checking : .offline
            )
            LabeledContent("Service Address") {
                Text(verbatim: config.endpoint.displayHost)
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Last Checked") {
                Text(verbatim: MacForwardProbeCopy.lastCheckedText(from: checkedAt, now: now))
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        } header: {
            Group { SettingsHeader("Paired Device") }.settingsHeader()
        }

        Section {
            VStack(spacing: 12) {
                MacPrimaryButton(
                    title: "Try Again",
                    symbol: "arrow.clockwise",
                    busy: isChecking,
                    disabled: isChecking
                ) {
                    scanState.clearError()
                    now = Date()
                    Task { await model.voice.probeMacForwardConnection() }
                }
                .accessibilityIdentifier("mac.settings.retry")

                MacSecondaryButton(
                    title: "Scan QR Code to Pair",
                    symbol: "qrcode.viewfinder",
                    disabled: scanState.isPairingFromScan
                ) {
                    scanState.beginScan()
                }
                .accessibilityIdentifier("mac.settings.scan")

                MacDestructiveCardButton(title: "Unpair", symbol: MacSettingsSymbols.unpair) {
                    unpairConfirmPresented = true
                }
                .accessibilityIdentifier("mac.settings.unpair")
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: - State 4b: Credentials Expired (HTTP 401)

    @ViewBuilder
    private func pairedUnauthorizedContent(
        config: MacForwardConfig,
        checkedAt: Date
    ) -> some View {
        if let scanError = scanState.scanError {
            scanErrorSection(scanError)
        }

        Section {
            MacAlertBanner(
                tone: .red,
                symbol: MacSettingsSymbols.warning,
                message: MacForwardProbeCopy.unauthorizedBanner(),
                showsSettingsAction: false,
                onRetry: nil
            )
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("mac.settings.unauthorizedBanner")

        Section {
            pairedDeviceHeaderRow(
                name: config.displayName,
                iconTone: .destructive,
                badge: .credentialsExpired
            )
            LabeledContent("Service Address") {
                Text(verbatim: config.endpoint.displayHost)
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Last Checked") {
                Text(verbatim: MacForwardProbeCopy.lastCheckedText(from: checkedAt, now: now))
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        } header: {
            Group { SettingsHeader("Paired Device") }.settingsHeader()
        }

        Section {
            VStack(spacing: 12) {
                MacPrimaryButton(
                    title: "Scan QR Code to Pair",
                    symbol: MacSettingsSymbols.scanQR,
                    busy: scanState.isPairingFromScan,
                    disabled: scanState.isPairingFromScan
                ) {
                    scanState.beginScan()
                }
                .accessibilityIdentifier("mac.settings.scan")

                MacSecondaryButton(
                    title: "Enter Address and Code Manually",
                    symbol: MacSettingsSymbols.manualEntry
                ) {
                    presentManualEntry = true
                }
                .accessibilityIdentifier("mac.settings.manual")

                MacDestructiveCardButton(title: "Unpair", symbol: MacSettingsSymbols.unpair) {
                    unpairConfirmPresented = true
                }
                .accessibilityIdentifier("mac.settings.unpair")
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: - Helpers

    private enum StatusBadgeKind {
        case connected, checking, offline, credentialsExpired
    }

    private enum DeviceIconTone {
        case accent, warning, destructive
    }

    @ViewBuilder
    private func pairedDeviceHeaderRow(
        name: String,
        iconTone: DeviceIconTone,
        badge: StatusBadgeKind
    ) -> some View {
        HStack(spacing: SettingsRowMetrics.iconSpacing) {
            switch iconTone {
            case .accent:
                SettingsIcon(symbol: MacSettingsSymbols.mac)
                    .padding(.vertical, SettingsRowMetrics.iconLineInset)
            case .warning:
                SettingsIcon(symbol: MacSettingsSymbols.mac, warns: true)
                    .padding(.vertical, SettingsRowMetrics.iconLineInset)
            case .destructive:
                MacDestructiveIcon(symbol: MacSettingsSymbols.mac)
            }
            Text(verbatim: name)
                .font(.allo(.body, .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
            Spacer(minLength: 8)
            switch badge {
            case .connected:
                MacStatusPill(title: "Connected", dotColor: Tint.green, textColor: Tint.greenInk, fillColor: Tint.greenSoft)
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Checking…")
                        .font(.allo(.footnote, .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            case .offline:
                MacStatusPill(title: "Unable to Connect", dotColor: Tint.amber, textColor: Tint.amberInk, fillColor: Tint.amberSoft)
            case .credentialsExpired:
                MacStatusPill(title: "Credentials Expired", dotColor: Tint.red, textColor: Tint.redInk, fillColor: Tint.redSoft)
            }
        }
    }

    private func syncDiscoveryLifecycle() {
        if currentConfig == nil {
            if discoveryToken == nil {
                discoveryToken = discovery.beginSession()
            }
        } else {
            endDiscoverySession()
        }
    }

    private func endDiscoverySession() {
        if let token = discoveryToken {
            discovery.endSession(token)
            discoveryToken = nil
        }
    }

    @ViewBuilder
    private func scanErrorSection(_ error: MacForwardPairingFailure) -> some View {
        let localDenied = isLocalNetworkDenied(error)
        Section {
            MacAlertBanner(
                tone: localDenied ? .amber : .red,
                symbol: localDenied ? MacSettingsSymbols.localNetworkDenied : MacSettingsSymbols.warningFill,
                message: MacForwardPairingCopy.failureReason(error),
                showsSettingsAction: localDenied,
                onRetry: localDenied && currentConfig == nil ? { discovery.restart() } : nil
            )
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("mac.settings.scanError")
    }

    private func isLocalNetworkDenied(_ failure: MacForwardPairingFailure) -> Bool {
        if case .localNetworkDenied = failure { return true }
        return false
    }

    private static func terminalCommandStepText() -> AttributedString {
        let command = "poki-cli pair create"
        let full = AppLocalization.text(LocalizedStringResource("Run \(command) in Mac Terminal"))
        var attributed = AttributedString(full)
        if let range = attributed.range(of: command) {
            attributed[range].font = .system(.subheadline, design: .monospaced).weight(.semibold)
            attributed[range].foregroundColor = Color(.label)
            if range.lowerBound > attributed.startIndex {
                let prevIndex = attributed.characters.index(before: range.lowerBound)
                if !attributed.characters[prevIndex].isWhitespace {
                    attributed.insert(AttributedString("\u{2009}"), at: range.lowerBound)
                }
            }
        }
        return attributed
    }
}

// MARK: - State 2: Manual Entry & Nearby Discovery View

struct MacPairingManualView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    var discovery: MacForwardDiscovery
    @State private var manual: MacPairingManualModel
    @State private var discoveryToken: UUID?
    @State private var scannerPresented = false

    init(discovery: MacForwardDiscovery, preselected: MacForwardDiscoveredMac? = nil) {
        self.discovery = discovery
        _manual = State(initialValue: MacPairingManualModel(preselected: preselected))
    }

    init(discovery: MacForwardDiscovery, manual: MacPairingManualModel) {
        self.discovery = discovery
        _manual = State(initialValue: manual)
    }

    var body: some View {
        List {
            if !discovery.macs.isEmpty {
                Section {
                    ForEach(discovery.macs) { mac in
                        let selected = manual.serverAddress == mac.baseURLString
                        Button {
                            manual.selectNearbyMac(mac)
                        } label: {
                            HStack(spacing: SettingsRowMetrics.iconSpacing) {
                                SettingsIcon(symbol: "laptopcomputer")
                                    .padding(.vertical, SettingsRowMetrics.iconLineInset)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: mac.displayName)
                                        .font(.allo(.body, .medium))
                                        .foregroundStyle(Color(.label))
                                        .lineLimit(1)
                                    Text(verbatim: mac.endpoint.displayHost)
                                        .font(.allo(.footnote))
                                        .foregroundStyle(Color(.secondaryLabel))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.alloRounded(.title3))
                                    .foregroundStyle(selected ? Tint.blue : Color(.tertiaryLabel))
                                    .accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                } header: {
                    Group { SettingsHeader("Nearby Macs") }.settingsHeader()
                }
            }

            if discovery.state == .permissionDenied || manual.isLocalNetworkDenied {
                Section {
                    MacAlertBanner(
                        tone: .amber,
                        symbol: "wifi.exclamationmark",
                        message: AppLocalization.text(LocalizedStringResource("Local Network access is off for Poki. Turn on Local Network in Settings to find and connect to your Mac.")),
                        showsSettingsAction: true,
                        onRetry: { discovery.restart() }
                    )
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("mac.manual.localNetworkDenied")
            }

            Section {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                let idleStroke = Color(.separator).opacity(colorScheme == .dark ? 0.30 : 0.42)
                HStack(spacing: 8) {
                    TextField(
                        "http://mac-studio.local:47210",
                        text: $manual.serverAddress
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                    .foregroundStyle(Color(.label))
                    .onChange(of: manual.serverAddress) { _, _ in manual.didEditAddress() }
                    .accessibilityIdentifier("mac.manual.address")

                    if !manual.serverAddress.isEmpty {
                        Button {
                            manual.serverAddress = ""
                            manual.selectedMacName = nil
                        } label: {
                            Image(systemName: MacSettingsSymbols.clearField)
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Close"))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color(.secondarySystemGroupedBackground), in: shape)
                .overlay(
                    shape.strokeBorder(
                        manual.isAddressError ? Tint.red.opacity(0.75) : idleStroke,
                        lineWidth: manual.isAddressError ? 1.5 : 1
                    )
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Group { SettingsHeader("Service Address") }.settingsHeader()
            }

            Section {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                let idleStroke = Color(.separator).opacity(colorScheme == .dark ? 0.30 : 0.42)
                HStack(spacing: 8) {
                    TextField(
                        "XXXX-XXXX-XXXX",
                        text: $manual.pairingCode
                    )
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .onChange(of: manual.pairingCode) { _, _ in manual.didEditCode() }
                    .accessibilityIdentifier("mac.manual.code")

                    if let badge = manual.codeFieldBadge {
                        Text(verbatim: badge)
                            .font(.allo(.caption, .semibold))
                            .foregroundStyle(Tint.redInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Tint.redSoft, in: .capsule)
                    }

                    if !manual.pairingCode.isEmpty {
                        Button {
                            manual.pairingCode = ""
                            manual.didEditCode()
                        } label: {
                            Image(systemName: MacSettingsSymbols.clearField)
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Close"))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color(.secondarySystemGroupedBackground), in: shape)
                .overlay(
                    shape.strokeBorder(
                        manual.isCodeError ? Tint.red.opacity(0.75) : idleStroke,
                        lineWidth: manual.isCodeError ? 1.5 : 1
                    )
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Group { SettingsHeader("One-Time Pairing Code") }.settingsHeader()
            }

            if let errorMessage = manual.errorMessage, !manual.isLocalNetworkDenied {
                Section {
                    MacAlertBanner(
                        tone: .red,
                        symbol: "exclamationmark.triangle.fill",
                        message: errorMessage,
                        showsSettingsAction: false,
                        onRetry: nil
                    )
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("mac.manual.error")
            }

            Section {
                VStack(spacing: 12) {
                    MacPrimaryButton(
                        title: "Connect",
                        symbol: nil,
                        busy: manual.isSubmitting,
                        disabled: manual.isSubmitting
                    ) {
                        Task {
                            if await manual.submit(using: model.voice) != nil {
                                dismiss()
                            }
                        }
                    }
                    .accessibilityIdentifier("mac.manual.connect")

                    MacSecondaryButton(
                        title: "Scan QR Code to Pair",
                        symbol: "qrcode.viewfinder",
                        disabled: manual.isSubmitting
                    ) {
                        scannerPresented = true
                    }
                    .accessibilityIdentifier("mac.manual.scan")
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .navigationTitle(AppLocalization.text("Pair Mac"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scannerPresented) {
            MacPairingScannerSheet { url in
                Task { await handleScannedURL(url) }
            }
        }
        .onAppear {
            if discoveryToken == nil {
                discoveryToken = discovery.beginSession()
            }
        }
        .onDisappear {
            if let token = discoveryToken {
                discovery.endSession(token)
                discoveryToken = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                discovery.retryIfPermissionDenied()
            }
        }
    }

    private func handleScannedURL(_ url: URL) async {
        guard case .valid(let link) = MacForwardPairingLink.parse(url) else { return }
        manual.serverAddress = link.baseURL.absoluteString
        manual.pairingCode = link.code
        manual.selectedMacName = link.macName
        if await manual.submit(using: model.voice) != nil {
            dismiss()
        }
    }
}

// MARK: - Reused QR Scanner Sheet for Mac Pairing

struct MacPairingScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onScanned: (URL) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if PairingScanner.available {
                    PairingScanner(accepts: MacForwardPairingLink.isValidPairingURL) { url in
                        onScanned(url)
                        dismiss()
                    }
                    .ignoresSafeArea()
                    .safeAreaInset(edge: .bottom) {
                        Text("Point the camera at the QR code shown by poki-cli pair create on your Mac.")
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                            .multilineTextAlignment(.center)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(.bar)
                    }
                } else {
                    ContentUnavailableView(
                        "Camera Scanner Unavailable",
                        systemImage: "qrcode.viewfinder",
                        description: Text("Use manual entry to enter your Mac address and pairing code.")
                    )
                }
            }
            .navigationTitle(AppLocalization.text("Scan Mac Pairing Code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Reusable Visual Pieces (Matched to PokiSettingsKit & Paper Spec)

private struct MacStepRow<Content: View>: View {
    let number: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: number)
                .font(.allo(.caption, .bold))
                .foregroundStyle(Tint.blueText)
                .frame(width: 22, height: 22)
                .background(Tint.blueSoft, in: .circle)
                .overlay(Circle().strokeBorder(Tint.blue.opacity(0.24), lineWidth: 1))
                .accessibilityHidden(true)
            content
        }
    }
}

private struct MacStatusPill: View {
    let title: LocalizedStringKey
    let dotColor: Color
    let textColor: Color
    let fillColor: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
                .accessibilityHidden(true)
            Text(title)
                .font(.allo(.caption, .semibold))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(fillColor, in: .capsule)
    }
}

private struct MacPrimaryButton: View {
    let title: LocalizedStringKey
    var symbol: String? = nil
    var busy = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .tint(Tint.onSolid)
                        .controlSize(.small)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.allo(.subheadline, .semibold))
                }
                Text(title)
                    .font(.allo(.subheadline, .semibold))
            }
            .foregroundStyle(Tint.onSolid)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Tint.solid, in: .capsule)
            .opacity(disabled ? 0.55 : 1)
            .contentShape(.capsule)
        }
        .buttonStyle(PressedDimStyle())
        .disabled(disabled)
    }
}

private struct MacSecondaryButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringKey
    var symbol: String? = nil
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.allo(.subheadline, .semibold))
                        .foregroundStyle(Tint.blueText)
                }
                Text(title)
                    .font(.allo(.subheadline, .semibold))
                    .foregroundStyle(Color(.label))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(.secondarySystemGroupedBackground), in: .capsule)
            .overlay(
                Capsule()
                    .strokeBorder(Color(.separator).opacity(colorScheme == .dark ? 0.30 : 0.55), lineWidth: 1)
            )
            .opacity(disabled ? 0.55 : 1)
            .contentShape(.capsule)
        }
        .buttonStyle(PressedDimStyle())
        .disabled(disabled)
    }
}

private struct MacDestructiveIcon: View {
    let symbol: String
    @ScaledMetric(relativeTo: .body) private var size = SettingsRowMetrics.iconSize
    @ScaledMetric(relativeTo: .body) private var glyph = SettingsRowMetrics.iconSize / 2

    var body: some View {
        let clamped = min(size, SettingsRowMetrics.maximumIconSize)
        Image(systemName: symbol)
            .font(.system(size: glyph * min(1, SettingsRowMetrics.maximumIconSize / size), weight: .semibold))
            .foregroundStyle(Tint.red)
            .frame(width: clamped, height: clamped)
            .background(Tint.redSoft, in: .circle)
            .padding(.vertical, SettingsRowMetrics.iconLineInset)
            .accessibilityHidden(true)
    }
}

private struct MacDestructiveCardButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.allo(.subheadline, .semibold))
                    .foregroundStyle(Tint.red)
                Text(title)
                    .font(.allo(.subheadline, .semibold))
                    .foregroundStyle(Tint.red)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(.secondarySystemGroupedBackground), in: .capsule)
            .overlay(
                Capsule()
                    .strokeBorder(Color(.separator).opacity(colorScheme == .dark ? 0.30 : 0.55), lineWidth: 1)
            )
            .contentShape(.capsule)
        }
        .buttonStyle(PressedDimStyle())
    }
}

private struct MacAlertBanner: View {
    enum Tone { case amber, red }

    let tone: Tone
    let symbol: String
    let message: String
    let showsSettingsAction: Bool
    let onRetry: (() -> Void)?

    private var fillColor: Color { tone == .amber ? Tint.amberSoft : Tint.redSoft }
    private var borderColor: Color { tone == .amber ? Tint.amberLine : Tint.red.opacity(0.35) }
    private var iconColor: Color { tone == .amber ? Tint.amberInk : Tint.red }
    private var textColor: Color { tone == .amber ? Tint.amberInk : Tint.redInk }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.allo(.body, .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 20, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: message)
                    .font(.allo(.footnote))
                    .foregroundStyle(textColor)
                    .fixedSize(horizontal: false, vertical: true)

                if showsSettingsAction || onRetry != nil {
                    HStack(spacing: 10) {
                        if showsSettingsAction {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .font(.allo(.footnote, .semibold))
                            .foregroundStyle(Tint.onSolid)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Tint.solid, in: .capsule)
                            .buttonStyle(PressedDimStyle())
                            .accessibilityIdentifier("mac.settings.openSystemSettings")
                        }
                        if let onRetry {
                            Button("Try Again", action: onRetry)
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(textColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Color(.secondarySystemGroupedBackground).opacity(0.72), in: .capsule)
                                .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
                                .buttonStyle(PressedDimStyle())
                                .accessibilityIdentifier("mac.settings.retryDiscovery")
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fillColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }
}
