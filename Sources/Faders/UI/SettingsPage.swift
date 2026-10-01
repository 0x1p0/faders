import SwiftUI

struct SettingsPage: View {
    @Environment(MixerModel.self) private var model
    let close: () -> Void

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                IconButton(systemName: "chevron.left", help: "Back", action: close)
                Text("Settings")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.top, 9)
            .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 14) {
                Group(title: "Volume") {
                    ToggleRow(
                        title: "Allow boost above 100%",
                        detail: "Make quiet apps louder, up to 150%. A limiter keeps it from distorting.",
                        isOn: $model.allowBoost
                    )
                    Divider().padding(.leading, 10)
                    ToggleRow(
                        title: "Show apps that aren't playing",
                        detail: "Lets you set an app's volume before it makes a sound.",
                        isOn: $model.showOtherApps
                    )
                }

                Group(title: "Calls") {
                    ToggleRow(
                        title: "Lower other apps during calls",
                        detail: "When an app uses the microphone, everything else gets quieter automatically.",
                        isOn: $model.duckDuringCalls
                    )
                    if model.duckDuringCalls {
                        Divider().padding(.leading, 10)
                        HStack(spacing: 10) {
                            Text("Lower to")
                                .font(.system(size: 12))
                            FaderSlider(
                                value: Binding(get: { model.duckLevel }, set: { model.duckLevel = (min(max($0, 0), 0.8) * 20).rounded() / 20 }),
                                range: 0...0.8
                            )
                            PercentLabel(value: model.duckLevel)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                }

                Group(title: "General") {
                    ToggleRow(
                        title: "Open at login",
                        detail: nil,
                        isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
                    )
                    Divider().padding(.leading, 10)
                    ToggleRow(
                        title: "Check for updates automatically",
                        detail: nil,
                        isOn: Binding(get: { model.updates.checksAutomatically }, set: { model.updates.checksAutomatically = $0 })
                    )
                    Divider().padding(.leading, 10)
                    UpdateRow(updates: model.updates)
                }

                HStack {
                    Button("Reset All Apps to 100%") { model.resetAllChannels() }
                    Spacer()
                    Button("Quit Faders") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                }
                .controlSize(.small)
                .padding(.horizontal, 4)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Tips")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Tip(symbol: "scroll", text: "Scroll while hovering a slider to fine-tune it.")
                    Tip(symbol: "cursorarrow.click.2", text: "Double-click a slider to snap back to 100%.")
                    Tip(symbol: "ellipsis", text: "Use ⋯ on any app to solo it or pick its speakers.")
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 10)
            .animation(.easeInOut(duration: 0.2), value: model.duckDuringCalls)

            Text("Faders \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 10)
        }
    }

    private struct Group<Content: View>: View {
        let title: String
        @ViewBuilder let content: () -> Content

        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                SectionHeader(title: title)
                    .padding(.horizontal, 6)
                VStack(alignment: .leading, spacing: 0, content: content)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                            )
                    )
            }
        }
    }

    private struct ToggleRow: View {
        let title: String
        let detail: String?
        @Binding var isOn: Bool

        var body: some View {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12))
                    if let detail {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
        }
    }

    private struct UpdateRow: View {
        let updates: UpdateChecker

        var body: some View {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version \(updates.currentVersion)")
                        .font(.system(size: 12))
                    Text(status)
                        .font(.system(size: 10.5))
                        .foregroundStyle(statusColor)
                }
                Spacer(minLength: 8)
                if case .available = updates.state {
                    Button("Download") { updates.download() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(updates.state == .checking ? "Checking…" : "Check Now") {
                        Task { await updates.check() }
                    }
                    .controlSize(.small)
                    .disabled(updates.state == .checking)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }

        private var status: String {
            switch updates.state {
            case .checking: return "Looking for a newer version…"
            case .available(let release): return "Version \(release.version) is ready to download"
            case .failed: return "Couldn't reach GitHub. Try again later."
            case .upToDate, .idle:
                guard let date = updates.lastChecked else { return "Not checked yet" }
                let relative = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
                return updates.state == .upToDate ? "You're up to date · checked \(relative)" : "Last checked \(relative)"
            }
        }

        private var statusColor: Color {
            switch updates.state {
            case .available: return .accentColor
            case .failed: return .orange
            default: return .secondary
            }
        }
    }

    private struct Tip: View {
        let symbol: String
        let text: String

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5))
                    .frame(width: 14)
                Text(text)
                    .font(.system(size: 10.5))
            }
            .foregroundStyle(.secondary)
        }
    }
}
