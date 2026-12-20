import AppKit

enum Desktop {
    static func open(_ receipt: Receipt, completion: @escaping (Bool) -> Void) {
        let workspace = NSWorkspace.shared
        guard UUID(uuidString: receipt.id) != nil,
              let app = workspace.urlForApplication(withBundleIdentifier: receipt.client.bundle) else {
            completion(false)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        workspace.open([receipt.link], withApplicationAt: app, configuration: config) { application, error in
            DispatchQueue.main.async { completion(application != nil && error == nil) }
        }
    }
}
