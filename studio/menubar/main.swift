import AppKit
import CoreGraphics
import SwiftUI

@MainActor final class Runtime: ObservableObject {
    @Published var running = false
    @Published var info = ""
    @Published var runtimeMode = "background"
    @Published var modeOverride: String? = nil
    @Published var overrideUntil: Date? = nil
    @Published var screenAsleep = false
    let label = "com.colabstudio.local"
    var plist: String { NSHomeDirectory() + "/Library/LaunchAgents/" + label + ".plist" }
    private var modeFile: String { NSHomeDirectory() + "/.config/colabstudio/runtime-mode" }
    private var overrideFile: String { NSHomeDirectory() + "/.config/colabstudio/runtime-mode-override.json" }
    private var modeTimer: Timer?
    private var monitorTimer: Timer?
    private var lastPolicyPID: Int?
    private var lastPolicyRefresh = Date.distantPast
    init() {
        screenAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        refresh()
        updateMode()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenAsleep = true; self?.updateMode() }
        }
        workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenAsleep = false; self?.updateMode() }
        }
        scheduleMonitoring()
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
    private func runtimePID() -> Int? {
        let result = launchctl(["print", "gui/\(getuid())/\(label)"])
        guard result.0 == 0,
              let match = result.1.range(of: #"(?m)^\s*pid = ([0-9]+)"#, options: .regularExpression) else { return nil }
        return Int(result.1[match].split(whereSeparator: { !$0.isNumber }).last ?? "")
    }
    func refresh() {
        let pid = runtimePID()
        let isRunning = pid != nil
        if running != isRunning { running = isRunning; scheduleMonitoring() }
        if pid != lastPolicyPID {
            lastPolicyPID = pid
            lastPolicyRefresh = .distantPast
        }
        if let pid, Date().timeIntervalSince(lastPolicyRefresh) >= 30 {
            applyProcessPolicy(pid: pid)
            lastPolicyRefresh = Date()
        }
    }
    private func scheduleMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: running ? 5 : 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        monitorTimer?.tolerance = running ? 1 : 15
    }
    private func processOutput(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        } catch { return nil }
    }
    func applyProcessPolicy(pid: Int? = nil) {
        guard let rootPID = pid ?? runtimePID() else { return }
        guard let listing = processOutput("/bin/ps", ["-axo", "pid=,ppid="]) else { return }
        var children: [Int: [Int]] = [:]
        for line in listing.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, let pid = Int(fields[0]), let parent = Int(fields[1]) {
                children[parent, default: []].append(pid)
            }
        }
        var pids = [rootPID]
        var index = 0
        while index < pids.count {
            pids.append(contentsOf: children[pids[index], default: []])
            index += 1
        }
        let flag = runtimeMode == "background" ? "-b" : "-B"
        for pid in pids {
            _ = processOutput("/usr/bin/taskpolicy", [flag, "-p", String(pid)])
        }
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
    func restart() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        running = false
        info = "Waiting for Jupyter to stop (up to 30 seconds)…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                let result = launchctl(["print", "gui/\(getuid())/\(label)"])
                let hasPID = result.1.range(of: #"(?m)^\s*pid = [0-9]+"#, options: .regularExpression) != nil
                if !hasPID { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let state = launchctl(["print", "gui/\(getuid())/\(label)"])
            if state.1.range(of: #"(?m)^\s*pid = [0-9]+"#, options: .regularExpression) != nil {
                info = "Jupyter did not stop within 30 seconds; restart cancelled."
                refresh()
                return
            }
            info = "Jupyter stopped; starting it again."
            start()
            refresh()
        }
    }
    private func automaticMode() -> String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 7 { return "performance" }
        return screenAsleep ? "balanced" : "background"
    }
    func updateMode() {
        if let data = FileManager.default.contents(atPath: overrideFile),
           let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let mode = value["mode"] as? String, let until = value["until"] as? TimeInterval,
           until > Date().timeIntervalSince1970, ["performance", "background", "balanced"].contains(mode) {
            modeOverride = mode
            overrideUntil = Date(timeIntervalSince1970: until)
        } else {
            modeOverride = nil
            overrideUntil = nil
            try? FileManager.default.removeItem(atPath: overrideFile)
        }
        let effective = modeOverride ?? automaticMode()
        let changed = effective != runtimeMode
        runtimeMode = effective
        do {
            try FileManager.default.createDirectory(atPath: (modeFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try (effective + "\n").write(toFile: modeFile, atomically: true, encoding: .utf8)
        } catch { info = "Could not save runtime mode: \(error.localizedDescription)" }
        if changed && running { applyProcessPolicy(); lastPolicyRefresh = Date() }
        scheduleModeUpdate()
    }
    private func scheduleModeUpdate() {
        modeTimer?.invalidate()
        let now = Date()
        let next: Date
        if let overrideUntil, overrideUntil > now {
            next = overrideUntil
        } else {
            let hour = Calendar.current.component(.hour, from: now)
            var components = Calendar.current.dateComponents([.year, .month, .day], from: now)
            components.hour = hour < 7 ? 7 : 0
            if hour >= 7 { components.day = (components.day ?? 0) + 1 }
            components.minute = 0
            components.second = 0
            next = Calendar.current.date(from: components) ?? now.addingTimeInterval(3600)
        }
        modeTimer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.updateMode() }
        }
        if let modeTimer { RunLoop.main.add(modeTimer, forMode: .common) }
    }
    func setMode(_ mode: String?) {
        if let mode {
            let payload: [String: Any] = ["mode": mode, "until": Date().addingTimeInterval(24 * 60 * 60).timeIntervalSince1970]
            do {
                let data = try JSONSerialization.data(withJSONObject: payload)
                try data.write(to: URL(fileURLWithPath: overrideFile), options: .atomic)
            } catch { info = "Could not set mode override: \(error.localizedDescription)"; return }
        } else { try? FileManager.default.removeItem(atPath: overrideFile) }
        updateMode()
    }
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
private let cachedMenuBarIcon: NSImage? = {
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
}()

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

    @State private var visible = false

    private let files = [
        "Jupyter errors": "jupyter-error.log",
        "Jupyter output": "jupyter.log",
        "Menu bar errors": "menubar-error.log"
    ]

    private func loadLogs() {
        let name = files[selectedLog] ?? "jupyter-error.log"
        let path = NSHomeDirectory() + "/Library/Logs/ColabStudio/" + name
        guard let handle = FileHandle(forReadingAtPath: path) else {
            logText = "No log file yet: " + path
            return
        }
        defer { try? handle.close() }
        let length = handle.seekToEndOfFile()
        handle.seek(toFileOffset: length > 262144 ? length - 262144 : 0)
        logText = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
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
        .onAppear { visible = true; loadLogs() }
        .onDisappear { visible = false; logText = "" }
        .onChange(of: selectedLog) { _ in loadLogs() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if visible && autoRefresh { loadLogs() }
        }
    }
}

