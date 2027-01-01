import SwiftUI

/// What you open the menu for: the mics, how loud they are and how they sound. Everything that is
/// set once and forgotten lives in `SettingsMenu`. Only what the receiver reports is shown.
struct ReceiverControls: View {
    let store: ReceiverStore
    let model: LarkModel
    let status: ReceiverStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MicList(store: store, model: model, status: status)
            SoundControls(store: store, model: model, status: status)
                .disabled(model.soundNeedsMic && status.connectedTransmitters.isEmpty)
        }
    }
}

extension ReceiverStore {
    /// A binding that reads from the latest status and writes through to the receiver.
    func binding<Value: Equatable>(_ value: Value, _ setting: @escaping (Value) -> LarkSetting) -> Binding<Value> {
        Binding(get: { value }, set: { newValue in
            guard newValue != value else { return }
            Haptics.tick()
            self.apply(setting(newValue))
        })
    }
}

/// A tap from the trackpad, under the finger that just changed something. macOS leaves it out on
/// trackpads without haptics and when feedback is turned off in System Settings.
@MainActor
enum Haptics {
    static func tick(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .generic) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: - Mics

private struct MicList: View {
    let store: ReceiverStore
    let model: LarkModel
    let status: ReceiverStatus

    @AppStorage(InputLevelMeter.storageKey) private var showVoiceLevels = false
    @AppStorage(MenuBarStyle.storageKey) private var menuBarStyle = MenuBarStyle.battery

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if status.connectedTransmitters.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "mic.slash")
                        .frame(width: MicRow.height, height: MicRow.height)
                        .accessibilityHidden(true)
                    Text("Mics are off or in the case")
                }
                .foregroundStyle(.secondary)
            } else {
                ForEach(visibleMics) { mic in
                    MicRow(mic: mic, canMute: model.supportsMute, level: level(for: mic)) {
                        Haptics.tick()
                        store.apply(.mute(transmitter: mic.index, muted: !mic.isMuted))
                    }
                }
                if isMeasuring, !hasPerMicChannels, status.connectedTransmitters.count > 1 {
                    // In Mono the receiver mixes the mics, so only their combined level exists.
                    LevelMeter(level: store.meter.levels.max() ?? 0, segments: 30)
                        .accessibilityElement()
                        .accessibilityLabel("Voice level of all mics")
                        .accessibilityValue("\(Int((store.meter.levels.max() ?? 0) * 100)) percent")
                        .help("In Mono the receiver mixes the mics together. Switch to Stereo for a level per mic.")
                }
            }
            if showVoiceLevels || menuBarStyle == .levels, store.meter.access == .denied {
                MicrophoneAccessNotice()
            }
        }
        .task(id: measuredDevice) {
            guard let usbID = measuredDevice else { return }
            await store.meter.measure(usbID: usbID, every: .milliseconds(50))
        }
    }

    /// Receivers report four mics even when they came with two, so the extra ones show only when on.
    private var visibleMics: [Transmitter] {
        status.transmitters.filter { $0.isConnected || $0.index <= 2 }
    }

    /// The receiver whose audio should be measured, or nil while levels are off or the window is hidden.
    private var measuredDevice: String? {
        guard store.isMenuOpen, showVoiceLevels, store.meter.access != .denied, !status.connectedTransmitters.isEmpty else { return nil }
        return store.device?.usbID
    }

    private var isMeasuring: Bool { measuredDevice != nil && store.meter.access == .granted && store.meter.problem == nil }

    /// Stereo puts Mic 1 on the left channel and Mic 2 on the right, so each mic has its own level.
    private var hasPerMicChannels: Bool { status.channelMode == .stereo }

    /// The level to show inside a mic's row, when it can be told apart from the others.
    /// Mono mixes every mic into one signal, so it's only attributable when a single mic is on.
    private func level(for mic: Transmitter) -> Float? {
        guard isMeasuring, mic.isConnected else { return nil }
        let levels = store.meter.levels
        if hasPerMicChannels {
            let channel = mic.index - 1
            return channel < levels.count ? levels[channel] : 0
        }
        return status.connectedTransmitters.count == 1 ? (levels.max() ?? 0) : nil
    }
}

