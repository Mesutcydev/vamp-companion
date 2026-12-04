import AppKit
import SwiftUI

struct CompanionShell: View {
    @EnvironmentObject private var appState: AppState
    @Bindable var navigation: CompanionNavigation

    var body: some View {
        VStack(spacing: 0) {
            if appState.sessionStorageLocked {
                HStack(spacing: 12) {
                    Image(systemName: "lock.fill").foregroundStyle(CompanionBrand.accentInk)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Conversations are locked").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CompanionBrand.ink)
                        Text("iPhone can't start sessions until macOS allows the session key. Choose Always Allow when asked.")
                            .font(.system(size: 12)).foregroundStyle(CompanionBrand.secondary)
                    }
                    Spacer()
                    Button("Unlock") {
                        appState.sessionStorageLocked = !SessionCrypto.unlockInteractively()
                    }
                    .buttonStyle(CompanionArcadeButtonStyle(primary: true))
                    .accessibilityIdentifier("companion-unlock-sessions")
                }
                .padding(.horizontal, CompanionBrand.pageInset).padding(.vertical, 10)
                .background(CompanionBrand.surface)
                Rectangle().fill(CompanionBrand.stroke).frame(height: 1)
            }
            Group {
                switch navigation.destination {
                case .models:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            CompanionPageHeading(title: "Models",
                                                 subtitle: "Download a local model or connect a provider, then use it from Vamp Assistant on iPhone or iPad.")
                            ModelManagerView(embedded: true)
                        }
                        .frame(maxWidth: CompanionBrand.maxContentWidth, alignment: .leading)
                        .padding(CompanionBrand.pageInset)
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("companion-models")
                case .devices:
                    CompanionDevicesView()
                case .settings:
                    CompanionSettingsView(navigation: navigation)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(CompanionBrand.stroke.opacity(0.6)).frame(height: 0.5)
            CompanionRuntimeStatus(enginePhase: appState.enginePhase, isWorking: appState.sessions.isRunning)
        }
        .frame(minWidth: 600, minHeight: 520)
        .background(CompanionBrand.canvas)
        // One compact bar, as the iPhone app's: logo, the three places, and
        // whether your iPhone can reach this Mac.
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    CompanionBrandBadge(size: 26)
                    Text("VAMP").font(CompanionBrand.wordmark(22)).tracking(1.2)
                        .foregroundStyle(CompanionBrand.ink)
                }
                .padding(.leading, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Vamp Companion")
            }
            .companionBareToolbarItem()
            ToolbarItem(placement: .principal) {
                CompanionSegments(selection: $navigation.destination, segments: CompanionDestination.allCases.map {
                    CompanionSegment(title: $0.title, symbol: $0.symbol, value: $0, identifier: "companion-tab-\($0.rawValue)")
                }, inToolbar: true)
            }
            ToolbarItem(placement: .primaryAction) {
                CompanionStatusPill(
                    title: appState.remoteSessionRunning ? "iPhone access ready"
                        : appState.settings.remoteSessionEnabled ? "Connecting…" : "iPhone access off",
                    isReady: appState.remoteSessionRunning,
                    isConnecting: !appState.remoteSessionRunning && appState.settings.remoteSessionEnabled,
                    action: { navigation.destination = .devices })
            }
        }
        .task { appState.sessionStorageLocked = !SessionCrypto.isAvailable }
        .sheet(isPresented: $navigation.showsProviders) {
            CompanionProviderSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $navigation.showsDiagnostics) {
            CompanionDiagnosticsSheet()
                .environmentObject(appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openModelManager)) { _ in
            navigation.destination = .models
        }
        .onReceive(NotificationCenter.default.publisher(for: .openProviderSettings)) { _ in
            navigation.destination = .settings
            navigation.showsProviders = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openRemoteAccess)) { _ in
            navigation.destination = .devices
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAppSettings)) { _ in
            navigation.destination = .settings
        }
    }
}

/// The model and whether the assistant is working, with the live dot the
/// iPhone app uses for the same state.
private struct CompanionRuntimeStatus: View {
    let enginePhase: AppState.EnginePhase
    let isWorking: Bool

