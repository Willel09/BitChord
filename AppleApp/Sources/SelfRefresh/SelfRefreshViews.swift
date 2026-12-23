#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Root hook

/// Attached once to the app's root view: bootstraps the self-refresh, checks
/// on every return to the foreground, shows the first-launch onboarding and
/// the refresh alerts. Does nothing on a normally signed install.
struct SelfRefreshHost: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var manager = SelfRefreshManager.shared

    private struct OverlayNeed: Equatable { var alert: Bool; var progress: Bool }
    private var overlayNeeded: OverlayNeed {
        OverlayNeed(alert: manager.prompt != nil, progress: manager.phase.isRunning)
    }

    func body(content: Content) -> some View {
        if manager.isSelfSigned {
            content
                .task { manager.bootstrap() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { manager.sceneBecameActive() }
                    else { manager.suspendTunnelPolling() }
                }
                .background(SelfRefreshOverlayInstaller())
                .onChange(of: overlayNeeded, initial: true) { _, needed in
                    SelfRefreshOverlay.shared.setNeeded(alert: needed.alert, progress: needed.progress)
                }
                .sheet(isPresented: $manager.showOnboarding) {
                    NavigationStack { SelfSignOnboardingView() }
                        .interactiveDismissDisabled()
                }
        } else {
            content
        }
    }
}

// MARK: - Overlay window

/// The self-refresh alerts and progress live in their own window above the
/// app's, so a prompt can never be stuck behind the full-screen player, a
/// sheet or another alert (it used to be presented from the root view and
/// silently failed whenever anything covered it). The window is shown only
/// while a prompt is up or a refresh/update runs, and lets touches through
/// everywhere except the alert itself.
@MainActor
final class SelfRefreshOverlay {
    static let shared = SelfRefreshOverlay()
    @Observable final class State { var ready = false }
    let state = State()
    private var window: PassthroughWindow?
    private weak var previousKey: UIWindow?
    private var needed = false

    func attach(to scene: UIWindowScene) {
        guard window?.windowScene !== scene else { return }
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        let host = OverlayHostingController(rootView: SelfRefreshOverlayView(state: state))
        host.underlying = { [weak self, weak scene] in self?.previousKey?.rootViewController ?? scene?.windows.first { $0 !== self?.window }?.rootViewController }
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = true
        self.window = window
        if needed { reveal(makeKey: false) }
    }

    /// `alert`: a prompt is up (the window must be key for its text
    /// fields). `progress`: only the banner, so the app keeps the keyboard.
    func setNeeded(alert: Bool, progress: Bool) {
        needed = alert || progress
        if needed { reveal(makeKey: alert) } else { conceal() }
    }

    private func reveal(makeKey: Bool) {
        guard let window else { return }
        if window.isHidden {
            previousKey = window.windowScene?.keyWindow
            window.isHidden = false
        }
        if makeKey, !window.isKeyWindow { window.makeKey() }
        // Present only once the window is on screen.
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.needed else { return }
            self.state.ready = true
        }
    }

    private func conceal() {
        guard let window, !window.isHidden else { return }
        state.ready = false
        // Let the alert finish dismissing before the window goes away.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !self.needed, let window = self.window, !window.isHidden else { return }
            window.isHidden = true
            if window.isKeyWindow || self.previousKey?.isKeyWindow == false { self.previousKey?.makeKey() }
        }
    }
}

/// Leaves status bar style and rotation to the app's own window.
private final class OverlayHostingController<Content: View>: UIHostingController<Content> {
    var underlying: () -> UIViewController? = { nil }
    override var childForStatusBarStyle: UIViewController? { underlying() }
    override var childForStatusBarHidden: UIViewController? { underlying() }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        underlying()?.supportedInterfaceOrientations ?? super.supportedInterfaceOrientations
    }
}

final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === rootViewController?.view ? nil : hit
    }
}

/// Finds the scene of the view it sits in and attaches the overlay to it.
private struct SelfRefreshOverlayInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> SceneProbe { SceneProbe() }
    func updateUIView(_ uiView: SceneProbe, context: Context) {}

    final class SceneProbe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            if let scene = window?.windowScene { SelfRefreshOverlay.shared.attach(to: scene) }
        }
    }
}

private struct SelfRefreshOverlayView: View {
    let state: SelfRefreshOverlay.State
    @State private var manager = SelfRefreshManager.shared

