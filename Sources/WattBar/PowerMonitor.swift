import CSMC
import Foundation
import IOKit

/// One reading of everything WattBar shows.
struct PowerSnapshot {
    enum State {
        case charging       // adapter on, battery takes energy
        case full           // adapter on, battery at 100 %
        case paused         // adapter on, macOS holds the charge (optimised charging, limit)
        case adapterTooWeak // adapter on, but the system also drains the battery
        case onBattery
    }

    var state: State = .onBattery
    var percent = 0
    /// Positive when energy flows into the battery, negative when the battery feeds the Mac.
    var batteryWatts = 0.0
    var adapterWatts = 0.0
    var systemWatts = 0.0
    var batteryVolts = 0.0
    var batteryAmps = 0.0
    var adapterRatedWatts: Int?
    var minutesToFull: Int?
    var minutesToEmpty: Int?
    var cycleCount: Int?
    var healthPercent: Int?
    var temperature: Double?
    var lowPowerMode = false

    // Forecast.
    var minutesTo80: Int?
    var minutesOnBattery: Int?
    var minutesTo20: Int?
    var averageLoadWatts = 0.0

    var isPluggedIn: Bool { state != .onBattery }
}

struct PowerSample: Identifiable, Equatable {
    let t: TimeInterval // seconds since 1970
    let watts: Double
    var id: TimeInterval { t }
}

/// Polls SMC (live watts) and AppleSmartBattery (state, battery info).
///
/// Every second while the panel is open, every 3 seconds while only the menu bar item is visible:
/// the digits there do not need more, and fewer wake-ups is what keeps WattBar out of the energy list.
@MainActor
final class PowerMonitor: ObservableObject {
    static let historySpan: TimeInterval = 300 // the "Сейчас" chart

    @Published private(set) var snapshot = PowerSnapshot()
    @Published private(set) var history: [PowerSample] = []

    /// Called after every reading; the status item redraws itself from here.
    var onUpdate: ((PowerSnapshot) -> Void)?

    private var timer: Timer?
    private var interval: TimeInterval = 3
    private var battery: io_service_t = 0
    private var smcAvailable = false
    private var recentBattery: [Double] = []
    private var recentSystem: [Double] = []
    private var recentAdapter: [Double] = []
    private var chargeAmpsAverage: Double?

    /// Adapter, cycles, health, temperature change rarely: read every 30 s or when the adapter comes or goes.
    private var slow = SlowInfo()
    private var slowReadAt = Date.distantPast
    private var wasPluggedIn: Bool?

    private struct SlowInfo {
        var adapterRatedWatts: Int?
        var cycleCount: Int?
        var healthPercent: Int?
        var temperature: Double?
    }

    init() {
        smcAvailable = smc_open()
        battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        sample()
        schedule()
    }

    deinit {
        if battery != 0 { IOObjectRelease(battery) }
    }

    /// The panel is open: live numbers every second. Closed: every 3 seconds.
    func setActive(_ active: Bool) {
        let wanted: TimeInterval = active ? 1 : 3
        guard wanted != interval else { return }
        interval = wanted
        if active { sample() }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = interval * 0.3 // lets macOS batch our wake-ups with others
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Menu bar values averaged over the last few readings so the digits do not flicker.
    var smoothedBatteryWatts: Double { average(recentBattery) }
    var smoothedSystemWatts: Double { average(recentSystem) }
    var smoothedAdapterWatts: Double { average(recentAdapter) }

    private func sample() {
        var s = PowerSnapshot()
        let plugged = bool("ExternalConnected")
        let charging = bool("IsCharging")
        let fullyCharged = bool("FullyCharged")

        let current = int("CurrentCapacity") ?? 0
        let maxCapacity = int("MaxCapacity") ?? 100
        s.percent = maxCapacity > 0 ? Int((Double(current) / Double(maxCapacity) * 100).rounded()) : current

        // Live power from SMC; AppleSmartBattery numbers lag by up to a minute.
        if smcAvailable, let system = smc("PSTR"), let input = smc("PDTR"), let batt = smc("SBAP") {
            s.systemWatts = system
            s.adapterWatts = plugged ? input : 0
            s.batteryWatts = -batt
            s.batteryVolts = smc("SBAV") ?? 0
            s.batteryAmps = -(smc("SBAC") ?? 0)
        } else {
            let volts = Double(int("Voltage") ?? 0) / 1000
            let amps = Double(int("Amperage") ?? 0) / 1000
            s.batteryVolts = volts
            s.batteryAmps = amps
            s.batteryWatts = volts * amps
            let telemetry = dict("PowerTelemetryData")
            s.adapterWatts = plugged ? Double(number(telemetry?["SystemPowerIn"]) ?? 0) / 1000 : 0
            s.systemWatts = plugged ? max(0, s.adapterWatts - s.batteryWatts) : max(0, -s.batteryWatts)
        }

        if !plugged {
            s.state = .onBattery
        } else if s.batteryWatts < -1 {
            s.state = .adapterTooWeak
        } else if charging && s.batteryWatts > 0.3 {
            s.state = .charging
        } else if fullyCharged || s.percent >= 100 {
            s.state = .full
        } else {
            s.state = .paused
        }

        if plugged != wasPluggedIn || Date().timeIntervalSince(slowReadAt) > 30 {
            readSlowInfo(plugged: plugged)
            wasPluggedIn = plugged
        }
        s.adapterRatedWatts = slow.adapterRatedWatts
        s.cycleCount = slow.cycleCount
        s.healthPercent = slow.healthPercent
        s.temperature = slow.temperature

        s.minutesToFull = validMinutes(int("AvgTimeToFull"))
        s.minutesToEmpty = validMinutes(int("AvgTimeToEmpty")) ?? (plugged ? nil : validMinutes(int("TimeRemaining")))
        s.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

        let window = interval < 2 ? 3 : 2
        push(&recentBattery, s.batteryWatts, limit: window)
        push(&recentSystem, s.systemWatts, limit: window)
        push(&recentAdapter, s.adapterWatts, limit: window)

        let now = Date().timeIntervalSince1970
        history.append(PowerSample(t: now, watts: s.systemWatts))
        if let first = history.firstIndex(where: { $0.t >= now - Self.historySpan }), first > 0 {
            history.removeFirst(first)
        }
        forecast(&s, rawCurrent: int("AppleRawCurrentCapacity"), rawMax: int("AppleRawMaxCapacity"))

        snapshot = s
        onUpdate?(s)
    }

    private func readSlowInfo(plugged: Bool) {
        slowReadAt = Date()
        slow = SlowInfo()
        if plugged, let adapter = dict("AdapterDetails") {
            slow.adapterRatedWatts = number(adapter["Watts"])
        }
        slow.cycleCount = int("CycleCount")
        if let raw = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity"), let design = int("DesignCapacity"), design > 0 {
            slow.healthPercent = min(100, Int((Double(raw) / Double(design) * 100).rounded()))
        }
        if let t = int("Temperature") { slow.temperature = Double(t) / 100 }
    }

