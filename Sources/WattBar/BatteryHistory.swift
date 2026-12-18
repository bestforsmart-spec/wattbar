import AppKit
import Foundation

/// One remembered battery level.
struct LevelPoint: Codable, Equatable {
    let t: Int    // seconds since 1970
    let p: Int    // percent
    let ac: Bool  // on the adapter
}

/// A 30-minute slot of the 24-hour chart.
struct LevelSlot: Identifiable, Equatable {
    let id: Int
    let start: Date
    let level: Double?  // nil: no data (the Mac was off or WattBar knew nothing yet)
    let onAdapter: Bool
    let charging: Bool
}

/// One day of the 10-day chart: how much of the battery was used while running on it.
struct UsageDay: Identifiable, Equatable {
    let id: Int
    let day: Date
    let usedPercent: Double?  // nil: no data that day
}

/// Battery level history for the "24 hours / 10 days" card.
///
/// macOS keeps its own history in /var/db/powerlog, which only root can read. WattBar records the
/// level itself while it runs and fills the past from `pmset -g log`, where every sleep and wake is
/// logged with the charge (about a week back).
@MainActor
final class BatteryHistory: ObservableObject {
    @Published private(set) var slots: [LevelSlot] = []
    @Published private(set) var days: [UsageDay] = []
    @Published private(set) var lastFull: Date?

    private static let keep: TimeInterval = 11 * 86_400
    private static let slot: TimeInterval = 30 * 60