private struct MicRow: View {
    static let height: CGFloat = 28

    let mic: Transmitter
    let canMute: Bool
    /// Voice level 0…1, shown when it can be measured for this mic.
    let level: Float?
    let toggleMute: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if canMute {
                Button(action: toggleMute) {
                    Image(systemName: mic.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(mic.isMuted ? Color.white : Color.primary)
                        .frame(width: Self.height, height: Self.height)
                        .background(Circle().fill(mic.isMuted ? Color.red : Color.primary.opacity(0.1)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!mic.isConnected)
                .help(mic.isConnected ? (mic.isMuted ? "Unmute \(mic.name)" : "Mute \(mic.name)") : "\(mic.name) is off")
                .accessibilityLabel(mic.isMuted ? "Unmute \(mic.name)" : "Mute \(mic.name)")
            } else {
                Image(systemName: "mic.fill")
                    .frame(width: Self.height, height: Self.height)
            }

            Text(mic.name)
            Spacer(minLength: 8)
            if let level {
                LevelMeter(level: level, segments: 12)
                    .frame(width: 76)
                    .accessibilityElement()
                    .accessibilityLabel("\(mic.name) voice level")
                    .accessibilityValue("\(Int(level * 100)) percent")
            }
            if mic.isConnected {
                HStack(spacing: 4) {
                    Text("\(mic.battery)%")
                        .monospacedDigit()
                    Image(systemName: batterySymbol)
                }
                .fixedSize()
                .foregroundStyle(mic.isLow ? .red : .secondary)
                .accessibilityElement()
                .accessibilityLabel("\(mic.name) battery \(mic.battery) percent")
            } else {
                Text("Off")
                    .foregroundStyle(.secondary)
            }
        }
        .opacity(mic.isConnected ? 1 : 0.55)
    }

    private var batterySymbol: String {
        switch mic.battery {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

/// A segmented level meter, like the input level meter in Sound settings.
private struct LevelMeter: View {
    let level: Float
    let segments: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(index < lit ? color(for: index) : Color.primary.opacity(0.12))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.08), value: lit)
    }

    private var lit: Int { Int((level * Float(segments)).rounded()) }

    private func color(for index: Int) -> Color {
        let position = Double(index) / Double(segments)
        if position >= 0.9 { return .red }
        if position >= 0.75 { return .yellow }
        return .green
    }
}

private struct MicrophoneAccessNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("To show voice levels, allow LarkBar to use the microphone.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Privacy Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            }
            .controlSize(.small)
        }
    }
}

// MARK: - Sound

private struct SoundControls: View {
    let store: ReceiverStore
    let model: LarkModel
    let status: ReceiverStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GainSlider(gain: status.gain) { store.apply(.gain($0)) }
                .help("Mic input level. 0 is the quietest.")

            MenuRow(title: "Noise Cancelling", value: noiseName) {
                Picker("Noise Cancelling", selection: noise) {
                    Text("Off").tag(Int?.none)
                    ForEach(model.noiseLevels) { Text($0.name).tag(Int?.some($0.wireValue)) }
                }
                .labelsHidden()
            }

