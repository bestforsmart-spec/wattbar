import ServiceManagement
import SwiftUI

/// The panel that opens on click, top to bottom: what happens now (state, watts, power flow),
/// when (forecast), how it went (charts), what to change (energy mode), the battery itself (facts).
/// Look follows design/mockup*.png.
struct PopoverView: View {
    @Environment(\.openURL) private var openURL
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var energy: EnergyModeController
    @ObservedObject var history: BatteryHistory
    let powerHistory: PowerHistory
    var isPinned = false
    var onTogglePin: () -> Void = {}

    var body: some View {
        let s = monitor.snapshot
        VStack(spacing: 14) {
            header(s)
            hero(s)
            FlowDiagram(snapshot: s)
            ForecastRow(snapshot: s)
            ChartsCard(monitor: monitor, history: history, powerHistory: powerHistory)
            EnergyModePicker(energy: energy, pluggedIn: s.isPluggedIn)
            facts(s)
            footer
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(width: 344)
        .background(Palette.panel.ignoresSafeArea())
        .onAppear { energy.refresh() }
    }

    // MARK: Header

    private func header(_ s: PowerSnapshot) -> some View {
        HStack {
            StatusPill(state: s.state)
            Spacer()
            HStack(spacing: 6) {
                BatteryGlyph(percent: s.percent, tint: batteryTint(s))
                Text("\(s.percent) %")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            PinButton(isPinned: isPinned, action: onTogglePin)
                .padding(.leading, 6)
        }
    }

    private func batteryTint(_ s: PowerSnapshot) -> Color {
        switch s.state {
        case .charging, .full: return Palette.charge
        case .onBattery, .adapterTooWeak: return s.percent <= 20 ? Palette.drain : .primary
        case .paused: return .primary
        }
    }

    // MARK: Hero number

    private func hero(_ s: PowerSnapshot) -> some View {
        let (value, caption) = heroContent(s)
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Format.watts(value))
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                Text("W")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Text(caption)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .padding(.top, -4)
    }

    /// The state itself is in the pill above; the caption only says what the number is.
    private func heroContent(_ s: PowerSnapshot) -> (Double, String) {
        switch s.state {
        case .charging: return (s.batteryWatts, "идёт в батарею")
        case .full, .paused: return (s.adapterWatts, "Mac берёт от адаптера")
        case .adapterTooWeak: return (-s.batteryWatts, "добирает из батареи")
        case .onBattery: return (-s.batteryWatts, "расход из батареи")
        }
    }

    // MARK: Battery facts

    private func facts(_ s: PowerSnapshot) -> some View {
        HStack(spacing: 0) {
            fact(s.adapterRatedWatts.map { "\($0) W" } ?? "—", "адаптер")
            Divider().frame(height: 26)
            fact(s.healthPercent.map { "\($0) %" } ?? "—", "здоровье")
            Divider().frame(height: 26)
            fact(s.cycleCount.map(String.init) ?? "—", s.cycleCount.map(Format.cycleWord) ?? "циклов")
            Divider().frame(height: 26)
            fact(s.temperature.map { "\(Format.number($0)) °C" } ?? "—", "батарея")
        }
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private func fact(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.ink)
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Footer

    private static let developerURL = URL(string: "https://t.me/bestforsmart")!
    private static let robokassaURL = URL(string: "https://auth.robokassa.ru/merchant/Invoice/1kRyIHr9KkuL8syAgW7GCw")!
    private static let boostyURL = URL(string: "https://boosty.to/bestforsmart/donate")!

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: BatterySettings.open) {
                Label("Настройки аккумулятора", systemImage: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.adapter)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            HStack(spacing: 8) {
                Link(destination: Self.developerURL) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Разработчик")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text("Эмиль Каимов")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.adapter)
                    }
                    .contentShape(Rectangle())
                }
                .help("Telegram · @bestforsmart")

                Spacer()

                Menu {
                    Button("Робокасса") { openURL(Self.robokassaURL) }
                    Button("Boosty") { openURL(Self.boostyURL) }
                } label: {
                    Label("Донат", systemImage: "heart")
                        .font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Поддержать разработчика")
            }
        }
    }
}

