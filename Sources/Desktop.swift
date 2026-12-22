import AppKit
import UniformTypeIdentifiers

enum Desktop {
    static func destinations(excluding source: Client) -> [Destination] {
        Client.supported.filter { client in
            guard client != source, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:client.bundle),
                fm.fileExists(atPath:url.path) else { return false }
            return client != .codex || (try? Transfer.executable(.codex)) != nil
        }.map(Destination.session)
    }

    static func openConductor(_ completion: @escaping (Bool) -> Void) {
        let ws = NSWorkspace.shared
        guard let url = ws.urlForApplication(withBundleIdentifier:Client.conductor.bundle) else {
            completion(false)
            return
        }
        ws.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration()) { app,error in
            DispatchQueue.main.async { completion(app != nil && error == nil) }
        }
    }

    // Conductor 0.81 caches its tab list until the next launch. Only offer
    // restart for the original process and only after an explicit user click.
    static func openChat(_ receipt: Receipt, completion: @escaping (Bool) -> Void) {
        func launch() {
            openConductor { ok in
                guard ok, Sidebar.ready,
                    let app = NSRunningApplication.runningApplications(withBundleIdentifier:Client.conductor.bundle).first,
                    let workspace = receipt.workspaceID, let title = receipt.sessionTitle
                else { completion(false); return }
                Sidebar.showConductorTab(app:app, workspace:workspace, session:receipt.id, title:title, completion:completion)
            }
        }
        guard let pid = receipt.refreshPID, let app = NSRunningApplication(processIdentifier:pid),
              app.bundleIdentifier == Client.conductor.bundle else { launch(); return }
        var idle = false
        try? ReadStore(file:Native.conductor).query("""
            SELECT count(*) FROM sessions WHERE coalesce(status,'') NOT IN ('idle','error')
            """) { idle = $0.first == "0" }
        guard idle, app.terminate() else { completion(false); return }
        func waitForExit(_ attempts:Int) {
            if app.isTerminated { launch(); return }
            guard attempts > 0 else { completion(false); return }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { waitForExit(attempts-1) }
        }
        waitForExit(45)
    }

    static func clipboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    static func open(_ receipt: Receipt, completion: @escaping (Bool) -> Void) {
        let ws = NSWorkspace.shared
        let app: URL
        let target: URL
        switch receipt.destination {
        case .clipboard:
            completion(true)
            return
        case .paste(let agent):
            ws.openApplication(at: agent, configuration: NSWorkspace.OpenConfiguration()) { app, error in
                DispatchQueue.main.async { completion(app != nil && error == nil) }
            }
            return
        case .markdown:
            guard let file = receipt.document, fm.fileExists(atPath: file.path) else {
                completion(false)
                return
            }
            ws.activateFileViewerSelecting([file])
            completion(true)
            return
        case .editor(let editor):
            guard let file = receipt.document else {
                completion(false)
                return
            }
            app = editor
            target = file
        case .session(.conductor):
            openChat(receipt,completion:completion)
            return
        case .session(.opencode):
            guard receipt.id.range(of: "^ses_[0-9a-f]{26}$", options: .regularExpression) != nil,
                !receipt.cwd.contains(where: { $0.isNewline })
            else {
                completion(false)
                return
            }
            let folder = receipt.cwd.replacingOccurrences(of: "'", with: "'\\''")
            completion(clipboard("cd -- '\(folder)' && opencode --session \(receipt.id)"))
            return
        case .session(let client):
            guard let link = receipt.link, let installed = ws.urlForApplication(withBundleIdentifier: client.bundle)
            else {
                completion(false)
                return
            }
            app = installed
            target = link
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        ws.open([target], withApplicationAt: app, configuration: config) { application, error in
            DispatchQueue.main.async { completion(application != nil && error == nil) }
        }
    }
}