    var body: some View {
        HStack(spacing: 8) {
            switch enginePhase {
            case .idle:
                Image(systemName: "cpu").accessibilityHidden(true)
                Text("Choose a model to get started")
            case .loading(let name):
                ProgressView().controlSize(.mini)
                Text("Loading \(name)…")
            case .ready(let name):
                CompanionLivePulse(color: CompanionBrand.green, active: true, pulse: false)
                Text(name).lineLimit(1).foregroundStyle(CompanionBrand.ink)
                Text("Loaded").foregroundStyle(CompanionBrand.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text("Model needs attention").foregroundStyle(CompanionBrand.accentInk)
            }
            Spacer()
            if isWorking {
                CompanionLivePulse(color: CompanionBrand.accentInk, active: true, pulse: true, fast: true)
                Text("Assistant is working").foregroundStyle(CompanionBrand.accentInk)
            }
        }
        .font(.system(size: 12)).foregroundStyle(CompanionBrand.secondary)
        .padding(.horizontal, CompanionBrand.pageInset).frame(height: 34)
        .background(CompanionBrand.canvas)
        .accessibilityElement(children: .combine)
    }
}

enum CompanionPairingClient: String, CaseIterable, Identifiable {
    case assistant
    case control

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .assistant: "Vamp Assistant (TLS 1.3)"
        case .control: "Vamp Control (Compatible)"
        }
    }
}