// MARK: - Pinned panel

/// The same panel in a floating window: its own glass, rounded corners, dragged by its background.
struct PinnedPanelView: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var energy: EnergyModeController
    @ObservedObject var history: BatteryHistory
    let powerHistory: PowerHistory
    let onTogglePin: () -> Void
    let onDrag: (_ ended: Bool) -> Void
    let onResize: (CGSize) -> Void

    var body: some View {
        PopoverView(monitor: monitor, energy: energy, history: history, powerHistory: powerHistory,
                    isPinned: true, onTogglePin: onTogglePin)
            .fixedSize()
            .background(VisualEffectBackground())
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
            .modifier(WindowDrag(fallback: onDrag))
            .background(GeometryReader { Color.clear.preference(key: PanelSizeKey.self, value: $0.size) })
            .onPreferenceChange(PanelSizeKey.self) { onResize($0) }
    }
}

/// Drags the whole panel by its background. macOS 15+ has a system gesture that works on the very first
/// click into an inactive panel; on macOS 14 the panel is moved by hand.
private struct WindowDrag: ViewModifier {
    let fallback: (_ ended: Bool) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        } else {
            content.gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in fallback(false) }
                    .onEnded { _ in fallback(true) }
            )
        }
    }
}

private struct PanelSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct PinButton: View {
    let isPinned: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 12, weight: .semibold))
                .rotationEffect(.degrees(isPinned ? 0 : 45))
                .foregroundStyle(isPinned ? Palette.adapter : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isPinned ? Palette.adapter.opacity(0.16) : Color.primary.opacity(hovering ? 0.1 : 0.06))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isPinned ? "Открепить: панель снова будет закрываться от клика мимо" : "Закрепить поверх всех окон")
        .animation(.snappy(duration: 0.2), value: isPinned)
    }
}

// MARK: - Pieces

private struct StatusPill: View {
    let state: PowerSnapshot.State

    var body: some View {
        let (title, symbol, ink, fill) = content
        Label(title, systemImage: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill.opacity(0.18)))
    }

    private var content: (String, String, Color, Color) {
        switch state {
        case .charging: return ("Заряжается", "bolt.fill", Palette.chargeInk, Palette.charge)
        case .full: return ("Заряжена", "checkmark.circle.fill", Palette.chargeInk, Palette.charge)
        case .paused: return ("Зарядка на паузе", "pause.circle.fill", Palette.adapter, Palette.adapter)
        case .adapterTooWeak: return ("Адаптера не хватает", "exclamationmark.triangle.fill", Palette.drainInk, Palette.drain)
        case .onBattery: return ("От батареи", "bolt.slash.fill", Palette.drainInk, Palette.drain)
        }
    }
}

private struct BatteryGlyph: View {
    let percent: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.2)
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .fill(tint)
                    .frame(width: max(2, 19 * CGFloat(min(max(percent, 0), 100)) / 100))
                    .padding(2.2)
            }
            .frame(width: 25, height: 12.5)
            Capsule().fill(Color.primary.opacity(0.35)).frame(width: 1.8, height: 4.5)
        }
    }
}

// MARK: - Power flow: adapter → Mac → battery

private struct FlowDiagram: View {
    let snapshot: PowerSnapshot

