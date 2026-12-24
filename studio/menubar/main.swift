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

    func openNotebook(_ fileURL: URL) {
        let url = fileURL.standardizedFileURL
        guard url.isFileURL, url.pathExtension.lowercased() == "ipynb" else {
            info = "Only .ipynb notebooks can be opened."
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            info = "Notebook does not exist: \(url.path)"
            return
        }
        let opener = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".config/colabstudio/open-notebook.py")
        guard FileManager.default.fileExists(atPath: opener.path) else {
            info = "Notebook opener unavailable. Reinstall ColabStudio."
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [opener.path, url.path]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
            DispatchQueue.global(qos: .userInitiated).async {
                let outputData = output.fileHandleForReading.readDataToEndOfFile()
                let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                Task { @MainActor in
                    if process.terminationStatus != 0 {
                        self.info = String(decoding: errorData, as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        let address = String(decoding: outputData, as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if let destination = URL(string: address) {
                            NSWorkspace.shared.open(destination)
                            self.info = "Opened \(url.lastPathComponent)"
                        } else {
                            self.info = "Notebook opener returned an invalid URL."
                        }
                    }
                }
            }
        } catch { info = "Could not open notebook: \(error.localizedDescription)" }
    }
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

private struct RuntimeControls: View {
    @ObservedObject var runtime: Runtime

    var body: some View {
        HStack {
            Button("Start") { runtime.start() }.disabled(runtime.running)
            Button("Stop") { runtime.stop() }.disabled(!runtime.running)
            Button("Restart") { runtime.restart() }.disabled(!runtime.running)
            Button("Copy Colab URL") { runtime.copy() }
            Button("Open JupyterLab") { runtime.open() }
        }
    }
}

private struct DriveMapping: Codable, Identifiable {
    var googlePath: String
    var localPath: String
    var id: String { googlePath }
}

@MainActor private final class DriveMappings: ObservableObject {
    @Published var entries: [DriveMapping] = []
    @Published var unmatched: [String] = []
    @Published var message = ""
    private let config = NSHomeDirectory() + "/.config/colabstudio/drive-mappings.json"

    init() { reload() }
    private var discovered: String { NSHomeDirectory() + "/.config/colabstudio/unmapped-paths.json" }

    func reload() {
        if let data = FileManager.default.contents(atPath: config) {
            do {
                entries = try JSONDecoder().decode([DriveMapping].self, from: data)
            } catch {
                message = "Cannot read mappings: \(error.localizedDescription)"
                return
            }
        } else {
            entries = []
        }

        if let data = FileManager.default.contents(atPath: discovered) {
            do {
                let paths = try JSONDecoder().decode([String].self, from: data)
                unmatched = paths.filter { path in
                    !entries.contains { path == $0.googlePath || path.hasPrefix($0.googlePath + "/") }
                }
            } catch {
                message = "Cannot read discovered paths: \(error.localizedDescription)"
                unmatched = []
            }
        } else {
            unmatched = []
        }
    }

    func add() { add(path: "") }

    func add(path suggestedPath: String) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.prompt = "Select local folder"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let alert = NSAlert()
        alert.messageText = "Google Drive path"
        alert.informativeText = "Enter a Google Drive folder path, such as Projects/Photos or /content/gdrive/MyDrive/Projects/Photos."
        let field = NSTextField(string: suggestedPath)
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let entered = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = entered.replacingOccurrences(of: "\\", with: "/")
        if path == "/content/gdrive/MyDrive" || path == "MyDrive" {
            message = "Select a folder inside MyDrive, not the MyDrive root."
            return
        }
        for prefix in ["/content/gdrive/MyDrive/", "content/gdrive/MyDrive/", "MyDrive/"] {
            if path.hasPrefix(prefix) {
                path = String(path.dropFirst(prefix.count))
                break
            }
        }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !components.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) else {
            message = "Invalid Google Drive path: enter a folder under MyDrive, without . or .. components."
            return
        }
        guard !entries.contains(where: { $0.googlePath == path }) else {
            message = "This Google Drive path is already mapped: " + path
            return
        }
        entries.append(DriveMapping(googlePath: path, localPath: url.path))
        save()
        reload()
    }

    func remove(_ entry: DriveMapping) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    private func save() {
        do {
            let url = URL(fileURLWithPath: config)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: url, options: [.atomic])
            guard let saved = try? JSONDecoder().decode([DriveMapping].self, from: Data(contentsOf: url)),
                  saved.count == entries.count else {
                throw NSError(domain: "ColabStudio", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Saved mappings could not be verified."])
            }
            message = "Saved \(saved.count) mapping(s) to \(config)."
        } catch {
            message = "Could not save mappings: \(error.localizedDescription)"
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Drive mapping was not saved"
            alert.informativeText = "\(error.localizedDescription)\n\nConfiguration: \(config)"
            alert.runModal()
        }
    }

}