    var body: some View {
        Color.clear
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                if state.ready, case .refreshing(let fraction, let message) = manager.phase {
                    progressBanner(fraction: fraction, message: message)
                } else if state.ready, manager.phase == .checkingTunnel {
                    progressBanner(fraction: nil, message: String(localized: "Checking the tunnel…"))
                }
            }
            .modifier(SelfRefreshAlerts(enabled: state.ready))
    }

    private func progressBanner(fraction: Double?, message: String) -> some View {
        HStack(spacing: 10) {
            if let fraction {
                ProgressView(value: fraction).frame(width: 60)
            } else {
                ProgressView()
            }
            Text(message)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 6)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The refresh's alerts, presented from the overlay window.
struct SelfRefreshAlerts: ViewModifier {
    var enabled: Bool
    @State private var manager = SelfRefreshManager.shared
    @State private var appleIDField = ""
    @State private var passwordField = ""

    private var isPresented: Binding<Bool> {
        Binding(
            get: { enabled && manager.prompt != nil },
            // Every button clears or replaces the prompt itself. Clearing
            // here as well could wipe a prompt a button had just set.
            set: { _ in }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: isPresented, presenting: manager.prompt) { prompt in
                actions(for: prompt)
            } message: { prompt in
                Text(message(for: prompt))
            }
            .onChange(of: manager.prompt) { _, prompt in
                if case .password = prompt {
                    appleIDField = SelfSignStore.loadCredentials()?.appleID ?? manager.appleID ?? ""
                    passwordField = ""
                }
            }
    }

    private var title: String {
        switch manager.prompt {
        case .confirmInstall, .expiringSoon: return String(localized: "Refresh BitChord’s signature?")
        case .twoFactor: return String(localized: "Verification code")
        case .password: return String(localized: "Apple ID")
        case .failure: return String(localized: "Couldn’t refresh")
        case .signedUntil: return String(localized: "BitChord is signed")
        case .confirmUpdate(let offer): return String(localized: "Update to BitChord \(offer.label)?")
        case .updated(let version, _): return String(localized: "Updated to BitChord \(version)")
        case nil: return ""
        }
    }

    private func message(for prompt: SelfRefreshManager.Prompt) -> String {
        switch prompt {
        case .confirmInstall:
            return String(localized: "BitChord will close once while it installs the new signature. Open it again afterwards.")
        case .expiringSoon:
            let date = manager.expiry.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            return String(localized: "The signature runs out on \(date). BitChord will close once while it re-signs itself. Open it again afterwards.")
        case .twoFactor:
            return String(localized: "Enter the 6-digit code Apple sent to your trusted device.")
        case .password(let reason):
            let lead = reason?.message ?? String(localized: "BitChord signs itself with your Apple ID. It’s stored only in this iPhone’s Keychain.")
            return lead
        case .failure(let failure):
            return failure.message
        case .signedUntil(let date):
            return String(localized: "Signed until \(date.formatted(date: .long, time: .shortened)).")
        case .confirmUpdate:
            return String(localized: "BitChord downloads the update from GitHub, signs it with your Apple ID and installs it over this copy, keeping your data. It closes once; open it again afterwards.")
        case .updated(_, let until):
            guard let until else { return String(localized: "The update is installed.") }
            return String(localized: "The update is installed. Signed until \(until.formatted(date: .long, time: .shortened)).")
        }
    }

    @ViewBuilder
    private func actions(for prompt: SelfRefreshManager.Prompt) -> some View {
        switch prompt {
        case .confirmInstall, .expiringSoon:
            Button(String(localized: "Refresh now")) {
                let due = manager.prompt == .expiringSoon
                manager.prompt = nil
                if due { manager.refreshDue() } else { manager.refreshNow(confirmed: true) }
            }
            Button(String(localized: "Later"), role: .cancel) { manager.dismissPrompt() }
        case .confirmUpdate(let offer):
            Button(String(localized: "Update")) {
                manager.prompt = nil
                manager.updateNow(offer, confirmed: true)
            }
            Button(String(localized: "Later"), role: .cancel) { manager.dismissPrompt() }
        case .twoFactor:
            TextField(String(localized: "Code"), text: $manager.twoFactorCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            Button(String(localized: "Continue")) { manager.submitTwoFactor() }
            Button(String(localized: "Cancel"), role: .cancel) { manager.cancelTwoFactor() }
        case .password(let reason):
            TextField(String(localized: "Apple ID"), text: $appleIDField)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(String(localized: "Password"), text: $passwordField)
                .textContentType(.password)
            Button(String(localized: "Save")) {
                manager.saveCredentials(appleID: appleIDField, password: passwordField, retry: reason == .wrongPassword)
            }
            Button(String(localized: "Cancel"), role: .cancel) { manager.dismissPrompt() }
        case .failure(let failure):
            if failure.isTunnel {
                Button(String(localized: "Try again")) {
                    manager.prompt = nil
                    manager.retryPending()
                }
            }
            Button(String(localized: "OK"), role: .cancel) { manager.dismissPrompt() }
        case .signedUntil, .updated:
            Button(String(localized: "OK"), role: .cancel) { manager.prompt = nil }
        }
    }
}

// MARK: - Settings page

/// Settings › About & Updates › Self-signing.
struct SelfSignSettingsView: View {
    @State private var manager = SelfRefreshManager.shared
    @State private var showSetup = false

    var body: some View {
        Form {
            Section {
                SelfSignStatusCard()
                    .listRowBackground(DS.Palette.surface)
                Button {
                    manager.refreshNow()
                } label: {
                    HStack {
                        Spacer()
                        if manager.phase.isRunning {
                            ProgressView().tint(DS.Palette.onAccent)
                        }
                        Text("Refresh now")
                            .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                        Spacer()
                    }
                    .foregroundStyle(DS.Palette.onAccent)
                    .frame(minHeight: 48)
                    .background(Capsule().fill(DS.Palette.accent))
                    .contentShape(Capsule())
                }
                .buttonStyle(DSPressScale())
                .disabled(manager.phase.isRunning || !manager.isAvailable)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint(Text("BitChord closes once while it installs the new signature."))
            } footer: {
                Text("BitChord re-signs itself when fewer than 3 days are left, preferably while charging. It closes once during the install — open it again afterwards.")
            }

            SelfUpdateSection(header: sectionHeader(Text("Updates")))

            Section {
                TunnelStatusRow()
                Picker(selection: $manager.tunnel) {
                    Text("WireGuard").tag(SelfSignStore.Tunnel.wireGuard)
                    Text("LocalDevVPN").tag(SelfSignStore.Tunnel.localDevVPN)
                } label: {
                    Label("Tunnel app", systemImage: "network")
                }
                if manager.tunnel == .wireGuard {
                    WireGuardShareButton()
                }
                Button {
                    showSetup = true
                } label: {
                    Label("Phone setup steps", systemImage: "list.number")
                }
            } header: {
                sectionHeader(Text("Tunnel"))
            }

            Section {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple ID")
                            Text(manager.maskedAppleID ?? String(localized: "Not signed in"))
                                .font(.subheadline)
                                .foregroundStyle(DS.Palette.textSubdued)
                        }
                    } icon: {
                        Image(systemName: "person.crop.circle")
                    }
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                Button(manager.appleID == nil ? String(localized: "Sign in") : String(localized: "Change")) {
                    manager.changeAppleID()
                }
                if manager.appleID != nil {
                    Button(String(localized: "Sign out"), role: .destructive) { manager.signOut() }
                }
            } header: {
                sectionHeader(Text("Account"))
            } footer: {
                Text("Your Apple ID and password are kept in this iPhone’s Keychain and sent only to Apple.")
            }

            if let record = manager.lastRecord {
                Section {
                    LastRefreshRow(record: record)
                } header: {
                    sectionHeader(Text("Last refresh"))
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(DS.Palette.base)
        .tint(DS.Palette.accent)
        .navigationTitle(Text("Self-signing"))
        .onAppear { manager.startTunnelPolling() }
        .onDisappear { manager.stopTunnelPolling() }
        .sheet(isPresented: $showSetup) {
            NavigationStack { SelfSignOnboardingView(isRevisit: true) }
        }
    }

    private func sectionHeader(_ title: Text) -> some View {
        title
            .scaledFont(size: 15, weight: .bold, relativeTo: .subheadline)
            .foregroundStyle(DS.Palette.textPrimary)
            .textCase(nil)
    }
}

/// "Signed until …" with days left and the live refresh progress.
struct SelfSignStatusCard: View {
    @State private var manager = SelfRefreshManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signed until")
                .font(DS.Typeface.micro)
                .textCase(.uppercase)
                .foregroundStyle(DS.Palette.textSubdued)
            Text(expiryText)
                .scaledFont(size: 24, weight: .bold, relativeTo: .title2)
                .foregroundStyle(DS.Palette.textPrimary)
            Text(remainingText)
                .scaledFont(size: 13, relativeTo: .footnote)
                .foregroundStyle(manager.needsRefresh ? DS.Palette.danger : DS.Palette.textSubdued)
            switch manager.phase {
            case .checkingTunnel:
                ProgressView(String(localized: "Checking the tunnel…"))
                    .tint(DS.Palette.accent)
            case let .refreshing(fraction, message):
                ProgressView(value: fraction) {
                    Text(message).scaledFont(size: 13, relativeTo: .footnote)
                }
                .tint(DS.Palette.accent)
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var expiryText: String {
        manager.expiry?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown")
    }

    private var remainingText: String {
        guard let remaining = manager.timeRemaining else {
            return String(localized: "No provisioning profile found in this build.")
        }
        if remaining <= 0 { return String(localized: "Expired — refresh to open BitChord again after a restart.") }
        let days = Int(remaining / 86_400)
        if days >= 1 { return String(localized: "\(days) days left") }
        let hours = max(1, Int(remaining / 3_600))
        return String(localized: "\(hours) hours left")
    }
}

private struct LastRefreshRow: View {
    let record: SelfSignStore.RefreshRecord

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.succeeded ? String(localized: "Succeeded") : String(localized: "Failed"))
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.textSubdued)
                if let message = record.message, !record.succeeded {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.textSubdued)
                }
            }
        } icon: {
            Image(systemName: record.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(record.succeeded ? DS.Palette.accent : DS.Palette.danger)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Updates

/// Self-signing › Updates: "Update to X.Y.Z", auto-update, check now.
struct SelfUpdateSection<Header: View>: View {
    let header: Header
    @State private var manager = SelfRefreshManager.shared
    @State private var checker = UpdateChecker.shared

    var body: some View {
        Section {
            if let offer = manager.updateOffer {
                SelfUpdateButton(offer: offer)
            } else {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("BitChord \(checker.currentIdentity.version)")
                            Text(checker.checking ? String(localized: "Checking for updates…") : String(localized: "No update waiting"))
                                .font(.subheadline)
                                .foregroundStyle(DS.Palette.textSubdued)
                        }
                    } icon: {
                        Image(systemName: "checkmark.seal")
                    }
                    Spacer()
                    if checker.checking { ProgressView() }
                }
                .accessibilityElement(children: .combine)
                Button(String(localized: "Check for updates")) {
                    Task { await checker.check() }
                }
                .disabled(checker.checking)
            }
            Toggle(isOn: $manager.autoUpdate) {
                Label("Update automatically", systemImage: "arrow.down.circle")
            }
        } header: {
            header
        } footer: {
            Text("New versions come from BitChord’s GitHub releases and are checked against their SHA-256 before installing. Automatic updates install at the same times as the signature refresh: while charging and not while music plays. BitChord closes once.")
        }
    }
}

