import AppKit

// One copy is enough: a second launch just quits.
if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = StatusItemController()
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