private struct DriveMappingsView: View {
    @StateObject private var mappings = DriveMappings()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Google Drive path mappings").font(.headline)
                Spacer()
                Button("Add Folder…") { mappings.add() }
            }
            Text("Notebook paths are relative to /content/gdrive/MyDrive. Local folders are never moved or copied.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Discovered unmapped paths").font(.subheadline.bold())
                Spacer()
                Button("Refresh") { mappings.reload() }
            }
            List {
                ForEach(mappings.unmatched, id: \.self) { path in
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text(path).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Match Folder…") { mappings.add(path: path) }
                    }
                }
            }
            .frame(minHeight: 100)
            Text("Configured mappings").font(.subheadline.bold())
            List {
                ForEach(mappings.entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.googlePath).font(.system(.body, design: .monospaced))
                            Text(entry.localPath).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { mappings.remove(entry) }
                    }
                }
            }
            if !mappings.message.isEmpty { Text(mappings.message).font(.caption).textSelection(.enabled) }
        }
        .padding(16)
        .frame(minWidth: 650, minHeight: 360)
    }
}

private struct LogsWindow: View {
    @ObservedObject var runtime: Runtime
    @State private var selectedLog = "Jupyter errors"
    @State private var logText = ""
    @State private var autoRefresh = true

    private let files = [
        "Jupyter errors": "jupyter-error.log",
        "Jupyter output": "jupyter.log",
        "Menu bar errors": "menubar-error.log"
    ]

    private func loadLogs() {
        let name = files[selectedLog] ?? "jupyter-error.log"
        let path = NSHomeDirectory() + "/Library/Logs/ColabStudio/" + name
        guard let data = FileManager.default.contents(atPath: path) else {
            logText = "No log file yet: " + path
            return
        }
        // Keep only the most recent 256 KiB so large logs do not freeze the UI.
        logText = String(decoding: data.suffix(262144), as: UTF8.self)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("ColabStudio", systemImage: "terminal")
                    .font(.title2.bold())
                Spacer()
                Text(runtime.running ? "Running" : "Stopped")
                    .foregroundStyle(runtime.running ? .green : .secondary)
            }
            RuntimeControls(runtime: runtime)
            Divider()
            HStack {
                Picker("Log", selection: $selectedLog) {
                    Text("Jupyter errors").tag("Jupyter errors")
                    Text("Jupyter output").tag("Jupyter output")
                    Text("Menu bar errors").tag("Menu bar errors")
                }
                .frame(maxWidth: 270)
                Toggle("Auto-refresh", isOn: $autoRefresh)
                Button("Refresh") { loadLogs() }
                Button("Copy logs") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logText, forType: .string)
                }
            }
            ScrollView {
                Text(logText.isEmpty ? "No output yet." : logText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if !runtime.info.isEmpty {
                Text(runtime.info).font(.caption).textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(minWidth: 720, minHeight: 440)
        .onAppear { loadLogs() }
        .onChange(of: selectedLog) { _ in loadLogs() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if autoRefresh { loadLogs() }
        }
    }
}

private struct MenuContents: View {
    @ObservedObject var runtime: Runtime
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(runtime.running ? "Jupyter running" : "Jupyter stopped")
        Divider()
        Button("Start") { runtime.start() }.disabled(runtime.running)
        Button("Stop") { runtime.stop() }.disabled(!runtime.running)
        Button("Restart") { runtime.restart() }.disabled(!runtime.running)
        Divider()
        Button("Show Logs & Controls…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "logs")
        }
        Button("Copy local Colab URL") { runtime.copy() }
        Button("Open JupyterLab") { runtime.open() }
        Button("Configure Drive Mappings…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "drive-mappings")
        }
        if !runtime.info.isEmpty { Divider(); Text(runtime.info) }
        Divider()
        Button("Quit Menu Bar App") { NSApplication.shared.terminate(nil) }
    }
}

@main struct ColabStudioApp: App {
    @StateObject private var runtime = Runtime()
    var body: some Scene {
        MenuBarExtra {
            MenuContents(runtime: runtime)
        } label: {
            if let icon = menuBarIcon() {
                Image(nsImage: icon)
            } else {
                Image(systemName: "desktopcomputer")
            }
        }
        Window("ColabStudio — Logs & Controls", id: "logs") {
            LogsWindow(runtime: runtime)
        }
        .defaultSize(width: 900, height: 600)
        .onOpenURL { url in runtime.openNotebook(url) }
        Window("ColabStudio — Drive Mappings", id: "drive-mappings") {
            DriveMappingsView()
        }
        .defaultSize(width: 760, height: 520)
    }
}