/// Prominent "Update to X.Y.Z" with the live download/install progress.
struct SelfUpdateButton: View {
    let offer: SelfUpdateOffer
    @State private var manager = SelfRefreshManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                manager.updateNow(offer)
            } label: {
                HStack {
                    Spacer()
                    if manager.phase.isRunning { ProgressView().tint(DS.Palette.onAccent) }
                    Text("Update to \(offer.label)")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                    Spacer()
                }
                .foregroundStyle(DS.Palette.onAccent)
                .frame(minHeight: 48)
                .background(Capsule().fill(DS.Palette.accent))
                .contentShape(Capsule())
            }
            .buttonStyle(DSPressScale())
            .disabled(manager.phase.isRunning || !manager.isAvailable)
            .accessibilityHint(Text("Downloads the update and installs it. BitChord closes once."))
            if !manager.isAvailable {
                Text("This copy can’t update itself. Install the update with BitChord iPhone Setup on your Mac.")
                    .scaledFont(size: 13, relativeTo: .footnote)
                    .foregroundStyle(DS.Palette.textSubdued)
            }
            if case let .refreshing(fraction, message) = manager.phase {
                ProgressView(value: fraction) {
                    Text(message).scaledFont(size: 13, relativeTo: .footnote)
                }
                .tint(DS.Palette.accent)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Tunnel pieces

/// Live dot: green reachable, red not, grey while checking.
struct TunnelStatusRow: View {
    @State private var manager = SelfRefreshManager.shared

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .overlay {
                    if manager.tunnelState == .reachable {
                        Circle().stroke(color.opacity(0.4), lineWidth: 4)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.textSubdued)
                if manager.tunnelState == .unreachable, let technical = manager.tunnelDetail, !technical.isEmpty {
                    // The core's own words (also in the diagnostic log as "selfsign:").
                    Text(technical)
                        .font(.caption2.monospaced())
                        .foregroundStyle(DS.Palette.textMuted)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if manager.tunnelState == .checking { ProgressView() }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Tunnel status: \(title)"))
    }

    private var color: Color {
        switch manager.tunnelState {
        case .reachable: return DS.Palette.accent
        case .unreachable: return DS.Palette.danger
        case .checking, .unknown: return DS.Palette.textMuted
        }
    }

    private var title: String {
        switch manager.tunnelState {
        case .reachable: return String(localized: "Connected")
        case .unreachable: return String(localized: "Not connected")
        case .checking: return String(localized: "Checking…")
        case .unknown: return String(localized: "Not checked yet")
        }
    }

    private var detail: String {
        switch manager.tunnelState {
        case .reachable: return String(localized: "BitChord can reach this iPhone at 10.7.0.1.")
        case .unreachable:
            if let problem = manager.tunnelProblem {
                // Stage + advice, so a screenshot says where it fails.
                return String(localized: "Stage: \(problem.stage). \(problem.title)")
            }
            if !manager.engine.isAvailable { return String(localized: "Self-refresh isn’t included in this build.") }
            if !SelfSignStore.hasPairingFile { return String(localized: "Pairing file missing — run BitChord iPhone Setup on your Mac.") }
            return manager.tunnel == .wireGuard
                ? String(localized: "Switch on the BitChord tunnel in WireGuard.")
                : String(localized: "Switch on LocalDevVPN.")
        case .checking, .unknown: return String(localized: "Looking for 10.7.0.1 through the tunnel.")
        }
    }
}

/// Writes BitChord.conf and offers it to the share sheet; the user picks WireGuard.
struct WireGuardShareButton: View {
    @State private var manager = SelfRefreshManager.shared
    @State private var shareItem: WireGuardShareItem?
    @State private var preparing = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                prepare()
            } label: {
                HStack(spacing: 8) {
                    Label("Add BitChord to WireGuard", systemImage: "plus.circle.fill")
                    if preparing { ProgressView() }
                }
            }
            .disabled(preparing)
            .accessibilityHint(Text("Opens the share sheet. Choose WireGuard to import the tunnel."))
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .frame(minHeight: 44)
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
                .presentationDetents([.medium, .large])
        }
    }

    /// Builds the profile when tapped (never on the main actor), then shares it.
    private func prepare() {
        preparing = true
        failure = nil
        let engine = manager.engine
        Task {
            let result: Result<URL, Error> = await Task.detached {
                let keys = engine.wireGuardKeys() ?? FallbackTunnelKeys.load()
                return Result { try WireGuardProfile.writeConfigFileThrowing(keys) }
            }.value
            preparing = false
            switch result {
            case .success(let url): shareItem = WireGuardShareItem(url: url)
            case .failure(let error):
                failure = String(localized: "Couldn’t create the tunnel profile (\(error.localizedDescription)).")
            }
        }
    }
}

