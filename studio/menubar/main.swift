import AppKit
import CoreGraphics

@MainActor final class Runtime {
    var running = false
    var info = ""
    var runtimeMode = "background"
    var modeOverride: String? = nil
    var overrideUntil: Date? = nil
    var screenAsleep = false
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
        scheduleMonitoring()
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
private struct DriveMapping: Codable, Identifiable {
    var googlePath: String
    var localPath: String
    var id: String { googlePath }
}

@MainActor private final class DriveMappings {
    var entries: [DriveMapping] = []
    var unmatched: [String] = []
    var message = ""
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


@MainActor private func button(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .rounded
    return b
}

@MainActor private func horizontal(_ views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.spacing = 8
    return stack
}

@MainActor private func vertical(_ views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    return stack
}

@MainActor private func textArea() -> (NSScrollView, NSTextView) {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
    text.isEditable = false
    text.isSelectable = true
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    scroll.documentView = text
    return (scroll, text)
}

@MainActor private class Panel: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onClose: (() -> Void)?
    init(title: String, width: CGFloat, height: CGFloat) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: true)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: width * 0.8, height: height * 0.7)
        window.center()
    }
    func install(_ stack: NSStackView, expanding: [NSView] = []) {
        let root = NSView()
        window.contentView = root
        root.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
        for view in expanding {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            view.setContentHuggingPriority(.defaultLow, for: .vertical)
        }
    }
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor private final class LogsPanel: Panel {
    let runtime: Runtime
    private let picker = NSPopUpButton()
    private let auto = NSButton(checkboxWithTitle: "Auto-refresh", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let area = textArea()
    private var timer: Timer?
    private let files = ["jupyter-error.log", "jupyter.log", "menubar-error.log"]
    private lazy var startButton = button("Start", self, #selector(start))
    private lazy var stopButton = button("Stop", self, #selector(stop))
    private lazy var restartButton = button("Restart", self, #selector(restart))
    init(runtime: Runtime) {
        self.runtime = runtime
        super.init(title: "ColabStudio — Logs & Controls", width: 900, height: 600)
        picker.addItems(withTitles: ["Jupyter errors", "Jupyter output", "Menu bar errors"])
        picker.target = self
        picker.action = #selector(load)
        auto.state = .on
        install(vertical([status, horizontal([startButton, stopButton, restartButton,
            button("Copy Colab URL", self, #selector(copyURL)), button("Open JupyterLab", self, #selector(openLab))]),
            horizontal([picker, auto, button("Refresh", self, #selector(load)), button("Copy logs", self, #selector(copyLogs))]),
            area.0, message]), expanding: [area.0, message])
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateStatus()
                if self.auto.state == .on { self.load() }
            }
        }
        timer?.tolerance = 0.5
    }
    private func updateStatus() {
        status.stringValue = runtime.running ? "Jupyter running" : "Jupyter stopped"
        startButton.isEnabled = !runtime.running
        stopButton.isEnabled = runtime.running
        restartButton.isEnabled = runtime.running
        message.stringValue = runtime.info
    }
    @objc private func load() {
        updateStatus()
        let index = max(0, picker.indexOfSelectedItem)
        let path = NSHomeDirectory() + "/Library/Logs/ColabStudio/" + files[index]
        var result = "No log file yet: " + path
        if let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            do {
                let length = try handle.seekToEnd()
                try handle.seek(toOffset: length > 262144 ? length - 262144 : 0)
                let data = try handle.read(upToCount: 262144) ?? Data()
                result = data.isEmpty ? "No output yet." : String(decoding: data, as: UTF8.self)
            } catch { result = error.localizedDescription }
        }
        if area.1.string != result { area.1.string = result }
    }
    @objc private func start() { runtime.start(); updateStatus() }
    @objc private func stop() { runtime.stop(); updateStatus() }
    @objc private func restart() { runtime.restart(); updateStatus() }
    @objc private func copyURL() { runtime.copy(); updateStatus() }
    @objc private func openLab() { runtime.open(); updateStatus() }
    @objc private func copyLogs() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(area.1.string, forType: .string)
    }
    override func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        area.1.string = ""
        super.windowWillClose(notification)
    }
}

@MainActor private final class MappingsPanel: Panel {
    private let mappings = DriveMappings()
    private let discovered = NSPopUpButton()
    private let configured = NSPopUpButton()
    private let area = textArea()
    private let message = NSTextField(wrappingLabelWithString: "")
    init() {
        super.init(title: "ColabStudio — Drive Mappings", width: 760, height: 520)
        install(vertical([
            NSTextField(wrappingLabelWithString: "Notebook paths are relative to /content/gdrive/MyDrive. Local folders are never moved or copied."),
            horizontal([button("Add Folder…", self, #selector(add)), button("Refresh", self, #selector(refresh))]),
            NSTextField(labelWithString: "Discovered unmapped paths"),
            horizontal([discovered, button("Match Folder…", self, #selector(match))]),
            NSTextField(labelWithString: "Configured mappings"),
            horizontal([configured, button("Remove", self, #selector(remove))]),
            area.0, message]), expanding: [area.0, message])
        refresh()
    }
    private func render() {
        discovered.removeAllItems()
        discovered.addItems(withTitles: mappings.unmatched)
        configured.removeAllItems()
        configured.addItems(withTitles: mappings.entries.map { $0.googlePath })
        area.1.string = mappings.entries.map { $0.googlePath + "\n  → " + $0.localPath }.joined(separator: "\n\n")
        message.stringValue = mappings.message
    }
    @objc private func refresh() { mappings.reload(); render() }
    @objc private func add() { mappings.add(); render() }
    @objc private func match() {
        guard let path = discovered.titleOfSelectedItem else { return }
        mappings.add(path: path); render()
    }
    @objc private func remove() {
        let i = configured.indexOfSelectedItem
        guard mappings.entries.indices.contains(i) else { return }
        mappings.remove(mappings.entries[i]); refresh()
    }
}

@MainActor final class NotebookAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private lazy var runtime = Runtime()
    private var statusItem: NSStatusItem?
    private var logs: LogsPanel?
    private var mappings: MappingsPanel?
    private var help: Panel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = runtime
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let path = Bundle.main.path(forResource: "Colab", ofType: "png"),
           let source = NSImage(contentsOfFile: path) {
            let icon = NSImage(size: NSSize(width: 18, height: 18))
            icon.lockFocus()
            source.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
            icon.unlockFocus()
            icon.isTemplate = true
            item.button?.image = icon
        } else {
            item.button?.image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: "ColabStudio")
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { runtime.openNotebook(url) }
    }
    private func entry(_ title: String, _ action: Selector? = nil, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled && action != nil
        return item
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        runtime.refresh()
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(entry(runtime.running ? "Jupyter running" : "Jupyter stopped"))
        let modeDetail = runtime.modeOverride == nil ? "automatic, screen " + (runtime.screenAsleep ? "asleep" : "awake") : "manual until " + (runtime.overrideUntil?.formatted(date: .omitted, time: .shortened) ?? "expiry")
        menu.addItem(entry("Mode: " + runtime.runtimeMode.capitalized + " (" + modeDetail + ")"))
        let mode = entry("Runtime mode")
        mode.isEnabled = true
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (title, value) in [("Automatic", ""), ("Performance for 24 hours", "performance"), ("Balanced for 24 hours", "balanced"), ("Background for 24 hours", "background")] {
            let item = entry(title, #selector(setMode(_:)))
            item.representedObject = value
            item.state = (runtime.modeOverride ?? "") == value ? .on : .off
            sub.addItem(item)
        }
        mode.submenu = sub
        menu.addItem(mode)
        menu.addItem(entry("Runtime mode help…", #selector(showHelp)))
        menu.addItem(.separator())
        menu.addItem(entry("Start", #selector(start), enabled: !runtime.running))
        menu.addItem(entry("Stop", #selector(stop), enabled: runtime.running))
        menu.addItem(entry("Restart", #selector(restart), enabled: runtime.running))
        menu.addItem(.separator())
        menu.addItem(entry("Show Logs & Controls…", #selector(showLogs)))
        menu.addItem(entry("Copy local Colab URL", #selector(copyURL)))
        menu.addItem(entry("Open JupyterLab", #selector(openLab)))
        menu.addItem(entry("Configure Drive Mappings…", #selector(showMappings)))
        if !runtime.info.isEmpty { menu.addItem(.separator()); menu.addItem(entry(runtime.info)) }
        menu.addItem(.separator())
        menu.addItem(entry("Quit Menu Bar App", #selector(quit)))
    }
    @objc private func setMode(_ sender: NSMenuItem) {
        let value = sender.representedObject as? String ?? ""
        runtime.setMode(value.isEmpty ? nil : value)
    }
    @objc private func start() { runtime.start() }
    @objc private func stop() { runtime.stop() }
    @objc private func restart() { runtime.restart() }
    @objc private func copyURL() { runtime.copy() }
    @objc private func openLab() { runtime.open() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func showLogs() {
        if logs == nil {
            let panel = LogsPanel(runtime: runtime)
            panel.onClose = { [weak self] in self?.logs = nil }
            logs = panel
        }
        logs?.show()
    }
    @objc private func showMappings() {
        if mappings == nil {
            let panel = MappingsPanel()
            panel.onClose = { [weak self] in self?.mappings = nil }
            mappings = panel
        }
        mappings?.show()
    }
    @objc private func showHelp() {
        if help == nil {
            let panel = Panel(title: "Runtime modes", width: 600, height: 500)
            let area = textArea()
            area.1.string = "Automatic: performance from midnight to 7 a.m.; background while awake after 7 a.m.; balanced while asleep. Manual overrides last 24 hours. Mode changes do not restart Jupyter. Background mode applies macOS background scheduling, not strict resource limits. Read the runtime-mode file for live changes; the environment variable is a startup snapshot.\n\n" + "from pathlib import Path\nimport os\n\nMODE_FILE = Path.home() / \".config/colabstudio/runtime-mode\"\ndef colabstudio_mode():\n    # Read each time so an already-running kernel sees menu changes.\n    try:\n        return MODE_FILE.read_text().strip()\n    except OSError:\n        return os.environ.get(\"COLABSTUDIO_MODE\", \"background\")\n\nmode = colabstudio_mode()\nprint(f\"ColabStudio mode: {mode}\")\n\nif mode == \"performance\":\n    workers = os.cpu_count() or 1\nelif mode == \"background\":\n    workers = max(1, (os.cpu_count() or 2) // 4)\nelse:  # balanced\n    workers = max(1, (os.cpu_count() or 2) // 2)\nprint(f\"Use {workers} workers for this operation\")"
            panel.install(vertical([area.0]), expanding: [area.0])
            panel.onClose = { [weak self] in self?.help = nil }
            help = panel
        }
        help?.show()
    }
}

@main struct ColabStudioApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = NotebookAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