    private var points: [LevelPoint] = []
    private var lastSaved = Date.distantPast
    private var lastImport = Date.distantPast
    private var nextRebuild = Date.distantPast
    private var visible = false
    private var dirty = true
    private let url: URL

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WattBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("level-history.json")
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([LevelPoint].self, from: data) {
            points = saved
        }
        importSystemLog()
        // Sleep and wake are logged while WattBar is suspended: pick them up after a wake,
        // but not more often than every 3 hours (reading the log costs pmset a second and a half).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastImport) > 3 * 3600 else { return }
                self.importSystemLog()
            }
        }
    }

    /// Charts are only worked out while the panel is on screen; a closed panel just collects points.
    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible && (dirty || Date() >= nextRebuild) { rebuild() }
    }

    /// Called with every reading; keeps a point when the level or the power source changes, or every 5 minutes.
    func record(_ s: PowerSnapshot) {
        let now = Int(Date().timeIntervalSince1970)
        if let last = points.last, last.p == s.percent, last.ac == s.isPluggedIn, now - last.t < 300 {
            if visible && Date() >= nextRebuild { rebuild() }
            return
        }
        points.append(LevelPoint(t: now, p: s.percent, ac: s.isPluggedIn))
        dirty = true
        if visible { rebuild() }
        if Date().timeIntervalSince(lastSaved) > 300 { save() }
    }

    func save() {
        let cutoff = Int(Date().timeIntervalSince1970 - Self.keep)
        points.removeAll { $0.t < cutoff }
        if let data = try? JSONEncoder().encode(points) { try? data.write(to: url, options: .atomic) }
        lastSaved = Date()
    }

    // MARK: - pmset log

    private func importSystemLog() {
        lastImport = Date()
        DispatchQueue.global(qos: .utility).async {
            let logged = Self.readPmsetLog()
            DispatchQueue.main.async { [weak self] in self?.merge(logged) }
        }
    }

    private func merge(_ logged: [LevelPoint]) {
        guard !logged.isEmpty else { return }
        // Our own points are denser and exact; log entries only fill what we did not see.
        let known = Set(points.map { $0.t / 120 })
        let fresh = logged.filter { !known.contains($0.t / 120) }
        guard !fresh.isEmpty else { return }
        points = (points + fresh).sorted { $0.t < $1.t }
        dirty = true
        if visible { rebuild() }
        save()
    }

    /// "2026-10-25 09:39:24 +0300 Wake ... Using AC (Charge:2%) 4 secs"
    private nonisolated static func readPmsetLog() -> [LevelPoint] {
        // The log is ~9 MB; grep keeps only the ~1 500 lines with a charge level, so WattBar never holds the rest.
        let pmset = Process(), grep = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["-g", "log"]
        grep.executableURL = URL(fileURLWithPath: "/usr/bin/grep")
        grep.arguments = ["-F", "(Charge:"]
        let between = Pipe(), output = Pipe()
        pmset.standardOutput = between
        pmset.standardError = FileHandle.nullDevice
        grep.standardInput = between
        grep.standardOutput = output
        guard (try? pmset.run()) != nil, (try? grep.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        pmset.waitUntilExit()
        grep.waitUntilExit()

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var result: [LevelPoint] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("(Charge:") {
            guard line.count > 25, let date = formatter.date(from: String(line.prefix(25))),
                  let open = line.range(of: "(Charge:"),
                  let close = line[open.upperBound...].firstIndex(of: "%"),
                  let percent = Int(line[open.upperBound..<close].trimmingCharacters(in: .whitespaces))
            else { continue }
            result.append(LevelPoint(t: Int(date.timeIntervalSince1970), p: percent, ac: line.contains("Using AC")))
        }
        return result
    }

    // MARK: - Charts

    private func rebuild() {
        dirty = false
        let now = Date()
        let calendar = Calendar.current

        // 24 hours: 48 slots ending with the current one.
        let currentStart = floor(now.timeIntervalSince1970 / Self.slot) * Self.slot
        var slots: [LevelSlot] = []
        for i in 0..<48 {
            let start = currentStart - Double(47 - i) * Self.slot
            let end = min(start + Self.slot, now.timeIntervalSince1970)
            let atStart = level(at: start), atEnd = level(at: end)
            let onAdapter = atEnd?.ac ?? false || adapterSeen(from: start, to: end)
            let charging = onAdapter && (atEnd?.level ?? 0) > (atStart?.level ?? 101) + 0.4
            slots.append(LevelSlot(id: i, start: Date(timeIntervalSince1970: start), level: atEnd?.level,
                                   onAdapter: atEnd == nil ? false : onAdapter, charging: charging))
        }
        self.slots = slots
        nextRebuild = Date(timeIntervalSince1970: currentStart + Self.slot)

        // 10 days: battery percent used per calendar day while running on the battery.
        let today = calendar.startOfDay(for: now)
        var used: [Date: Double] = [:]
        var seen: Set<Date> = []
        for (a, b) in zip(points, points.dropFirst()) {
            seen.insert(calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(b.t))))
            guard !a.ac, b.p < a.p, b.t - a.t < 12 * 3600 else { continue }
            used[calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(b.t))), default: 0] += Double(a.p - b.p)
        }
        if let first = points.first { seen.insert(calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(first.t)))) }
        days = (0..<10).compactMap { i in
            guard let day = calendar.date(byAdding: .day, value: i - 9, to: today) else { return nil }
            return UsageDay(id: i, day: day, usedPercent: seen.contains(day) ? used[day] ?? 0 : nil)
        }

        // When the battery last reached 100 %. If nothing was recorded in between, estimate it from the
        // charging curve: the first point at 100 % may be hours after the battery actually got full.
        lastFull = nil
        for i in points.indices.reversed() where points[i].p >= 100 && (i == 0 || points[i - 1].p < 100) {
            var reached = points[i].t
            if i > 0, points[i - 1].ac, points[i].ac {
                reached = min(reached, points[i - 1].t + Int(Self.minutesToFull(from: Double(points[i - 1].p)) * 60))
            }
            lastFull = Date(timeIntervalSince1970: TimeInterval(reached))
            break
        }
    }

    /// The level at a moment, from the points around it.
    private func level(at time: TimeInterval) -> (level: Double, ac: Bool)? {
        let t = Int(time)
        guard let i = lastIndex(atOrBefore: t) else { return nil }
        let a = points[i]
        guard i + 1 < points.count else {
            // After the newest point: WattBar records at least every 5 minutes while it runs.
            return t - a.t <= 1200 ? (Double(a.p), a.ac) : nil
        }
        let b = points[i + 1]
        if b.t - a.t > 12 * 3600 { return t - a.t <= 1800 ? (Double(a.p), a.ac) : nil } // the Mac was off
        return (estimate(from: a, to: b, at: t), a.ac)
    }

    /// Between two known points. On the adapter the battery charges fast up to 80 % and slowly after,
    /// so a straight line would smear a 40-minute charge over the whole gap.
    private static let fastCharge = 1.3  // % per minute up to 80 %
    private static let slowCharge = 0.45 // % per minute after

    private static func minutesToFull(from level: Double) -> Double {
        level < 80 ? (80 - level) / fastCharge + 20 / slowCharge : (100 - level) / slowCharge
    }

    private func estimate(from a: LevelPoint, to b: LevelPoint, at t: Int) -> Double {
        let start = Double(a.p), target = Double(b.p)
        if a.ac && b.ac && b.p > a.p {
            let minutes = Double(t - a.t) / 60
            let toEighty = max(0, (80 - start) / Self.fastCharge)
            let level = minutes <= toEighty
                ? start + Self.fastCharge * minutes
                : max(start, 80) + Self.slowCharge * (minutes - toEighty)
            return min(level, target, 100)
        }
        let span = Double(b.t - a.t)
        return span > 0 ? start + (target - start) * Double(t - a.t) / span : start
    }

    private func adapterSeen(from start: TimeInterval, to end: TimeInterval) -> Bool {
        var i = (lastIndex(atOrBefore: Int(start) - 1) ?? -1) + 1
        while i < points.count, Double(points[i].t) < end {
            if points[i].ac { return true }
            i += 1
        }
        return false
    }

    /// Binary search: points are kept sorted by time.
    private func lastIndex(atOrBefore t: Int) -> Int? {
        var low = 0, high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].t <= t { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }
}
