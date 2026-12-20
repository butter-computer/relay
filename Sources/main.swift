import AppKit

// Check the signed app's own access without requesting it or starting a second monitor.
if CommandLine.arguments.contains("--check-sidebar") {
    Model.report("sidebar access=\(Sidebar.ready)")
    exit(Sidebar.ready ? 0 : 1)
}

let application = NSApplication.shared
let delegate = App()
application.setActivationPolicy(.accessory)
application.delegate = delegate
application.run()
