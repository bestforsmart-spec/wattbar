import SwiftUI

enum ChartRange: String {
    case now, day, tenDays
}

/// System power over three time ranges, with the original battery charts available on the long ranges.
struct ChartsCard: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var history: BatteryHistory
    @ObservedObject var powerHistory: PowerHistory
    @AppStorage("chartRange") private var range: ChartRange = .day
    @AppStorage("showBatteryHistory") private var showBatteryHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PillPicker(options: [(.now, "Сейчас"), (.day, "24 часа"), (.tenDays, "10 дней")], selection: $range)
            HStack(spacing: 6) {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                if range != .now {
                    Button(showBatteryHistory ? "Ватты" : "Заряд") { showBatteryHistory.toggle() }
                        .controlSize(.small)
                        .help(showBatteryHistory ? "Показать потребление Mac" : "Показать историю аккумулятора")
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                if !showsBattery {
                    Spacer()
                    Text("\(Format.watts(monitor.snapshot.systemWatts, decimals: 1)) W")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .monospacedDigit()
                }
            }
            chart.frame(height: 124)
        }
        .padding(14)
        .modifier(CardBackground())
    }

    private var showsBattery: Bool { range != .now && showBatteryHistory }

    private var series: PowerSeries? { range == .day ? powerHistory.day : powerHistory.tenDays }

    @ViewBuilder private var chart: some View {
        // The panel refreshes each second; historical charts only redraw when their data changes.
        if range == .now {
            Sparkline(runs: [monitor.history])
        } else if showsBattery {
            if range == .day {
                LevelChart(slots: history.slots).equatable()
            } else {
                UsageChart(days: history.days).equatable()
            }
        } else if let series {
            Sparkline(runs: series.runs, domain: series.domain, labelDates: range == .tenDays)
                .equatable()
        }
    }

    private var title: String {
        guard showsBattery else { return "Потребление Mac" }
        return range == .day ? "Уровень заряда" : "Использование аккумулятора"
    }

    private var caption: String {
        if showsBattery { return batteryCaption }
        if range == .now {
            let values = monitor.history.map(\.watts)
            guard values.count > 1, let minimum = values.min(), let maximum = values.max() else {
                return "За последние 5 минут"
            }
            let stats = PowerStatistics(minimum: minimum, mean: values.reduce(0, +) / Double(values.count), maximum: maximum)
            return powerCaption(stats, period: "5 минут")
        }
        guard let stats = series?.statistics else { return "История мощности пока пуста" }
        return powerCaption(stats, period: range == .day ? "24 ч" : "10 дн")
    }

    private func powerCaption(_ stats: PowerStatistics, period: String) -> String {
        "\(period) · мин \(Format.watts(stats.minimum)) · сред \(Format.watts(stats.mean)) · макс \(Format.watts(stats.maximum)) W"
    }

    private var batteryCaption: String {
        if range == .day {
            if let full = history.lastFull { return "Полностью заряжен · \(Format.relative(full))" }
            return history.slots.contains { $0.level != nil } ? "За сутки ни разу не заряжен до 100 %" : "История копится: первые данные через пару минут"
        }
        let used = history.days.compactMap(\.usedPercent)
        guard !used.isEmpty else { return "История копится" }
        let average = Int((used.reduce(0, +) / Double(used.count)).rounded())
        let today = history.days.last?.usedPercent.map { " · сегодня \(Int($0.rounded())) %" } ?? ""
        return "В среднем \(average) % в день\(today)"
    }
}

/// The live and historical power charts share a line and fill. A fixed domain leaves missing history blank.
private struct Sparkline: View, Equatable {
    let runs: [[PowerSample]]
    var domain: ClosedRange<TimeInterval>? = nil
    var labelDates = false