            if !toneSummary.isEmpty {
                MenuRow(title: "Sound", value: toneSummary) { tonePickers }
                    .help("EQ, reverb and channels. Stereo puts Mic 1 on the left channel and Mic 2 on the right.")
            }
        }
    }

    /// Noise cancelling as one choice: nil is off, otherwise a `NoiseLevel.wireValue`.
    private var noise: Binding<Int?> {
        store.binding(status.noiseEnabled ? status.noiseLevel : nil) { level in
            .noise(enabled: level != nil, level: level ?? status.noiseLevel)
        }
    }

    private var noiseName: String {
        guard status.noiseEnabled else { return "Off" }
        return model.noiseLevels.first { $0.wireValue == status.noiseLevel }?.name ?? "On"
    }

    /// The choices behind the Sound menu, so nothing that changes the sound is out of sight.
    private var toneSummary: String {
        var parts: [String] = []
        if let eq = status.eq { parts.append(eq.name) }
        if status.reverbEnabled == true { parts.append("Reverb \(status.reverbGear)") }
        if let channelMode = status.channelMode { parts.append(channelMode.name) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var tonePickers: some View {
        if let eq = status.eq {
            Picker("EQ", selection: store.binding(eq) { .eq($0) }) {
                ForEach(EQPreset.allCases) { Text($0.name).tag($0) }
            }
        }
        if let reverbEnabled = status.reverbEnabled {
            Picker("Reverb", selection: store.binding(reverbEnabled ? status.reverbGear : 0) { gear in
                gear == 0 ? .reverb(enabled: false, gear: status.reverbGear) : .reverb(enabled: true, gear: gear)
            }) {
                Text("Off").tag(0)
                ForEach(Array(LarkSetting.reverbGears), id: \.self) { Text("\($0)").tag($0) }
            }
        }
        if let channelMode = status.channelMode {
            Picker("Channels", selection: store.binding(channelMode) { .channelMode($0) }) {
                ForEach(ChannelMode.allCases) { Text($0.name).tag($0) }
            }
        }
    }
}

/// Sends the gain once the slider is let go, not for every level it passes on the way. Each level
/// is felt on the trackpad instead.
private struct GainSlider: View {
    let gain: Int
    let commit: (Int) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isDragging = false
    /// The level under the finger.
    @State private var draft: Int?
    /// The level just sent, until `gain` catches up with it.
    @State private var sent: Int?

    private var level: Int { draft ?? sent ?? gain }

    var body: some View {
        HStack(spacing: 12) {
            Text("Gain")
                .foregroundStyle(isEnabled ? .primary : .secondary)
            Slider(value: value, in: range) {
                Text("Gain")
            } onEditingChanged: { editing in
                isDragging = editing
                if !editing, let draft {
                    self.draft = nil
                    send(draft)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityValue("\(level)")
            .accessibilityAdjustableAction { send(level + ($0 == .increment ? 1 : -1)) }
            Text("\(level)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .onChange(of: gain) { sent = nil }
    }

    private var range: ClosedRange<Double> {
        Double(LarkSetting.gainRange.lowerBound)...Double(LarkSetting.gainRange.upperBound)
    }

    private var value: Binding<Double> {
        Binding(get: { Double(level) }, set: { newValue in
            if NSApp.currentEvent?.type == .keyDown {
                // Arrow keys move a fraction of a level, which would round back to where it was.
                if newValue != Double(level) { send(level + (newValue > Double(level) ? 1 : -1)) }
            } else if isDragging {
                let newLevel = Int(newValue.rounded())
                if newLevel != level { Haptics.tick(.levelChange) }
                draft = newLevel
            }
        })
    }

    private func send(_ newLevel: Int) {
        guard newLevel != sent ?? gain, LarkSetting.gainRange.contains(newLevel) else { return }
        sent = newLevel
        commit(newLevel)
    }
}

/// A title and the current value, which opens a menu of choices.
private struct MenuRow<Choices: View>: View {
    let title: String
    let value: String
    @ViewBuilder let choices: Choices

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(isEnabled ? .primary : .secondary)
            Spacer(minLength: 0)
            Menu {
                choices.pickerStyle(.inline)
            } label: {
                Text(value)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .padding(.trailing, -4) // the button's own inset
            .accessibilityLabel(title)
            .accessibilityValue(value)
        }
    }
}