    var body: some View {
        let s = snapshot
        let batteryColor: Color = s.batteryWatts > 0.3 ? Palette.charge : (s.batteryWatts < -0.3 ? Palette.drain : Palette.idle)
        let batteryDirection: FlowLink.Direction = s.batteryWatts > 0.3 ? .forward : (s.batteryWatts < -0.3 ? .backward : .none)

        HStack(alignment: .top, spacing: 0) {
            FlowNode(symbol: "powerplug.fill", title: "Адаптер",
                     value: s.isPluggedIn ? Format.watts(s.adapterWatts) + " W" : "—",
                     color: s.isPluggedIn ? Palette.adapter : Palette.idle)
            FlowLink(from: Palette.adapter, to: Palette.system,
                     direction: s.isPluggedIn ? .forward : .none, watts: s.adapterWatts)
                .frame(height: 56)
            FlowNode(symbol: "laptopcomputer", title: "Mac",
                     value: Format.watts(s.systemWatts) + " W", color: Palette.system)
            FlowLink(from: Palette.system, to: batteryColor,
                     direction: batteryDirection, watts: abs(s.batteryWatts))
                .frame(height: 56)
            FlowNode(symbol: batterySymbol(s.percent), title: "Батарея",
                     value: Format.watts(s.batteryWatts) + " W", color: batteryColor)
        }
    }

    private func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

private struct FlowNode: View {
    let symbol: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(LinearGradient(colors: [color.opacity(0.24), color.opacity(0.10)],
                                         startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.7), color.opacity(0.25)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1)
                Image(systemName: symbol)
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 56, height: 56)
            .shadow(color: color.opacity(0.28), radius: 9, y: 4)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 3)
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .frame(width: 72)
    }
}

/// A connector with light pulses running in the direction energy flows; faster pulses mean more watts.
/// Pulses are Core Animation layers, so the motion costs WattBar no CPU even when the panel is pinned.
private struct FlowLink: NSViewRepresentable {
    enum Direction { case forward, backward, none }

    let from: Color
    let to: Color
    let direction: Direction
    let watts: Double

    func makeNSView(context: Context) -> FlowLinkView { FlowLinkView() }

    func updateNSView(_ view: FlowLinkView, context: Context) {
        view.update(from: NSColor(from), to: NSColor(to), direction: direction, watts: watts)
    }
}

private final class FlowLinkView: NSView {
    private let line = CAGradientLayer()
    private let lineMask = CALayer()
    private let pulses = [CALayer(), CALayer()]
    private var from = NSColor.gray, to = NSColor.gray
    private var direction = FlowLink.Direction.none
    private var duration: CFTimeInterval = 0
    private var animatedWidth: CGFloat = 0

    private static let lineWidth: CGFloat = 3.5
    private static let pulseLength: CGFloat = 18

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        line.startPoint = CGPoint(x: 0, y: 0.5)
        line.endPoint = CGPoint(x: 1, y: 0.5)
        line.mask = lineMask
        lineMask.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(line)
        for pulse in pulses {
            pulse.cornerRadius = Self.lineWidth / 2
            pulse.shadowOffset = .zero
            pulse.shadowRadius = 4
            pulse.shadowOpacity = 1
            let core = CALayer()
            core.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
            core.cornerRadius = 0.75
            pulse.addSublayer(core)
            layer?.addSublayer(pulse)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(from: NSColor, to: NSColor, direction: FlowLink.Direction, watts: Double) {
        self.from = from
        self.to = to
        recolor()
        // Restart the motion only when it visibly changes, otherwise pulses would jump every second.
        let newDuration = 1 / (0.45 + min(watts, 140) / 140 * 1.1)
        if direction != self.direction || abs(newDuration - duration) / max(duration, 0.01) > 0.15 {
            self.direction = direction
            duration = newDuration
            restartAnimations()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let y = bounds.midY - Self.lineWidth / 2
        line.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.lineWidth)
        lineMask.frame = line.bounds
        lineMask.cornerRadius = Self.lineWidth / 2
        for pulse in pulses {
            pulse.bounds = CGRect(x: 0, y: 0, width: Self.pulseLength, height: Self.lineWidth)
            pulse.position.y = bounds.midY
            pulse.sublayers?.first?.frame = CGRect(x: 2, y: (Self.lineWidth - 1.5) / 2, width: Self.pulseLength - 4, height: 1.5)
        }
        CATransaction.commit()
        if bounds.width != animatedWidth { restartAnimations() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    private func recolor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let alpha: CGFloat = direction == .none ? 0.18 : 0.55
            line.colors = [from.withAlphaComponent(alpha).cgColor, to.withAlphaComponent(alpha).cgColor]
            let target = (direction == .backward ? from : to).cgColor
            for pulse in pulses {
                pulse.backgroundColor = target
                pulse.shadowColor = target
            }
        }
        CATransaction.commit()
    }

    private func restartAnimations() {
        animatedWidth = bounds.width
        recolor()
        for (index, pulse) in pulses.enumerated() {
            pulse.removeAllAnimations()
            pulse.isHidden = direction == .none || bounds.width < Self.pulseLength
            guard !pulse.isHidden else { continue }
            let start = Self.pulseLength / 2, end = bounds.width - Self.pulseLength / 2
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = direction == .forward ? start : end
            move.toValue = direction == .forward ? end : start
            move.duration = duration
            move.repeatCount = .infinity
            move.timeOffset = duration * Double(index) / Double(pulses.count)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.15, 0.85, 1]
            fade.duration = duration
            fade.repeatCount = .infinity
            fade.timeOffset = move.timeOffset
            pulse.add(move, forKey: "move")
            pulse.add(fade, forKey: "fade")
        }
    }
}