    var body: some View {
        Canvas { context, size in
            let layout = ChartLayout(size: size, stripHeight: 0)
            let plot = domain == nil ? CGRect(origin: .zero, size: size) : layout.plot
            let peak = runs.joined().map(\.watts).max() ?? 0
            let headroom = max(10, peak * 1.15)
            let top = domain == nil ? headroom : (headroom / 10).rounded(.up) * 10
            if let domain { drawAxes(in: &context, layout: layout, domain: domain, top: top) }
            guard let start = domain?.lowerBound ?? runs.first?.first?.t,
                  let end = domain?.upperBound ?? runs.last?.last?.t else { return }

            let span = max(end - start, 1)
            var line = Path(), fill = Path(), dots = Path()
            for (index, run) in runs.enumerated() {
                let points = run.map { sample in
                    CGPoint(x: plot.minX + 3 + CGFloat((sample.t - start) / span) * (plot.width - 6),
                            y: plot.maxY - CGFloat(sample.watts / top) * plot.height)
                }
                guard let first = points.first, let last = points.last else { continue }
                var curve = Self.curve(points)
                line.addPath(curve)
                curve.addLine(to: CGPoint(x: last.x, y: plot.maxY))
                curve.addLine(to: CGPoint(x: first.x, y: plot.maxY))
                curve.closeSubpath()
                fill.addPath(curve)
                if points.count == 1 || index == runs.count - 1 {
                    let radius: CGFloat = index == runs.count - 1 ? 3 : 2
                    dots.addEllipse(in: CGRect(x: last.x - radius, y: last.y - radius, width: radius * 2, height: radius * 2))
                }
            }
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [Palette.system.opacity(0.38), Palette.system.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)
            ))
            context.stroke(line, with: .color(Palette.system), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            context.fill(dots, with: .color(Palette.system))
        }
        .accessibilityHidden(true)
    }

    private func drawAxes(in context: inout GraphicsContext, layout: ChartLayout, domain: ClosedRange<TimeInterval>, top: Double) {
        layout.drawGrid(in: &context, labels: ["\(Format.watts(top)) W", "\(Format.watts(top / 2)) W", "0 W"])
        let locale = Locale(identifier: "ru_RU")
        let style = labelDates ? Date.FormatStyle().day(.twoDigits).month(.twoDigits).locale(locale)
            : Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale)
        for index in 0...4 {
            let progress = Double(index) / 4
            let time = domain.lowerBound + (domain.upperBound - domain.lowerBound) * progress
            let x = layout.plot.minX + CGFloat(progress) * layout.plot.width
            layout.drawVLine(in: &context, x: x)
            layout.drawXLabel(in: &context, Date(timeIntervalSince1970: time).formatted(style), x: x, margin: 16)
        }
    }

    private static func curve(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.move(to: first)
            for (previous, next) in zip(points, points.dropFirst()) {
                let middle = CGPoint(x: (previous.x + next.x) / 2, y: (previous.y + next.y) / 2)
                path.addQuadCurve(to: middle, control: previous)
            }
            path.addLine(to: last)
        }
    }
}

/// Two or more options in a rounded track, the selected one raised. Same look as the energy mode switch.
struct PillPicker<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.ink : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.1), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
        .animation(.snappy(duration: 0.25), value: selection)
    }
}

// MARK: - 24 hours: level in 30-minute bars

private struct LevelChart: View, Equatable {
    let slots: [LevelSlot]
    @Environment(\.colorScheme) private var scheme

    static func == (a: LevelChart, b: LevelChart) -> Bool { a.slots == b.slots }

    var body: some View {
        Canvas { ctx, size in
            let layout = ChartLayout(size: size, stripHeight: 10)
            layout.drawGrid(in: &ctx, labels: ["100 %", "50 %", "0 %"])

            let step = layout.plot.width / CGFloat(max(slots.count, 1))
            let barWidth = max(1, step - 1.6)

            // Pale band behind the bars while the adapter was connected.
            for run in runs(where: \.onAdapter) {
                let band = CGRect(x: layout.plot.minX + CGFloat(run.lowerBound) * step - 0.6, y: layout.plot.minY - 2,
                                  width: CGFloat(run.count) * step, height: layout.plot.height + 2)
                ctx.fill(Path(roundedRect: band, cornerRadius: 3), with: .color(Palette.charge.opacity(scheme == .dark ? 0.12 : 0.10)))
            }

            for (index, slot) in slots.enumerated() {
                guard let level = slot.level else { continue }
                let height = max(2, layout.plot.height * CGFloat(level) / 100)
                let bar = CGRect(x: layout.plot.minX + CGFloat(index) * step, y: layout.plot.maxY - height, width: barWidth, height: height)
                ctx.fill(Path(roundedRect: bar, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2)),
                         with: .color(level <= 20 ? Palette.critical : Palette.charge))
            }

            // Charging: a thin line under the bars with small bolts on it.
            let stripY = layout.plot.maxY + 6
            var bolt = ctx.resolve(Image(systemName: "bolt.fill"))
            bolt.shading = .color(Palette.charge)
            for run in runs(where: \.charging) {
                let x0 = layout.plot.minX + CGFloat(run.lowerBound) * step
                let x1 = layout.plot.minX + CGFloat(run.upperBound) * step - 1
                var line = Path()
                line.move(to: CGPoint(x: x0, y: stripY))
                line.addLine(to: CGPoint(x: x1, y: stripY))
                ctx.stroke(line, with: .color(Palette.charge.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                let count = max(1, Int((x1 - x0) / 34))
                for k in 0..<count {
                    let x = x0 + (x1 - x0) * (CGFloat(k) + 0.5) / CGFloat(count)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 5, y: stripY - 5, width: 10, height: 10)),
                             with: .color(scheme == .dark ? Color(white: 0.17) : .white))
                    ctx.draw(bolt, in: CGRect(x: x - 3.5, y: stripY - 5, width: 7, height: 10))
                }
            }

