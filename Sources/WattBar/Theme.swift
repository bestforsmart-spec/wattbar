import AppKit
import SwiftUI

/// Palette from the Codex mockup (design/mockup.png).
enum Palette {
    static let charge = Color(light: 0x2CCC74, dark: 0x34D97E)
    static let chargeInk = Color(light: 0x14894B, dark: 0x4BE08F)
    static let adapter = Color(light: 0x0F71FA, dark: 0x3D8BFF)
    static let system = Color(light: 0x7C5CFF, dark: 0x9A82FF)
    static let drain = Color(light: 0xFF8A00, dark: 0xFF9F0A)
    static let drainInk = Color(light: 0xC25E00, dark: 0xFFB340)
    static let critical = Color(light: 0xFF3B30, dark: 0xFF453A)
    static let idle = Color(light: 0x8E8E93, dark: 0x98989D)
    /// Solid text for big numbers: `.primary` turns greyish on the popover's vibrant material.
    static let ink = Color(light: 0x111114, dark: 0xF5F5F7)
    /// Under-layer for the panel: Tahoe's popover glass is too clear to read over busy windows.
    static let panel = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x1C1C1E).withAlphaComponent(0.72)
            : NSColor.white.withAlphaComponent(0.62)
    })

    static let chargeNS = NSColor(Palette.charge)
    static let drainNS = NSColor(Palette.drain)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum Format {
    private static let ru = Locale(identifier: "ru_RU")

    /// "22,4" for small values, "102" once the decimals stop mattering.
    static func watts(_ value: Double, decimals: Int? = nil) -> String {
        let v = abs(value)
        let digits = decimals ?? (v < 9.95 ? 1 : 0) // 9.96 should read "10", not "10,0"
        return v.formatted(.number.precision(.fractionLength(digits)).locale(ru))
    }

    static func number(_ value: Double, decimals: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).locale(ru))
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = ru
        f.dateFormat = "HH:mm"
        return f
    }()

    /// "в 11:52", "завтра в 01:20"
    static func at(minutesFromNow minutes: Int) -> String {
        let (day, time) = clock(minutes)
        return day.map { "\($0) в \(time)" } ?? "в \(time)"
    }

    /// "до 18:40", "до завтра, 01:20"
    static func until(_ minutes: Int) -> String {
        let (day, time) = clock(minutes)
        return day.map { "до \($0), \(time)" } ?? "до \(time)"
    }

    /// "сегодня, 10:35", "вчера, 22:10", "23 окт., 22:10"
    static func relative(_ date: Date) -> String {
        let time = clockFormatter.string(from: date)
        if Calendar.current.isDateInToday(date) { return "сегодня, \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "вчера, \(time)" }
        return "\(date.formatted(.dateTime.day().month(.abbreviated).locale(ru))), \(time)"
    }

    /// "12 мин · в 11:52"
    static func eta(_ minutes: Int) -> String {
        "\(duration(minutes: minutes)) · \(at(minutesFromNow: minutes))"
    }

    private static func clock(_ minutes: Int) -> (day: String?, time: String) {
        let date = Date().addingTimeInterval(TimeInterval(minutes) * 60)
        let time = clockFormatter.string(from: date)
        if Calendar.current.isDateInToday(date) { return (nil, time) }
        if Calendar.current.isDateInTomorrow(date) { return ("завтра", time) }
        return (date.formatted(.dateTime.day().month(.abbreviated).locale(ru)), time)
    }

    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) мин" }
        return m == 0 ? "\(h) ч" : "\(h) ч \(m) мин"
    }

    /// "цикл", "цикла", "циклов"
    static func cycleWord(_ n: Int) -> String {
        let mod10 = n % 10, mod100 = n % 100
        if mod10 == 1 && mod100 != 11 { return "цикл" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "цикла" }
        return "циклов"
    }
}
