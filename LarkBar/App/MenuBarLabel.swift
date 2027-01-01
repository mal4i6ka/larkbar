import SwiftUI

/// What the menu bar item shows.
enum MenuBarStyle: String, CaseIterable, Identifiable {
    /// Just the mic icon.
    case icon
    /// The icon and each mic's battery percentage.
    case battery
    /// The icon and one small battery bar per mic, stacked.
    case bars
    /// The icon and a live level meter: one per mic in Stereo, one for all mics in Mono.
    case levels

    var id: String { rawValue }
    static let storageKey = "menuBarStyle"

    var title: String {
        switch self {
        case .icon: return "Icon Only"
        case .battery: return "Battery Percentage"
        case .bars: return "Battery Bars"
        case .levels: return "Voice Levels"
        }
    }
}

/// The menu bar item, driven by the receiver's state.
struct MenuBarLabel: View {
    let store: ReceiverStore
    let style: MenuBarStyle

    var body: some View {
        MenuBarIcon(style: style, symbol: symbol, batteries: store.status?.connectedTransmitters.map(\.battery) ?? [],
                    levels: style == .levels ? levels : [], isDimmed: store.state == .noDevice)
            .accessibilityLabel(accessibilityText)
            .task(id: measuredDevice) {
                guard let usbID = measuredDevice else { return }
                await store.meter.measure(usbID: usbID, every: .milliseconds(100))
            }
    }

    /// The receiver whose audio the menu bar shows, or nil in the other styles and while mics are off.
    private var measuredDevice: String? {
        guard style == .levels, store.meter.access != .denied,
              store.status?.connectedTransmitters.isEmpty == false else { return nil }
        return store.device?.usbID
    }

    /// Lit segments for each meter to draw. Empty while there's nothing to measure.
    private var levels: [Int] {
        let segments = store.meter.segments
        guard let status = store.status, !segments.isEmpty else { return [] }
        guard status.channelMode == .stereo else { return [segments.max() ?? 0] }
        // Stereo puts Mic 1 on the left channel and Mic 2 on the right.
        return status.connectedTransmitters.map { $0.index <= segments.count ? segments[$0.index - 1] : 0 }
    }

    private var symbol: String {
        switch store.state {
        case .noDevice, .unsupported: return "mic.slash"
        case .connecting, .failed: return "mic"
        case let .connected(_, status):
            if status.transmitters.contains(where: \.isLow) { return "mic.badge.xmark" }
            return status.connectedTransmitters.isEmpty ? "mic.slash" : "mic.fill"
        }
    }

    private var accessibilityText: String {
        let on = store.status?.connectedTransmitters ?? []
        guard !on.isEmpty else { return "LarkBar" }
        return "LarkBar, " + on.map { "\($0.name) battery \($0.battery) percent" }.joined(separator: ", ")
    }
}

/// The icon itself.
///
/// A menu bar label only displays one image and one text, so the bars and levels styles draw the mic
/// and the bars together into a single image.
struct MenuBarIcon: View {
    let style: MenuBarStyle
    let symbol: String
    /// Battery percentage of each mic that's on.
    let batteries: [Int]
    /// Lit segments of each level meter.
    let levels: [Int]
    /// Faded, like a disabled menu bar item, while no receiver is plugged in.
    var isDimmed = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch style {
        case .bars where !batteries.isEmpty:
            Image(nsImage: MenuBarBarsImage.make(symbol: symbol, batteries: batteries, dark: colorScheme == .dark))
        case .levels where !levels.isEmpty:
            Image(nsImage: MenuBarBarsImage.make(symbol: symbol, levels: levels, dark: colorScheme == .dark))
        case .battery where !batteries.isEmpty:
            HStack(spacing: 3) {
                Image(systemName: symbol)
                Text(batteries.map { "\($0)%" }.joined(separator: " "))
                    .monospacedDigit()
            }
        case _ where isDimmed:
            Image(nsImage: DimmedSymbolImage.make(symbol))
        default:
            Image(systemName: symbol)
        }
    }
}

/// A symbol drawn partly see-through. A menu bar label ignores `opacity`, so the image has to carry it.
enum DimmedSymbolImage {
    static func make(_ symbol: String) -> NSImage {
        // The size and weight macOS gives a plain symbol in the menu bar, so the icon doesn't jump.
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return NSImage() }
        let image = NSImage(size: glyph.size, flipped: false) { rect in
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.6)
            return true
        }
        // Template images take the menu bar's own color, light or dark, and keep their transparency.
        image.isTemplate = true
        image.alignmentRect = glyph.alignmentRect
        return image
    }
}

/// Draws the mic symbol with one small bar per mic beside it.
enum MenuBarBarsImage {
    /// Fits seven 2-point segments with 1-point gaps.
    private static let barWidth: CGFloat = 20

    static func make(symbol: String, batteries: [Int], dark: Bool) -> NSImage {
        draw(symbol: symbol, values: batteries, dark: dark) { battery, bar, track in
            let radius = bar.height / 2
            track.setFill()
            NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius).fill()
            color(for: battery).setFill()
            var filled = bar
            filled.size.width = max(bar.height, bar.width * CGFloat(min(battery, 100)) / 100)
            NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
        }
    }

    /// Segmented, like the meter in the window, so levels don't pass for batteries.
    static func make(symbol: String, levels: [Int], dark: Bool) -> NSImage {
        let count = InputLevelMeter.segmentCount
        return draw(symbol: symbol, values: levels, dark: dark) { lit, bar, track in
            let gap: CGFloat = 1
            let width = (bar.width - gap * CGFloat(count - 1)) / CGFloat(count)
            for index in 0..<count {
                let color: NSColor = index == count - 1 ? .systemRed : index == count - 2 ? .systemYellow : .systemGreen
                (index < lit ? color : track).setFill()
                NSRect(x: bar.minX + CGFloat(index) * (width + gap), y: bar.minY, width: width, height: bar.height).fill()
            }
        }
    }

    private static func draw(symbol: String, values: [Int], dark: Bool,
                             bar drawBar: @escaping (_ value: Int, _ bar: NSRect, _ track: NSColor) -> Void) -> NSImage {
        let height: CGFloat = 18
        let barHeight: CGFloat = values.count > 2 ? 2.5 : 4
        let gap: CGFloat = values.count > 2 ? 1.5 : 2.5
        let foreground = dark ? NSColor.white : NSColor.black.withAlphaComponent(0.85)
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        // Kept as narrow as it reads well: macOS hides an item that touches the notch by one point.
        let barX = ceil(glyph?.size.width ?? 0) + 2

        let size = NSSize(width: barX + barWidth, height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            if let glyph {
                let rect = NSRect(x: 0, y: (height - glyph.size.height) / 2,
                                  width: glyph.size.width, height: glyph.size.height)
                glyph.draw(in: rect)
                foreground.set()
                rect.fill(using: .sourceAtop)
            }
            let stack = CGFloat(values.count) * barHeight + CGFloat(values.count - 1) * gap
            var y = (height + stack) / 2 - barHeight
            for value in values {
                drawBar(value, NSRect(x: barX, y: y, width: barWidth, height: barHeight),
                        foreground.withAlphaComponent(0.3))
                y -= barHeight + gap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    static func color(for battery: Int) -> NSColor {
        if battery <= 20 { return .systemRed }
        if battery <= 40 { return .systemYellow }
        return .systemGreen
    }
}