            // Hours under the chart every 3 hours.
            let calendar = Calendar.current
            for (index, slot) in slots.enumerated() {
                let c = calendar.dateComponents([.hour, .minute], from: slot.start)
                guard c.minute == 0, let hour = c.hour, hour % 3 == 0 else { continue }
                let x = layout.plot.minX + CGFloat(index) * step
                layout.drawVLine(in: &ctx, x: x)
                layout.drawXLabel(in: &ctx, String(format: "%02d", hour), x: x + barWidth / 2)
            }
        }
    }

    private func runs(where flag: KeyPath<LevelSlot, Bool>) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int?
        for (index, slot) in slots.enumerated() {
            if slot[keyPath: flag] {
                if start == nil { start = index }
            } else if let s = start {
                result.append(s..<index)
                start = nil
            }
        }
        if let s = start { result.append(s..<slots.count) }
        return result
    }
}

// MARK: - 10 days: battery used per day

private struct UsageChart: View, Equatable {
    let days: [UsageDay]

    var body: some View {
        Canvas { ctx, size in
            let layout = ChartLayout(size: size, stripHeight: 4, labelLines: 2)
            let peak = days.compactMap(\.usedPercent).max() ?? 0
            let scale = max(100, (peak / 50).rounded(.up) * 50) // 100 %, 150 %, 200 %…
            layout.drawGrid(in: &ctx, labels: ["\(Int(scale)) %", "\(Int(scale / 2)) %", "0 %"])

            let step = layout.plot.width / CGFloat(max(days.count, 1))
            let barWidth = min(18, step * 0.56)
            let calendar = Calendar.current
            for (index, day) in days.enumerated() {
                let centerX = layout.plot.minX + step * (CGFloat(index) + 0.5)
                layout.drawVLine(in: &ctx, x: layout.plot.minX + step * CGFloat(index))
                if let used = day.usedPercent {
                    let height = max(3, layout.plot.height * CGFloat(used / scale))
                    let bar = CGRect(x: centerX - barWidth / 2, y: layout.plot.maxY - height, width: barWidth, height: height)
                    let isToday = index == days.count - 1
                    ctx.fill(Path(roundedRect: bar, cornerSize: CGSize(width: 5, height: 5)),
                             with: .color(Palette.adapter.opacity(isToday ? 1 : 0.55)))
                } else {
                    var dash = Path()
                    dash.move(to: CGPoint(x: centerX - barWidth / 2, y: layout.plot.maxY - 1))
                    dash.addLine(to: CGPoint(x: centerX + barWidth / 2, y: layout.plot.maxY - 1))
                    ctx.stroke(dash, with: .color(.primary.opacity(0.18)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                layout.drawXLabel(in: &ctx, "\(calendar.component(.day, from: day.day))", x: centerX, below: index == 0
                    ? day.day.formatted(.dateTime.month(.abbreviated).locale(Locale(identifier: "ru_RU"))) : nil)
            }
        }
    }
}

/// Shared chart geometry: plot on the left, value labels on the right, time labels below.
private struct ChartLayout {
    let size: CGSize
    let plot: CGRect
    private let labelTop: CGFloat

    init(size: CGSize, stripHeight: CGFloat, labelLines: CGFloat = 1) {
        self.size = size
        labelTop = size.height - 4 - 12 * labelLines
        plot = CGRect(x: 0, y: 6, width: size.width - 38, height: labelTop - 6 - stripHeight)
    }

    private static let label = Color.primary.opacity(0.45)

    func drawGrid(in ctx: inout GraphicsContext, labels: [String]) {
        for (index, text) in labels.enumerated() {
            let y = plot.minY + plot.height * CGFloat(index) / CGFloat(max(labels.count - 1, 1))
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.stroke(line, with: .color(.primary.opacity(0.1)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            ctx.draw(Text(text).font(.system(size: 10)).foregroundColor(Self.label),
                     at: CGPoint(x: plot.maxX + 7, y: y), anchor: .leading)
        }
    }

    func drawVLine(in ctx: inout GraphicsContext, x: CGFloat) {
        var line = Path()
        line.move(to: CGPoint(x: x, y: plot.minY))
        line.addLine(to: CGPoint(x: x, y: plot.maxY))
        ctx.stroke(line, with: .color(.primary.opacity(0.07)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
    }

    func drawXLabel(in ctx: inout GraphicsContext, _ text: String, x: CGFloat, below: String? = nil, margin: CGFloat = 7) {
        let x = min(max(x, plot.minX + margin), plot.maxX - margin)
        ctx.draw(Text(text).font(.system(size: 10)).monospacedDigit().foregroundColor(Self.label),
                 at: CGPoint(x: x, y: labelTop + 8), anchor: .center)
        if let below {
            ctx.draw(Text(below).font(.system(size: 9)).foregroundColor(Self.label),
                     at: CGPoint(x: x, y: labelTop + 20), anchor: .center)
        }
    }
}
