import ServiceManagement
import SwiftUI

enum AppLinks {
    static let repository = URL(string: "https://github.com/rajatkapoor/larkbar")!
    static let newIssue = URL(string: "https://github.com/rajatkapoor/larkbar/issues/new")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// The bottom line of the window: which receiver this is, and a gear with everything else.
struct Footer: View {
    let store: ReceiverStore

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                if let device = store.device {
                    Text(device.model?.name ?? device.productName)
                        .foregroundStyle(.secondary)
                    if device.model?.isVerified == false {
                        Text("Experimental")
                            .foregroundStyle(.orange)
                            .help("LarkBar hasn't been tested with this receiver yet. Please report what works.")
                    }
                }
                if store.pendingChanges > 0 {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Applying")
                }
                Spacer()
                SettingsMenu(store: store, launchAtLogin: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
            }
            .font(.caption)
        }
        // The gear's menu only answers its shortcuts while it's open.
        .background {
            Button("Quit LarkBar") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var problems: [String] {
        [store.changeError, store.meter.problem, store.lowBatteryAlerts.permissionError, loginItemError].compactMap(\.self)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Receiver settings and app preferences that are rarely touched, as a standard menu.
private struct SettingsMenu: View {
    let store: ReceiverStore
    @Binding var launchAtLogin: Bool

    @AppStorage(MenuBarStyle.storageKey) private var menuBarStyle = MenuBarStyle.battery
    @AppStorage(InputLevelMeter.storageKey) private var showVoiceLevels = false
    private let updater = Updater.shared

    var body: some View {
        Menu {
            if let status = store.status {
                Toggle("Voice Levels", isOn: voiceLevels)
                if let identify = status.identify {
                    Toggle("Identify Mics", isOn: store.binding(identify) { .identify(on: $0) })
                        .disabled(status.connectedTransmitters.isEmpty)
                }
                Menu("Receiver") { receiverSettings(status) }
                Divider()
            }

            Picker("Menu Bar Shows", selection: $menuBarStyle) {
                ForEach(MenuBarStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Low Battery Alerts", isOn: Binding(
                get: { store.lowBatteryAlerts.isEnabled },
                set: { enabled in Task { await store.lowBatteryAlerts.setEnabled(enabled) } }))
            Toggle("Open at Login", isOn: $launchAtLogin)
            Divider()

            Button(updater.availableVersion.map { "Update Available: \($0)…" } ?? "Check for Updates…") {
                updater.checkForUpdates()
            }
            Button("LarkBar \(AppLinks.version) on GitHub") { NSWorkspace.shared.open(AppLinks.repository) }
            Divider()

            Button("Quit LarkBar") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 14))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, -4) // the button's own inset
        .overlay(alignment: .topTrailing) {
            if updater.availableVersion != nil {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .allowsHitTesting(false)
            }
        }
        .help("Settings")
        .accessibilityLabel(updater.availableVersion == nil ? "Settings" : "Settings, update available")
    }

    @ViewBuilder
    private func receiverSettings(_ status: ReceiverStatus) -> some View {
        if let shutdown = status.shutdown {
            Picker("Auto Power Off", selection: store.binding(shutdown) { .shutdown($0) }) {
                ForEach(AutoShutdown.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.menu)
        }
        if let signalMode = status.signalMode {
            Picker("Signal", selection: store.binding(signalMode) { .signal($0) }) {
                ForEach(SignalMode.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.menu)
        }
        if let lightOn = status.lightOn {
            Toggle("Status Light", isOn: store.binding(lightOn) { .light(on: $0) })
        }
        if let performance = status.performanceMode {
            Toggle("Performance Mode", isOn: store.binding(performance) { .performanceMode(on: $0) })
        }
        Divider()
        // A submenu instead of a plain item, so a slip of the mouse can't cut the audio.
        Menu("Restart Receiver") {
            Text("Audio drops for a few seconds")
            Button("Restart Now") { store.apply(.reboot) }
        }
        if let firmware = store.firmwareVersion {
            Divider()
            Text("Firmware \(firmware)")
        }
    }

    /// Turning levels on is what asks for microphone access. If it's refused, the window says how
    /// to allow it.
    private var voiceLevels: Binding<Bool> {
        Binding(get: { showVoiceLevels }, set: { show in
            guard show else { return showVoiceLevels = false }
            Task {
                if store.meter.access == .notAsked { _ = await store.meter.requestAccess() }
                showVoiceLevels = true
            }
        })
    }
}