struct WireGuardShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// UIActivityViewController wrapper: ShareLink can't be presented from a
/// task-built item, and WireGuard imports `.conf` files from the share sheet.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Onboarding

/// First self-signed launch: kernl's phone steps.
struct SelfSignOnboardingView: View {
    var isRevisit = false
    @State private var manager = SelfRefreshManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let wireGuardAppStore = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keep BitChord signed")
                        .font(DS.Typeface.hero)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text("Free Apple IDs sign apps for 7 days. BitChord re-signs itself through a local tunnel, so you never need the Mac again.")
                        .scaledFont(size: 15, relativeTo: .body)
                        .foregroundStyle(DS.Palette.textSubdued)
                }

                OnboardingStep(
                    number: 1, done: true,
                    title: String(localized: "Trust the developer"),
                    detail: String(localized: "Settings › General › VPN & Device Management. Already done — BitChord is running.")
                )
                OnboardingStep(
                    number: 2, done: true,
                    title: String(localized: "Developer Mode"),
                    detail: String(localized: "Settings › Privacy & Security › Developer Mode. Already on — iOS needs it to open BitChord.")
                )
                OnboardingStep(
                    number: 3, done: manager.tunnelState == .reachable,
                    title: String(localized: "Add the tunnel"),
                    detail: manager.tunnel == .wireGuard
                        ? String(localized: "Tap Add BitChord to WireGuard and choose WireGuard in the share sheet, then allow the VPN configuration.")
                        : String(localized: "Open LocalDevVPN and switch it on. It reaches this iPhone without a WireGuard profile.")
                ) {
                    VStack(alignment: .leading, spacing: 4) {
                        if manager.tunnel == .wireGuard {
                            WireGuardShareButton()
                            Button {
                                openURL(Self.wireGuardAppStore)
                            } label: {
                                Label("Get WireGuard", systemImage: "arrow.down.app")
                            }
                            .frame(minHeight: 44)
                            Button {
                                manager.tunnel = .localDevVPN
                            } label: {
                                Label("I use LocalDevVPN", systemImage: "arrow.triangle.swap")
                            }
                            .frame(minHeight: 44)
                        } else {
                            Button {
                                manager.tunnel = .wireGuard
                            } label: {
                                Label("Use WireGuard instead", systemImage: "arrow.triangle.swap")
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    .tint(DS.Palette.accent)
                }
                OnboardingStep(
                    number: 4, done: manager.tunnelState == .reachable,
                    title: String(localized: "Switch the tunnel on"),
                    detail: String(localized: "Leave it on (WireGuard can connect on demand). BitChord checks the connection live.")
                ) {
                    TunnelStatusRow()
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: DS.Metrics.cardRadius).fill(DS.Palette.elevated))
                }

                VStack(alignment: .leading, spacing: 12) {
                    SelfSignStatusCard()
                    HStack {
                        Text(manager.maskedAppleID.map { String(localized: "Apple ID: \($0)") } ?? String(localized: "No Apple ID saved"))
                            .scaledFont(size: 13, relativeTo: .footnote)
                            .foregroundStyle(DS.Palette.textSubdued)
                        Spacer()
                        Button(manager.appleID == nil ? String(localized: "Sign in") : String(localized: "Change")) {
                            manager.changeAppleID()
                        }
                        .font(.footnote.bold())
                        .frame(minHeight: 44)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: DS.Metrics.cardRadius).fill(DS.Palette.surface))

                Button {
                    if isRevisit { dismiss() } else { manager.finishOnboarding() }
                } label: {
                    Text("Done")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                        .foregroundStyle(DS.Palette.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(DS.Palette.accent))
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressScale())
            }
            .padding(DS.Metrics.pagePadding)
        }
        .dsPageBackground()
        .tint(DS.Palette.accent)
        .navigationTitle(Text("Self-signing"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Close")) {
                    if isRevisit { dismiss() } else { manager.finishOnboarding() }
                }
            }
        }
        .onAppear { manager.startTunnelPolling() }
        .onDisappear { manager.stopTunnelPolling() }
    }
}

private struct OnboardingStep<Extra: View>: View {
    let number: Int
    let done: Bool
    let title: String
    let detail: String
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? DS.Palette.accent : DS.Palette.highlight)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DS.Palette.onAccent)
                } else {
                    Text("\(number)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DS.Palette.textPrimary)
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(DS.Palette.textPrimary)
                Text(detail)
                    .scaledFont(size: 14, relativeTo: .subheadline)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(done
            ? String(localized: "Step \(number), done: \(title)")
            : String(localized: "Step \(number): \(title)")))
    }
}

extension OnboardingStep where Extra == EmptyView {
    init(number: Int, done: Bool, title: String, detail: String) {
        self.init(number: number, done: done, title: title, detail: detail) { EmptyView() }
    }
}
#endif
