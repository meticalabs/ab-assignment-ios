import ABAssignmentKit
import SwiftUI

struct SampleScreen: View {
    @ObservedObject var model: SampleModel

    var body: some View {
        VStack(spacing: 0) {
            NavigationView {
                Form {
                    adsSection
                    assignmentSection
                    remoteConfigSection
                    consentSection
                    #if DEBUG
                        debugSection
                    #endif
                }
                .navigationTitle("AB Assignment sample")
                .navigationBarTitleDisplayMode(.inline)
            }
            .navigationViewStyle(.stack)
            Divider()
            LogPanel(lines: model.log)
                .frame(height: 200)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let bannerView = model.bannerView {
                BannerHost(bannerView: bannerView)
                    .id(ObjectIdentifier(bannerView))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color(.systemBackground))
            }
        }
    }

    private var assignmentSection: some View {
        Section {
            ValueRow(label: "Group", value: model.assignment?.label ?? "not decided")
            ValueRow(label: "Run Metica", value: model.assignment.map { $0.runMetica ? "yes" : "no" } ?? "-")
            ValueRow(label: "Config source", value: model.assignment?.configSource.rawValue ?? "-")
            ValueRow(label: "Bucket", value: model.assignment.map { String($0.bucket) } ?? "-")
            IdRow(
                label: "Experiment id",
                value: model.assignment.map { $0.experimentId.isEmpty ? "none" : $0.experimentId })
            IdRow(label: "User id", value: model.userId)
            IdRow(label: "Session id", value: model.assignment?.sessionId)
        } header: {
            Text("Assignment")
        } footer: {
            Text("Start ads reads ABAssignment.current, which decides the group for this session.")
        }
    }

    private var adsSection: some View {
        Section {
            ValueRow(label: "Route", value: model.assignment.map { $0.runMetica ? "Metica SDK" : "own MAX" } ?? "-")
            ValueRow(label: "Ads init", value: model.adsInitState.label)
            Button("Start ads") { model.startAds() }
                .disabled(model.adsInitState != .notStarted)
            FullscreenAdRow(model: model, format: .interstitial)
            FullscreenAdRow(model: model, format: .rewarded)
            VStack(alignment: .leading, spacing: 8) {
                ValueRow(label: SampleAdFormat.banner.rawValue, value: model.adState(.banner).label)
                ButtonRow {
                    WideButton("Show") { model.showBanner() }
                        .disabled(!model.adsReady || model.bannerView != nil)
                    WideButton("Hide") { model.hideBanner() }
                        .disabled(model.bannerView == nil)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Ads")
        }
    }

    private var consentSection: some View {
        Section {
            ButtonRow {
                WideButton("Granted") { model.setConsent(.granted) }
                WideButton("Denied") { model.setConsent(.denied) }
            }
            .padding(.vertical, 4)
        } header: {
            Text("GDPR consent")
        } footer: {
            Text("The player's answer to your own GDPR prompt, sent with every event as consent_status.")
        }
    }

    private var remoteConfigSection: some View {
        Section {
            Picker("Fetch result", selection: $model.remoteConfig.outcome) {
                ForEach(RemoteConfigOutcome.allCases) { outcome in
                    Text(outcome.title).tag(outcome)
                }
            }
            .pickerStyle(.menu)
            if model.remoteConfig.outcome == .success {
                TextEditor(text: $model.remoteConfig.value)
                    .font(.footnote.monospaced())
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: 88)
                ConfigValidation(value: model.remoteConfig.value)
            }
            Button("Report now") { model.reportRemoteConfigNow() }
                .disabled(model.remoteConfig.outcome == .timedOut)
        } header: {
            Text("Remote config metica_assignment")
        } footer: {
            Text(
                "Stands in for the game's Firebase fetch. Reported at every launch; changes are kept for the next "
                    + "launch. A value reported after the group is decided applies from the next launch."
            )
        }
    }

    #if DEBUG
        private var debugSection: some View {
            Section {
                ButtonRow {
                    WideButton("Metica") { model.setDebugOverride(.metica) }
                    WideButton("Baseline") { model.setDebugOverride(.baseline) }
                    WideButton("Clear") { model.setDebugOverride(nil) }
                }
                .padding(.vertical, 4)
                Button("Reset stored state", role: .destructive) { model.clearLibraryStateOnNextLaunch() }
            } header: {
                Text("Debug")
            } footer: {
                Text(
                    "The override changes the route, not the group, from the next time the group is decided. "
                        + "Reset clears the library's stored keys at the next launch: new user id, no cached config."
                )
            }
        }
    #endif
}

private struct ValueRow: View {
    let label: String
    let value: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                Text(value).foregroundColor(.secondary)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                Spacer(minLength: 0)
                Text(value)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

private struct ButtonRow<Buttons: View>: View {
    @ViewBuilder let buttons: () -> Buttons
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8, content: buttons)
        } else {
            HStack(spacing: 12, content: buttons)
        }
    }
}

private struct IdRow: View {
    let label: String
    let value: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            Text(value ?? "-")
                .font(.footnote.monospaced())
                .foregroundColor(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

private struct FullscreenAdRow: View {
    @ObservedObject var model: SampleModel
    let format: SampleAdFormat

    var body: some View {
        let state = model.adState(format)
        VStack(alignment: .leading, spacing: 8) {
            ValueRow(label: format.rawValue, value: state.label)
            ButtonRow {
                WideButton("Load") { model.load(format) }
                    .disabled(!model.adsReady || state == .loading || state == .ready || state == .showing)
                WideButton("Show") { model.show(format) }
                    .disabled(state != .ready)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct WideButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}

private struct ConfigValidation: View {
    let value: String

    var body: some View {
        switch Result(catching: { try ABAssignment.validateConfig(value) }) {
        case .success:
            Text("\(Image(systemName: "checkmark.circle")) Valid value")
                .font(.footnote)
                .foregroundColor(.green)
        case .failure(let error):
            Text("\(Image(systemName: "exclamationmark.triangle")) \(String(describing: error))")
                .font(.footnote)
                .foregroundColor(.red)
        }
    }
}

private struct LogPanel: View {
    let lines: [LogLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text("Log, newest first")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                ForEach(lines.reversed()) { line in
                    Text(line.text)
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemBackground))
    }
}

private struct BannerHost: UIViewRepresentable {
    let bannerView: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        bannerView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bannerView)
        NSLayoutConstraint.activate([
            bannerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bannerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bannerView.topAnchor.constraint(equalTo: container.topAnchor),
            bannerView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct LaunchErrorScreen: View {
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundColor(.red)
            Text("The sample cannot start")
                .font(.headline)
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .padding(24)
    }
}
