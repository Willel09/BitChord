import SwiftUI

/// Settings › Audio Quality › Data Saver: the switch, what it changes, and
/// how much data the app has used by category.
struct DataSaverSettingsView: View {
    @State private var mode = DataSaver.mode
    @State private var sessionUsage: [DataUsage.Category: Int64] = [:]
    @State private var totalUsage: [DataUsage.Category: Int64] = [:]
    @State private var since = Date()
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                Picker("Data Saver", selection: $mode) {
                    ForEach(DataSaver.Mode.allCases) { Text($0.title).tag($0) }
                }
                #if os(iOS)
                .pickerStyle(.inline)
                #endif
                .labelsHidden()
            } header: {
                Text("Data Saver")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("While on: streams play at Low quality (about 29 MB per hour), animated covers, music videos and the Lock Screen cover are off, the next song's stream isn't looked up early, no better copy is downloaded during playback, artwork is fetched one size smaller and new releases aren't checked. Downloads keep their own quality.")
                    if mode == .cellular {
                        Text(NetworkQuality.shared.metered
                             ? "On now: you're on cellular or Low Data Mode."
                             : "Off now: you're on Wi-Fi.")
                    }
                }
            }

            Section {
                usageRows(sessionUsage)
            } header: {
                Text("This session")
            }

            Section {
                usageRows(totalUsage)
                Button("Reset Statistics", role: .destructive) { confirmReset = true }
            } header: {
                Text("Since \(since.formatted(date: .abbreviated, time: .omitted))")
            } footer: {
                Text("Counted by BitChord as it downloads. Some catalog and lyrics requests from the shared core aren't included, and your carrier's count may differ.")
            }

            Section {
                NewReleaseAlertsToggle()
            } footer: {
                Text("Checks the artists you follow on YouTube Music at most twice a day, on Wi-Fi, when you open BitChord.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Data Saver")
        .onChange(of: mode) { _, value in DataSaver.mode = value }
        .task {
            // Refresh while the page is open; cheap (a few dictionary reads).
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog("Reset data statistics?", isPresented: $confirmReset) {
            Button("Reset Statistics", role: .destructive) {
                DataUsage.shared.reset()
                refresh()
            }
        }
    }

    @ViewBuilder
    private func usageRows(_ usage: [DataUsage.Category: Int64]) -> some View {
        let total = usage.values.reduce(0, +)
        ForEach(DataUsage.Category.allCases) { category in
            LabeledContent(category.title, value: Self.bytes(usage[category] ?? 0))
        }
        LabeledContent {
            Text(Self.bytes(total)).fontWeight(.semibold)
        } label: {
            Text("Total").fontWeight(.semibold)
        }
    }

    private func refresh() {
        let snap = DataUsage.shared.snapshot()
        totalUsage = snap.total
        since = snap.since
        sessionUsage = DataUsage.shared.sessionTotals()
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

/// Opt-in notifications for new releases from followed artists.
struct NewReleaseAlertsToggle: View {
    @State private var on = NewReleaseWatcher.enabled
    @State private var denied = false
    @Environment(AuthController.self) private var auth

    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New Release Alerts")
                Text(denied ? "Notifications are off for BitChord in System Settings."
                            : "A notification when an artist you follow releases something new")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.textSubdued)
            }
        }
        .disabled(!auth.signedIn)
        .onChange(of: on) { _, value in
            guard value else {
                NewReleaseWatcher.enabled = false
                return
            }
            Task {
                let granted = await NewReleaseWatcher.requestPermission()
                denied = !granted
                NewReleaseWatcher.enabled = granted
                on = granted
                if granted { NewReleaseWatcher.shared.checkIfDue(signedIn: auth.signedIn, force: true) }
            }
        }
    }
}