// MARK: - Consumption card with the 5-minute chart

struct CardBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.7))
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 6, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

// MARK: - Forecast: two chips under the flow diagram

private struct ForecastRow: View {
    let snapshot: PowerSnapshot

    struct Item {
        let icon: String
        let title: String
        let subtitle: String
        let color: Color
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                ForecastChip(item: item)
            }
        }
    }

    private var items: [Item] {
        let s = snapshot
        var items: [Item] = []
        switch s.state {
        case .charging:
            if let m = s.minutesTo80 {
                items.append(Item(icon: "clock", title: "80 %", subtitle: Format.eta(m), color: Palette.charge))
            }
            items.append(Item(icon: "bolt.fill", title: "100 %",
                              subtitle: s.minutesToFull.map(Format.eta) ?? "считается…", color: Palette.adapter))
        case .full, .paused:
            break // the pill already says it; below comes how long the battery alone would last
        case .onBattery, .adapterTooWeak:
            // With a weak adapter the battery drains by the difference, not by the whole load.
            let drain = s.state == .adapterTooWeak ? max(-s.batteryWatts, 0.1) : s.averageLoadWatts
            let scale = drain > 0 ? s.averageLoadWatts / drain : 1
            if let m = s.minutesOnBattery.map({ Int(Double($0) * scale) }) {
                items.append(Item(icon: "battery.50percent", title: Format.until(m),
                                  subtitle: "хватит на \(Format.duration(minutes: m))", color: Palette.drain))
            } else {
                items.append(Item(icon: "battery.50percent", title: "Считается…", subtitle: "пара секунд", color: Palette.drain))
            }
            if let m = s.minutesTo20.map({ Int(Double($0) * scale) }) {
                items.append(Item(icon: "exclamationmark.triangle", title: "20 %", subtitle: Format.eta(m), color: Palette.idle))
            }
        }
        // On the adapter: how long the battery would last if it were unplugged now.
        if s.isPluggedIn, s.state != .adapterTooWeak, items.count < 2, let m = s.minutesOnBattery {
            items.append(Item(icon: "powerplug", title: "Без зарядки",
                              subtitle: "на \(Format.duration(minutes: m)) · \(Format.until(m))", color: Palette.idle))
        }
        return items
    }
}

private struct ForecastChip: View {
    let item: ForecastRow.Item

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: item.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(item.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(item.color.opacity(0.13)))
    }
}

// MARK: - Login item

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled = SMAppService.mainApp.status == .enabled

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("WattBar: login item \(on ? "register" : "unregister") failed: \(error)")
        }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        isEnabled = SMAppService.mainApp.status == .enabled
    }
}
