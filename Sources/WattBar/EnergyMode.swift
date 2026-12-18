import AppKit
import SwiftUI

/// macOS energy mode, as in System Settings → Battery. `pmset` keeps one per power source.
enum EnergyMode: Int, CaseIterable, Identifiable {
    case automatic = 0, low = 1, high = 2

    /// Left to right in the switch.
    static let ordered: [EnergyMode] = [.low, .automatic, .high]

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .low: return "Экономный"
        case .automatic: return "Авто"
        case .high: return "Мощный"
        }
    }

    var symbol: String {
        switch self {
        case .low: return "leaf.fill"
        case .automatic: return "gauge.with.dots.needle.50percent"
        case .high: return "flame.fill"
        }
    }

    var color: Color {
        switch self {
        case .low: return Palette.charge
        case .automatic: return Palette.adapter
        case .high: return Palette.drain
        }
    }
}

/// Reads the energy mode with `pmset -g custom` and changes it with `pmset -b|-c powermode N`.
///
/// Changing it needs root. WattBar first tries `sudo -n` (works once the user has let it remember the
/// permission); otherwise it asks once: remember (a sudoers rule limited to exactly these pmset commands)
/// or run just this time with the administrator password.
@MainActor
final class EnergyModeController: ObservableObject {
    @Published private(set) var battery: EnergyMode?
    @Published private(set) var adapter: EnergyMode?
    @Published private(set) var supportsHigh = false

    private static let sudoersPath = "/etc/sudoers.d/wattbar"

    init() {
        refresh()
        // Low Power Mode switched elsewhere (System Settings, Control Center): show it here too.
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func mode(pluggedIn: Bool) -> EnergyMode? { pluggedIn ? adapter : battery }

    func refresh() {
        guard let output = Self.run("/usr/bin/pmset", ["-g", "custom"])?.output else { return }
        var section = ""
        var battery: EnergyMode?, adapter: EnergyMode?
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix("Power:") { section = trimmed; continue }
            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[0] == "powermode", let value = Int(parts[1]) else { continue }
            if section.hasPrefix("Battery") { battery = EnergyMode(rawValue: value) }
            if section.hasPrefix("AC") { adapter = EnergyMode(rawValue: value) }
        }
        self.battery = battery
        self.adapter = adapter
        let capabilities = Self.run("/usr/bin/pmset", ["-g", "cap"])?.output ?? ""
        supportsHigh = capabilities.contains("highpowermode")
    }

    /// Sets the mode for the power source the Mac runs on right now.
    func set(_ mode: EnergyMode, pluggedIn: Bool) {
        guard mode != self.mode(pluggedIn: pluggedIn) else { return }
        let command = ["/usr/bin/pmset", pluggedIn ? "-c" : "-b", "powermode", "\(mode.rawValue)"]
        if Self.run("/usr/bin/sudo", ["-n"] + command)?.status == 0 {
            refresh()
            return
        }
        askAndRun(command)
        refresh()
    }

    // MARK: - Administrator rights

    private func askAndRun(_ command: [String]) {
        let alert = NSAlert()
        alert.messageText = "Нужен пароль администратора"
        alert.informativeText = """
        Режим энергопотребления в macOS меняет только администратор. \
        WattBar может запомнить разрешение: пароль спросится один раз, \
        и приложению будет доступна только команда pmset powermode.
        """
        alert.addButton(withTitle: "Запомнить")
        alert.addButton(withTitle: "Только сейчас")
        alert.addButton(withTitle: "Отмена")
        NSApp.activate()
        let shell = command.joined(separator: " ")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let rule = sudoersRule() else { return runAsAdmin(shell) }
            // Checked by visudo before it lands in sudoers.d, so a broken file can never lock sudo out.
            runAsAdmin("""
            f=$(/usr/bin/mktemp /tmp/wattbar.XXXXXX) && \
            /bin/echo '\(rule)' > "$f" && \
            /usr/sbin/visudo -cf "$f" >/dev/null && \
            /usr/bin/install -m 0440 -o root -g wheel "$f" \(Self.sudoersPath); \
            /bin/rm -f "$f"; \(shell)
            """)
        case .alertSecondButtonReturn:
            runAsAdmin(shell)
        default:
            break
        }
    }

    /// Only these nine commands, nothing else, for the current user.
    private func sudoersRule() -> String? {
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        let commands = ["-a", "-b", "-c"].map { "/usr/bin/pmset \($0) powermode [012]" }.joined(separator: ", ")
        return "\(user) ALL=(root) NOPASSWD: \(commands)"
    }

    private func runAsAdmin(_ shell: String) {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        // -128: the user pressed Cancel in the password dialog.
        if let error, (error[NSAppleScript.errorNumber] as? Int) != -128 {
            let alert = NSAlert()
            alert.messageText = "Не получилось сменить режим"
            alert.informativeText = error[NSAppleScript.errorMessage] as? String ?? "Неизвестная ошибка"
            alert.runModal()
        }
    }

    private static func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Three-way switch: Экономный · Авто · Мощный, for the power source in use.
struct EnergyModePicker: View {
    @ObservedObject var energy: EnergyModeController
    let pluggedIn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let current = energy.mode(pluggedIn: pluggedIn)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Режим энергопотребления")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(pluggedIn ? "от адаптера" : "от батареи")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 3) {
                ForEach(EnergyMode.ordered) { mode in
                    segment(mode, selected: mode == current)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
            .animation(.snappy(duration: 0.25), value: current)
        }
    }

    private func segment(_ mode: EnergyMode, selected: Bool) -> some View {
        let available = mode != .high || energy.supportsHigh
        return Button { energy.set(mode, pluggedIn: pluggedIn) } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(mode.color)
                Text(mode.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Palette.ink : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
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
        .disabled(!available)
        .opacity(available ? 1 : 0.4)
        .help(available ? "" : "Этот Mac не поддерживает мощный режим")
    }
}
