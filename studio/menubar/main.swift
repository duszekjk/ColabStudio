import AppKit
import SwiftUI

@MainActor final class Runtime: ObservableObject {
    @Published var running = false
    @Published var info = ""
    let label = "com.colabstudio.local"
    var plist: String { NSHomeDirectory() + "/Library/LaunchAgents/" + label + ".plist" }
    init() {
        refresh()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func launchctl(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch { return (-1, error.localizedDescription) }
    }
    func refresh() {
        let result = launchctl(["print", "gui/\(getuid())/\(label)"])
        running = result.0 == 0 && result.1.range(of: #"(?m)^\s*pid = [0-9]+"#, options: .regularExpression) != nil
    }
    func start() {
        let r = launchctl(["bootstrap", "gui/\(getuid())", plist])
        if r.0 != 0 { info = r.1 }
        refresh()
    }
    func stop() {
        let r = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        if r.0 != 0 { info = r.1 }
        refresh()
    }
    func restart() { stop(); start() }
    func runtimeURL(_ path: String) -> URL? {
        let file = NSHomeDirectory() + "/.config/colabstudio/jupyter-token"
        guard let token = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            info = "Token file unavailable"
            return nil
        }
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = 8888; c.path = path
        c.queryItems = [URLQueryItem(name: "token", value: token)]
        return c.url
    }
    func copy() {
        guard let u = runtimeURL("/") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u.absoluteString, forType: .string)
        info = "Colab URL copied"
    }
    func open() { if let u = runtimeURL("/lab") { NSWorkspace.shared.open(u) } }
}
private func menuBarIcon() -> NSImage? {
    guard let path = Bundle.main.path(forResource: "Colab", ofType: "png"),
          let source = NSImage(contentsOfFile: path) else { return nil }

    // MenuBarExtra uses the NSImage's intrinsic size. Render a real 18pt
    // image instead of passing the original (potentially 1024px) asset.
    let size = NSSize(width: 18, height: 18)
    let icon = NSImage(size: size, flipped: false) { rect in
        source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }
    icon.isTemplate = true
    return icon
}

@main struct ColabStudioApp: App {
    @StateObject private var runtime = Runtime()
    var body: some Scene {
        MenuBarExtra {

            Text(runtime.running ? "Jupyter running" : "Jupyter stopped")
            Divider()
            Button("Start") { runtime.start() }.disabled(runtime.running)
            Button("Stop") { runtime.stop() }.disabled(!runtime.running)
            Button("Restart") { runtime.restart() }.disabled(!runtime.running)
            Divider()
            Button("Copy local Colab URL") { runtime.copy() }
            Button("Open JupyterLab") { runtime.open() }
            if !runtime.info.isEmpty { Divider(); Text(runtime.info) }
            Divider()
            Button("Quit Menu Bar App") { NSApplication.shared.terminate(nil) }
        } label: {
            if let icon = menuBarIcon() {
                Image(nsImage: icon)
            } else {
                Image(systemName: "desktopcomputer")
            }
        }
    }
}