    // MARK: - Forecast

    private func forecast(_ s: inout PowerSnapshot, rawCurrent: Int?, rawMax: Int?) {
        // Charging current averaged over ~20 s: it wobbles by an ampere from second to second.
        if s.state == .charging && s.batteryAmps > 0.05 {
            let weight = min(1, interval / 20)
            chargeAmpsAverage = chargeAmpsAverage.map { $0 + (s.batteryAmps - $0) * weight } ?? s.batteryAmps
        } else {
            chargeAmpsAverage = nil
        }

        // Up to 80 % a Li-ion pack charges at a near-constant current, so time = missing charge / current.
        // Above that macOS's own estimate is better: it knows how the current tapers off.
        if s.state == .charging, s.percent < 80, let current = rawCurrent, let full = rawMax, let amps = chargeAmpsAverage {
            let missing = max(0, 0.8 * Double(full) - Double(current))
            var minutes = Int((missing / 1000 / amps * 60).rounded())
            if let toFull = s.minutesToFull { minutes = min(minutes, toFull) }
            s.minutesTo80 = max(minutes, 1)
        }

        // On battery: energy left divided by the average load of the last minutes.
        s.averageLoadWatts = average(history.map(\.watts))
        guard let current = rawCurrent, s.batteryVolts > 5, s.averageLoadWatts > 0.5 else { return }
        let cells = max(1, (s.batteryVolts / 3.8).rounded())
        let meanVolts = (s.batteryVolts + cells * 3.4) / 2 // voltage sags towards empty
        s.minutesOnBattery = Int(Double(current) / 1000 * meanVolts / s.averageLoadWatts * 60)
        if let full = rawMax, s.percent > 20 {
            let toTwenty = max(0, Double(current) - 0.2 * Double(full)) / 1000 * meanVolts
            s.minutesTo20 = Int(toTwenty / s.averageLoadWatts * 60)
        }
    }

    // MARK: - Reading helpers

    private func smc(_ key: String) -> Double? {
        var value = 0.0
        return smc_read_number(key, &value) && value.isFinite ? value : nil
    }

    private func property(_ key: String) -> Any? {
        guard battery != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(battery, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func bool(_ key: String) -> Bool { (property(key) as? Bool) ?? false }
    private func int(_ key: String) -> Int? { number(property(key)) }
    private func dict(_ key: String) -> [String: Any]? { property(key) as? [String: Any] }

    /// IOKit keeps signed values as unsigned 64-bit numbers; this restores the sign.
    private func number(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber else { return nil }
        return Int(truncatingIfNeeded: n.int64Value)
    }

    private func validMinutes(_ minutes: Int?) -> Int? {
        guard let m = minutes, m > 0, m < 65535 else { return nil }
        return m
    }

    private func push(_ buffer: inout [Double], _ value: Double, limit: Int) {
        buffer.append(value)
        if buffer.count > limit { buffer.removeFirst(buffer.count - limit) }
    }

    private func average(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