struct CompanionDevicesView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var settings = SettingsStore.shared
    @State private var setupAllowLAN = true
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var confirmsRevocation = false
    @State private var pairsOverWiFi = false
    @State private var pairingClient: CompanionPairingClient = .assistant

    private var hasTailscale: Bool {
        appState.remoteNetworkKind == .tailscale
    }

    private var usesWiFi: Bool {
        (!hasTailscale || pairsOverWiFi) && appState.remoteLocalPairingURL != nil
    }

    private var usesTLS: Bool {
        pairingClient == .assistant && appState.remoteTLSPort != nil && appState.remoteTLSFingerprint != nil
    }

    private var displayedPairingURL: String? {
        switch (pairingClient, usesWiFi) {
        case (.assistant, true):
            return appState.remoteLocalTLSPairingURL ?? appState.remoteLocalPairingURL
        case (.assistant, false):
            return appState.remoteTLSPairingURL ?? appState.remotePairingURL
        case (.control, true):
            return appState.remoteLocalLegacyPairingURL ?? appState.remoteLocalPairingURL
        case (.control, false):
            return appState.remoteLegacyPairingURL ?? appState.remotePairingURL
        }
    }

    private var displayedAddress: String? {
        if usesTLS, let url = displayedPairingURL,
           var comps = URLComponents(string: url) {
            comps.query = nil
            comps.path = ""
            return comps.url?.absoluteString
        }
        return usesWiFi ? appState.remoteLocalSessionURL : appState.remoteSessionURL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                CompanionPageHeading(
                    title: "Devices",
                    subtitle: "Pair with Vamp Assistant or Vamp Control on your iPhone or iPad.")
                if !settings.remoteSessionEnabled {
                    CompanionAccessSetup(allowLAN: $setupAllowLAN) {
                        settings.remoteSessionAllowLAN = setupAllowLAN
                        settings.remoteAccessConsentCompleted = true
                        settings.remoteSessionEnabled = true
                    }
                } else {
                    SettingsCard(title: "Connection", icon: "wifi") {
                        SettingToggle(label: "iPhone access", isOn: $settings.remoteSessionEnabled)
                        SettingToggle(label: "Allow trusted local Wi-Fi", isOn: $settings.remoteSessionAllowLAN)
                    }
                    if appState.remoteSessionRunning {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                CompanionSegments(selection: $pairingClient, segments: [
                                    CompanionSegment(title: "Vamp Assistant (TLS 1.3)", symbol: "lock.shield", value: .assistant, identifier: "companion-pairing-assistant"),
                                    CompanionSegment(title: "Vamp Control", symbol: "display", value: .control, identifier: "companion-pairing-control"),
                                ])
                                Spacer(minLength: 0)
                                if hasTailscale, appState.remoteLocalPairingURL != nil {
                                    CompanionSegments(selection: $pairsOverWiFi, segments: [
                                        CompanionSegment(title: "Tailscale", symbol: "network", value: false, identifier: "companion-route-tailscale"),
                                        CompanionSegment(title: "Local Wi-Fi", symbol: "wifi", value: true, identifier: "companion-route-wifi"),
                                    ])
                                }
                            }
                            .onChange(of: pairingClient) { _, _ in copied = false }
                            .onChange(of: pairsOverWiFi) { _, _ in copied = false }

                            Text(pairingGuidanceText)
                                .font(.system(size: 13))
                                .foregroundStyle(CompanionBrand.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        CompanionPairingCard(
                            url: displayedPairingURL,
                            code: appState.remotePairingCode,
                            address: displayedAddress,
                            expires: appState.remotePairingExpiresAt,
                            networkKind: usesWiFi ? .localNetwork : appState.remoteNetworkKind,
                            isTLSPinned: usesTLS,
                            isBonjourActive: appState.remoteBonjourActive && pairingClient == .assistant,
                            fingerprintPrefix: usesTLS ? appState.remoteTLSFingerprint.map { String($0.prefix(12)) } : nil)

                        HStack(spacing: 10) {
                            Button {
                                guard let url = displayedPairingURL else { return }
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url, forType: .string)
                                copied = true
                                copyResetTask?.cancel()
                                copyResetTask = Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    if !Task.isCancelled { copied = false }
                                }
                            } label: {
                                Label(copied ? "Copied" : "Copy pairing link", systemImage: copied ? "checkmark" : "link")
                            }
                            .buttonStyle(CompanionArcadeButtonStyle())
                            .disabled(displayedPairingURL == nil)

                            Button {
                                copied = false
                                appState.rotateRemotePairingCode()
                            } label: {
                                Label("New code", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(CompanionArcadeButtonStyle())

                            Spacer()

                            Button { confirmsRevocation = true } label: {
                                Label("Revoke connections…", systemImage: "xmark.shield")
                            }
                            .buttonStyle(CompanionArcadeButtonStyle(destructive: true))
                            .disabled(appState.remotePairedClientCount == 0)
                        }

                        HStack(spacing: 14) {
                            Label(
                                appState.remotePairedClientCount == 1
                                    ? "1 paired device"
                                    : "\(appState.remotePairedClientCount) paired devices",
                                systemImage: "checkmark.shield")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(CompanionBrand.secondary)
                            if appState.remoteBonjourActive {
                                Label("Discoverable via Bonjour on Wi-Fi", systemImage: "bonjour")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(CompanionBrand.green)
                            }
                        }
                    } else if let error = appState.remoteSessionError {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(CompanionBrand.amber)
                            Text(error)
                                .font(.system(size: 13))
                                .foregroundStyle(CompanionBrand.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Retry") { appState.retryRemoteSessionHost() }
                                .buttonStyle(CompanionArcadeButtonStyle(primary: true))
                        }
                        .padding(16)
                        .companionCard()
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Starting iPhone access…")
                                .font(.system(size: 13))
                                .foregroundStyle(CompanionBrand.secondary)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .companionCard()
                    }
                }

                if !CompanionDistribution.isAppStore {
                    CompanionControlReadinessCard()
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield").foregroundStyle(CompanionBrand.accentInk)
                    Text(CompanionDistribution.isAppStore
                         ? "Your assistant keeps running when this window is closed. Choose clipboard and file sharing access in Settings."
                         : "Your assistant keeps running when this window is closed. Both Vamp Assistant iOS (TLS 1.3 + Bonjour) and Vamp Control iOS can connect simultaneously.")
                        .font(.system(size: 13)).foregroundStyle(CompanionBrand.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(16).companionCard()
            }
            .frame(maxWidth: CompanionBrand.maxContentWidth, alignment: .leading)
            .padding(CompanionBrand.pageInset)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("companion-devices")
        .onAppear {
            if settings.remoteAccessConsentCompleted { setupAllowLAN = settings.remoteSessionAllowLAN }
            pairsOverWiFi = !hasTailscale
            appState.refreshRemoteSessionStatus()
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .task(id: appState.remotePairingExpiresAt) {
            guard let expires = appState.remotePairingExpiresAt else { return }
            let remaining = expires.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining + 0.25))
            }
            guard !Task.isCancelled else { return }
            appState.refreshRemoteSessionStatus()
        }
        .confirmationDialog("Revoke all paired devices?", isPresented: $confirmsRevocation) {
            Button("Revoke all devices", role: .destructive) { appState.revokeRemoteClients() }
        } message: {
            Text("Devices will need to scan a new pairing code. This affects only Vamp Companion.")
        }
    }

    private var pairingGuidanceText: String {
        switch pairingClient {
        case .assistant:
            if usesWiFi {
                return usesTLS
                    ? "QR-pinned TLS 1.3 over trusted local Wi-Fi. Vamp Assistant iOS also discovers this Mac automatically via Bonjour."
                    : "Keep both devices on the same trusted Wi-Fi network."
            }
            return usesTLS
                ? "QR-pinned TLS 1.3 over your private Tailscale network for Vamp Assistant on iPhone and iPad."
                : "Connect both devices to the same private Tailscale network."
        case .control:
            return usesWiFi
                ? "Compatible HTTP pairing on trusted local Wi-Fi for Vamp Control iOS and Vamp Stream."
                : "Compatible pairing over encrypted Tailscale WireGuard for Vamp Control iOS and Vamp Stream."
        }
    }
}

