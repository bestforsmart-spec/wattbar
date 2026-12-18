import AppKit
import ServiceManagement
import SwiftUI

/// What the number in the menu bar means. Chosen from the right-click menu.
enum MenuBarMode: String, CaseIterable {
    case charging, adapter, system

    var title: String {
        switch self {
        case .charging: return "Мощность зарядки батареи"
        case .adapter: return "Мощность от адаптера"
        case .system: return "Потребление Mac"
        }
    }
}

@MainActor
final class StatusItemController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let monitor = PowerMonitor()
    private let energy = EnergyModeController()
    private let history = BatteryHistory()
    private let powerHistory = PowerHistory()
    private let login = LoginItem()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var lastContent: MenuBarIcon.Content?
    private let defaults = UserDefaults.standard

    /// Monitors that close the unpinned panel on a click elsewhere or Esc.
    private var dismissMonitors: [Any] = []
    private var pinnedPanel: PinnedPanel?
    private var dragOffset: NSPoint?
    private let darkForScreenshots = CommandLine.arguments.contains("--dark")

    private var mode: MenuBarMode {
        get { MenuBarMode(rawValue: defaults.string(forKey: "menuBarMode") ?? "") ?? .charging }
        set { defaults.set(newValue.rawValue, forKey: "menuBarMode") }
    }

    /// Pinned: the panel floats above all windows and stays until the menu bar icon or the pin hides it.
    private var isPinned: Bool {
        get { defaults.bool(forKey: "pinned") }
        set { defaults.set(newValue, forKey: "pinned") }
    }

    override init() {
        super.init()
        defaults.register(defaults: ["showWatts": true, "showPercent": true])
        // Closing is handled by dismissMonitors: `.transient` misses clicks while WattBar is not
        // the active app and reopens the panel when its own icon is clicked.
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
        if darkForScreenshots { popover.appearance = NSAppearance(named: .darkAqua) }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
        monitor.onUpdate = { [weak self] snapshot in
            guard let self else { return }
            self.render(snapshot)
            self.history.record(snapshot)
            if let sample = self.monitor.history.last { self.powerHistory.record(sample) }
        }
        render(monitor.snapshot)
        if let sample = monitor.history.last { powerHistory.record(sample) }

        // WattBar replaces the system battery item, so it should come back after a restart.
        // Done once; the switch in the panel turns it off.
        if !defaults.bool(forKey: "didSetUpLoginItem") {
            defaults.set(true, forKey: "didSetUpLoginItem")
            try? SMAppService.mainApp.register()
        }

        // A panel pinned when WattBar quit comes back where it was.
        // `open WattBar.app --args --show [--dark]` opens the panel right away (handy for screenshots).
        let reopenPinned = isPinned && defaults.bool(forKey: "pinnedVisible")
        if reopenPinned || CommandLine.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showPanel() }
        }
    }

    // MARK: Menu bar item

    private func render(_ s: PowerSnapshot) {
        guard let button = statusItem.button else { return }
        // The menu bar turns light or dark with the wallpaper; the appearance is part of the content,
        // so the item is redrawn within a second of the switch.
        var content = MenuBarIcon.Content(percent: s.percent, showPercent: defaults.bool(forKey: "showPercent"),
                                          fill: fill(for: s), appearance: button.effectiveAppearance.name)

        switch s.state {
        case .charging:
            content.symbol = "bolt.fill"
            content.symbolTint = MenuBarIcon.color(for: .charging)
        case .adapterTooWeak:
            content.symbol = "bolt.fill"
            content.symbolTint = MenuBarIcon.color(for: .low)
        case .full, .paused:
            content.symbol = "powerplug.fill"
        case .onBattery:
            content.symbol = nil
        }

        if defaults.bool(forKey: "showWatts") {
            switch mode {
            case .charging:
                switch s.state {
                case .charging: content.text = "\(Format.watts(monitor.smoothedBatteryWatts, decimals: 0)) W"
                case .full, .paused: content.text = "0 W"
                case .adapterTooWeak, .onBattery: content.text = "−\(Format.watts(monitor.smoothedBatteryWatts, decimals: 0)) W"
                }
            case .adapter:
                content.text = s.isPluggedIn ? "\(Format.watts(monitor.smoothedAdapterWatts, decimals: 0)) W" : "0 W"
            case .system:
                content.text = "\(Format.watts(monitor.smoothedSystemWatts, decimals: 0)) W"
            }
        }

        let tip = tooltip(s)
        if button.toolTip != tip { button.toolTip = tip }
        guard content != lastContent else { return }
        lastContent = content
        button.image = MenuBarIcon.image(content, appearance: button.effectiveAppearance,
                                         scale: button.window?.backingScaleFactor ?? 2)
        button.setAccessibilityLabel("Заряд \(s.percent) %" + (content.text.map { ", \($0)" } ?? ""))
    }

    private func fill(for s: PowerSnapshot) -> MenuBarIcon.Fill {
        if s.lowPowerMode { return .lowPower }
        if s.state == .charging { return .charging }
        if !s.isPluggedIn && s.percent <= 10 { return .critical }
        if !s.isPluggedIn && s.percent <= 20 { return .low }
        return .normal
    }

    private func tooltip(_ s: PowerSnapshot) -> String {
        switch s.state {
        case .charging:
            var parts = ["\(s.percent) %"]
            if let m = s.minutesTo80 { parts.append("80 % \(Format.at(minutesFromNow: m))") }
            parts.append(s.minutesToFull.map { "100 % \(Format.at(minutesFromNow: $0))" } ?? "до полного считается…")
            return parts.joined(separator: " · ")
        case .full: return "\(s.percent) % · батарея заряжена"
        case .paused: return "\(s.percent) % · зарядка на паузе"
        case .adapterTooWeak, .onBattery:
            let left = s.minutesOnBattery ?? s.minutesToEmpty
            return "\(s.percent) % · " + (left.map { "хватит \(Format.until($0)) (\(Format.duration(minutes: $0)))" } ?? "считается…")
        }
    }

    // MARK: Clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else if popover.isShown || pinnedPanel != nil {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        history.save()
        powerHistory.save()
    }

    /// Opening WattBar again from Finder, Spotlight or `open` shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private func showPanel() {
        if isPinned { showPinnedPanel() } else { showPopover() }
    }

    private func hidePanel() {
        if popover.isShown { popover.performClose(nil) }
        if pinnedPanel != nil { hidePinnedPanel() }
    }

    // MARK: Popover (unpinned)

    private func showPopover() {
        guard !popover.isShown, let button = statusItem.button else { return }
        // The SwiftUI tree lives only while the panel is open, so a closed panel costs nothing.
        let host = NSHostingController(rootView: PopoverView(monitor: monitor, energy: energy, history: history, powerHistory: powerHistory, onTogglePin: { [weak self] in
            // Async: the panel being torn down is the one whose button is still handling the click.
            DispatchQueue.main.async { self?.setPinned(true) }
        }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        installDismissMonitors()
        updateActivity()
    }

    func popoverDidClose(_ notification: Notification) {
        removeDismissMonitors()
        popover.contentViewController = nil
        updateActivity()
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        // Clicks in other apps, on the desktop or on other menu bar items.
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }) {
            dismissMonitors.append(outside)
        }
        // Esc inside the panel.
        if let esc = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
            return nil
        }) {
            dismissMonitors.append(esc)
        }
    }

    private func removeDismissMonitors() {
        dismissMonitors.forEach(NSEvent.removeMonitor)
        dismissMonitors.removeAll()
    }

    // MARK: Pinned panel

    private func setPinned(_ pinned: Bool) {
        if pinned {
            // The floating panel takes the popover's place on screen.
            var topLeft: NSPoint?
            if let view = popover.contentViewController?.view, let window = view.window {
                let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
                topLeft = NSPoint(x: frame.minX, y: frame.maxY)
            }
            isPinned = true
            popover.close()
            removeDismissMonitors()
            showPinnedPanel(topLeft: topLeft)
        } else {
            isPinned = false
            hidePinnedPanel()
            showPopover()
        }
    }

    private func showPinnedPanel(topLeft: NSPoint? = nil) {
        guard pinnedPanel == nil else { pinnedPanel?.orderFrontRegardless(); return }
        let panel = PinnedPanel()
        if darkForScreenshots { panel.appearance = NSAppearance(named: .darkAqua) }
        let view = PinnedPanelView(
            monitor: monitor,
            energy: energy,
            history: history,
            powerHistory: powerHistory,
            onTogglePin: { [weak self] in DispatchQueue.main.async { self?.setPinned(false) } },
            onDrag: { [weak self] ended in self?.dragPinnedPanel(ended: ended) },
            onResize: { [weak self] size in self?.resizePinnedPanel(to: size) }
        )
        let host = FirstMouseHostingView(rootView: view)
        panel.contentView = host

        let size = host.fittingSize
        var origin: NSPoint
        if let topLeft {
            origin = NSPoint(x: topLeft.x, y: topLeft.y - size.height)
        } else if let saved = defaults.string(forKey: "pinnedOrigin") {
            origin = NSPointFromString(saved)
        } else {
            origin = originBelowStatusItem(for: size)
        }
        origin = clamped(origin, size: size)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        pinnedPanel = panel
        updateActivity()
        // The system drag gesture moves the window itself; remember where it was left.
        NotificationCenter.default.addObserver(self, selector: #selector(pinnedPanelMoved(_:)),
                                               name: NSWindow.didMoveNotification, object: panel)
        defaults.set(true, forKey: "pinnedVisible")
        defaults.set(NSStringFromPoint(origin), forKey: "pinnedOrigin")
        // The shadow follows the rounded content once it has been drawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { panel.invalidateShadow() }
    }

    @objc private func pinnedPanelMoved(_ note: Notification) {
        guard let panel = note.object as? NSWindow, dragOffset == nil else { return }
        defaults.set(NSStringFromPoint(panel.frame.origin), forKey: "pinnedOrigin")
    }

    private func hidePinnedPanel() {
        guard let panel = pinnedPanel else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: panel)
        panel.orderOut(nil)
        panel.contentView = nil
        pinnedPanel = nil
        updateActivity()
        defaults.set(false, forKey: "pinnedVisible")
    }

    private func dragPinnedPanel(ended: Bool) {
        guard let panel = pinnedPanel else { return }
        let mouse = NSEvent.mouseLocation
        let offset = dragOffset ?? NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
        dragOffset = offset
        panel.setFrameOrigin(NSPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
        if ended {
            dragOffset = nil
            defaults.set(NSStringFromPoint(panel.frame.origin), forKey: "pinnedOrigin")
        }
    }

    /// Rows come and go (energy saver, temperature), so the panel grows downward from its top edge.
    private func resizePinnedPanel(to size: CGSize) {
        guard let panel = pinnedPanel, size.width > 0, size.height > 0 else { return }
        let frame = panel.frame
        guard abs(frame.height - size.height) > 0.5 || abs(frame.width - size.width) > 0.5 else { return }
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func originBelowStatusItem(for size: NSSize) -> NSPoint {
        guard let frame = statusItem.button?.window?.frame else { return NSPoint(x: 200, y: 200) }
        return NSPoint(x: frame.midX - size.width / 2, y: frame.minY - size.height - 8)
    }

    /// Keeps the panel on a visible screen, e.g. after an external display was unplugged.
    private func clamped(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let rect = NSRect(origin: origin, size: size)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) }) ?? NSScreen.main else { return origin }
        let visible = screen.visibleFrame
        return NSPoint(x: min(max(origin.x, visible.minX), visible.maxX - size.width),
                       y: min(max(origin.y, visible.minY), visible.maxY - size.height))
    }

    /// Live readings and charts only while the panel is on screen; otherwise WattBar mostly sleeps.
    private func updateActivity() {
        let visible = popover.isShown || pinnedPanel != nil
        monitor.setActive(visible)
        history.setVisible(visible)
        powerHistory.setVisible(visible)
    }

    // MARK: Right-click menu

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Число в строке меню"))
        for m in MenuBarMode.allCases {
            let item = NSMenuItem(title: m.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.state = m == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(toggleItem("Показывать ватты", key: "showWatts"))
        menu.addItem(toggleItem("Процент в значке батареи", key: "showPercent"))

        menu.addItem(.separator())
        energy.refresh()
        let plugged = monitor.snapshot.isPluggedIn
        menu.addItem(.sectionHeader(title: "Режим энергопотребления, \(plugged ? "от адаптера" : "от батареи")"))
        for m in EnergyMode.ordered {
            let item = NSMenuItem(title: m.title, action: #selector(selectEnergyMode(_:)), keyEquivalent: "")
            item.target = self
            item.tag = m.rawValue
            item.state = energy.mode(pluggedIn: plugged) == m ? .on : .off
            if m == .high && !energy.supportsHigh { item.action = nil }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let pin = NSMenuItem(title: "Закрепить панель поверх окон", action: #selector(togglePinned), keyEquivalent: "")
        pin.target = self
        pin.state = isPinned ? .on : .off
        menu.addItem(pin)
        let startup = NSMenuItem(title: "Запускать при входе", action: #selector(toggleLoginItem), keyEquivalent: "")
        startup.target = self
        startup.state = login.isEnabled ? .on : .off
        menu.addItem(startup)

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Настройки аккумулятора…", action: #selector(openBatterySettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Выйти из WattBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func toggleItem(_ title: String, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(toggleSetting(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = key
        item.state = defaults.bool(forKey: key) ? .on : .off
        return item
    }

    @objc private func selectMode(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let m = MenuBarMode(rawValue: raw) else { return }
        mode = m
        render(monitor.snapshot)
    }

    @objc private func toggleSetting(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        defaults.set(!defaults.bool(forKey: key), forKey: key)
        render(monitor.snapshot)
    }

    @objc private func togglePinned() {
        setPinned(!isPinned)
    }

    @objc private func toggleLoginItem() {
        login.set(!login.isEnabled)
    }

    @objc private func selectEnergyMode(_ item: NSMenuItem) {
        guard let m = EnergyMode(rawValue: item.tag) else { return }
        energy.set(m, pluggedIn: monitor.snapshot.isPluggedIn)
    }

    @objc private func openBatterySettings() {
        BatterySettings.open()
    }
}

/// Borderless floating panel for the pinned mode: above other windows, on every Space and over
/// full-screen apps, without taking focus from the app you work in.
final class PinnedPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

/// Lets the first click on an inactive pinned panel press buttons right away.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum BatterySettings {
    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