private struct MenuContents: View {
    @ObservedObject var runtime: Runtime
    @Environment(\.openWindow) private var openWindow
    @State private var showRuntimeHelp = false

    var body: some View {
        Text(runtime.running ? "Jupyter running" : "Jupyter stopped")
        Text("Mode: \(runtime.runtimeMode.capitalized)" + (runtime.modeOverride == nil ? " (automatic\(runtime.screenAsleep ? ", screen asleep" : ", screen awake"))" : " (manual until \(runtime.overrideUntil?.formatted(date: .omitted, time: .shortened) ?? "expiry"))"))
        Menu("Runtime mode") {
            Button("Automatic") { runtime.setMode(nil) }
            Divider()
            Button("Performance for 24 hours") { runtime.setMode("performance") }
            Button("Balanced for 24 hours") { runtime.setMode("balanced") }
            Button("Background for 24 hours") { runtime.setMode("background") }
        }
        Button("Runtime mode help…") { showRuntimeHelp = true }
            .popover(isPresented: $showRuntimeHelp, arrowEdge: .trailing) {
                RuntimeModeHelp()
            }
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

private struct RuntimeModeHelp: View {
    private let example = "from pathlib import Path\nimport os\n\nMODE_FILE = Path.home() / \".config/colabstudio/runtime-mode\"\ndef colabstudio_mode():\n    # Read each time so an already-running kernel sees menu changes.\n    try:\n        return MODE_FILE.read_text().strip()\n    except OSError:\n        return os.environ.get(\"COLABSTUDIO_MODE\", \"background\")\n\nmode = colabstudio_mode()\nprint(f\"ColabStudio mode: {mode}\")\n\nif mode == \"performance\":\n    workers = os.cpu_count() or 1\nelif mode == \"background\":\n    workers = max(1, (os.cpu_count() or 2) // 4)\nelse:  # balanced\n    workers = max(1, (os.cpu_count() or 2) // 2)\nprint(f\"Use {workers} workers for this operation\")"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Runtime modes").font(.headline)
            Text("Automatic uses performance from midnight to 7 a.m. While the screen is awake after 7 a.m., it uses background; when the screen sleeps, it switches to balanced. Waking the screen returns to background. A manual performance, balanced, or background choice lasts 24 hours, then automatic mode resumes.")
            Text("Mode changes do not restart Jupyter or terminate notebook processes. ColabStudio applies macOS background scheduling to Jupyter and its child processes in background mode, and normal scheduling in performance or balanced mode. New child processes are picked up automatically.")
            Text("COLABSTUDIO_MODE in the process environment is only a startup snapshot. An already-running kernel will not see later changes there. Read the runtime-mode file when needed (as in the example) to get live changes. Background scheduling helps macOS favor interactive work, but does not impose a strict CPU or memory limit.")
            Text("Copyable notebook example").font(.subheadline.bold())
            ScrollView {
                Text(example).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: 190)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Copy example") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(example, forType: .string)
                }
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}

@MainActor final class NotebookAppDelegate: NSObject, NSApplicationDelegate {
    let runtime = Runtime()

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            runtime.openNotebook(url)
        }
    }
}

@main struct ColabStudioApp: App {
    @NSApplicationDelegateAdaptor(NotebookAppDelegate.self) private var appDelegate
    private var runtime: Runtime { appDelegate.runtime }
    var body: some Scene {
        MenuBarExtra {
            MenuContents(runtime: runtime)
        } label: {
            if let icon = cachedMenuBarIcon {
                Image(nsImage: icon)
            } else {
                Image(systemName: "desktopcomputer")
            }
        }
        Window("ColabStudio — Logs & Controls", id: "logs") {
            LogsWindow(runtime: runtime)
        }
        .defaultSize(width: 900, height: 600)
        Window("ColabStudio — Drive Mappings", id: "drive-mappings") {
            DriveMappingsView()
        }
        .defaultSize(width: 760, height: 520)
    }
}