private struct CompanionControlReadinessCard: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var settings = SettingsStore.shared
    @State private var accessibilityGranted = false
    @State private var screenRecordingGranted = false
    @State private var requestedScreenRecording = false

    private var isReady: Bool {
        settings.remoteMacControlEnabled && accessibilityGranted && screenRecordingGranted
    }

    var body: some View {
        SettingsCard(title: "Vamp Control readiness", icon: isReady ? "checkmark.circle" : "display") {
            SettingToggle(label: "Mac control from iPhone", isOn: $settings.remoteMacControlEnabled)
                .onChange(of: settings.remoteMacControlEnabled) { _, value in
                    if !value { appState.remoteSessionHost.disableMacControl() }
                }
            if settings.remoteMacControlEnabled {
                HStack {
                    Label("Accessibility", systemImage: accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(accessibilityGranted ? CompanionBrand.green : CompanionBrand.amber)
                    Spacer()
                    if accessibilityGranted {
                        Text("Granted").font(.system(size: 12, weight: .medium)).foregroundStyle(CompanionBrand.secondary)
                    } else {
                        Button("Grant…") { ComputerPermission.requestAccessibility() }
                            .buttonStyle(CompanionArcadeButtonStyle())
                    }
                }
                .font(.system(size: 13))

                HStack {
                    Label("Screen Recording", systemImage: screenRecordingGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(screenRecordingGranted ? CompanionBrand.green : CompanionBrand.amber)
                    Spacer()
                    if screenRecordingGranted {
                        Text("Granted").font(.system(size: 12, weight: .medium)).foregroundStyle(CompanionBrand.secondary)
                    } else if requestedScreenRecording {
                        Button("Relaunch Companion") { CompanionRelauncher.relaunch() }
                            .buttonStyle(CompanionArcadeButtonStyle(primary: true))
                    } else {
                        Button("Grant…") {
                            ComputerPermission.requestScreenRecording()
                            requestedScreenRecording = true
                        }
                        .buttonStyle(CompanionArcadeButtonStyle())
                    }
                }
                .font(.system(size: 13))

                SettingToggle(label: "Remote unlock (Tailscale or TLS 1.3)", isOn: $settings.remoteMacUnlockEnabled)
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        accessibilityGranted = ComputerPermission.accessibilityGranted
        screenRecordingGranted = ComputerPermission.screenRecordingGranted
    }
}

enum CompanionRelauncher {
    @MainActor static func relaunch() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

private struct CompanionAccessSetup: View {
    @Binding var allowLAN: Bool
    let enable: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("Allow trusted local Wi-Fi", isOn: $allowLAN)
            Text(allowLAN
                 ? "Use a private Wi-Fi network you trust. Vamp Assistant uses QR-pinned TLS 1.3 and Bonjour; Vamp Control connects directly."
                 : "Tailscale must be connected on both devices. A one-time pairing code is still required.")
                .font(.system(size: 14)).foregroundStyle(CompanionBrand.secondary)
            Button("Enable iPhone access", systemImage: "qrcode", action: enable)
                .buttonStyle(CompanionArcadeButtonStyle(primary: true))
                .accessibilityIdentifier("companion-enable-access")
        }
        .padding(20)
        .companionCard()
    }
}

private struct CompanionPairingCard: View {
    let url: String?
    let code: String
    let address: String?
    let expires: Date?
    let networkKind: RemoteNetworkKind?
    let isTLSPinned: Bool
    let isBonjourActive: Bool
    let fingerprintPrefix: String?

    private var formattedCode: String {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return code }
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            if let url {
                RemoteQRCodeView(value: url)
                    .frame(width: 164, height: 164)
                    .accessibilityLabel("Vamp Companion remote pairing QR code")
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label(networkKind == .tailscale ? "Tailscale" : "Local Wi-Fi",
                          systemImage: networkKind == .tailscale ? "network" : "wifi")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CompanionBrand.secondary)
                    Label(isTLSPinned ? "TLS 1.3 · Pinned"
                          : (networkKind == .tailscale ? "WireGuard" : "HTTP · LAN"),
                          systemImage: isTLSPinned || networkKind == .tailscale ? "lock.fill" : "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isTLSPinned || networkKind == .tailscale ? CompanionBrand.green : CompanionBrand.amber)
                    if isBonjourActive {
                        Label("Bonjour", systemImage: "bonjour")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CompanionBrand.secondary)
                    }
                }
                Text("Pairing code").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CompanionBrand.secondary)
                Text(formattedCode)
                    .font(.system(size: 34, weight: .medium, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(CompanionBrand.ink)
                    .textSelection(.enabled)
                if let expires {
                    Text("Rotates automatically at \(expires.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 12))
                        .foregroundStyle(CompanionBrand.tertiary)
                }
                if let address {
                    Text(address).font(.caption.monospaced())
                        .foregroundStyle(CompanionBrand.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let fingerprintPrefix {
                    Text("Cert SHA-256: \(fingerprintPrefix)…")
                        .font(.caption2.monospaced())
                        .foregroundStyle(CompanionBrand.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .companionCard()
    }
}

struct CompanionDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CompanionBrandBadge(size: 28)
                Text("Diagnostics").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(18)
            Divider()
            DiagnosticsPanelView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 520)
        .background(CompanionBrand.canvas)
    }
}
