import AppKit
import Carbon
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let recorder = Recorder()
    private let selection = SelectionController()
    private var session: RegionSession?
    private var timer: Timer?
    private var recordingStart: Date?
    private var isStarting = false
    private var hotKeyFailures: [String] = []

    private let defaults = UserDefaults.standard
    private enum Key {
        static let lastRect = "lastRect"
        static let showsCursor = "showsCursor"
        static let revealAfter = "revealAfterRecording"
        static let saveFolder = "saveFolder"
        static let dimWhileRecording = "dimWhileRecording"
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [Key.showsCursor: true, Key.revealAfter: true, Key.dimWhileRecording: true])

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeft
        }
        updateStatusItem()

        let mods = cmdKey | shiftKey
        if !HotKeyCenter.shared.register(keyCode: kVK_ANSI_6, modifiers: mods, handler: { [weak self] in self?.selectHotKey() }) {
            hotKeyFailures.append("⇧⌘6")
        }
        if !HotKeyCenter.shared.register(keyCode: kVK_ANSI_7, modifiers: mods, handler: { [weak self] in self?.adjustHotKey() }) {
            hotKeyFailures.append("⇧⌘7")
        }

        recorder.onFinish = { [weak self] url, error in self?.recordingFinished(url: url, error: error) }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }

        // Launch arguments for scripting/testing: --adjust (⇧⌘7 UI), --select (⇧⌘6 UI).
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--adjust") { DispatchQueue.main.async { self.adjustArea() } }
        if args.contains("--select") { DispatchQueue.main.async { self.recordSelectedArea() } }
    }

    // MARK: Hotkeys / actions

    private func selectHotKey() {
        if recorder.isRecording { stopRecording(); return }
        recordSelectedArea()
    }

    /// ⇧⌘7: open the adjustable area; pressed again while adjusting it starts recording.
    private func adjustHotKey() {
        if recorder.isRecording { stopRecording(); return }
        if let session, session.mode == .adjusting { session.record(); return }
        adjustArea()
    }

    private var isBusy: Bool { recorder.isRecording || isStarting || selection.isActive || session != nil }

    @objc private func recordSelectedArea() {
        guard !isBusy else { return }
        selection.begin { [weak self] rect in
            guard let self, let rect else { return }
            self.defaults.set(NSStringFromRect(rect), forKey: Key.lastRect)
            let session = self.makeSession(rect: rect)
            session.beginRecordingUI()
            self.startRecording(rect: rect)
        }
    }

    @objc private func adjustArea() {
        guard !isBusy else { return }
        let rect = lastRect.flatMap { isOnScreen($0) ? $0 : nil } ?? defaultRect()
        let session = makeSession(rect: rect)
        session.onRecord = { [weak self] rect in
            self?.defaults.set(NSStringFromRect(rect), forKey: Key.lastRect)
            self?.startRecording(rect: rect)
        }
        session.onCancel = { [weak self] in self?.session = nil }
        session.beginAdjusting()
    }

    /// Records the remembered area with no adjusting step (menu only).
    @objc private func recordLastAreaNow() {
        guard !isBusy else { return }
        guard let rect = lastRect, isOnScreen(rect) else { adjustArea(); return }
        let session = makeSession(rect: rect)
        session.beginRecordingUI()
        startRecording(rect: rect)
    }

    private func makeSession(rect: CGRect) -> RegionSession {
        let session = RegionSession(rect: rect, dimWhileRecording: defaults.bool(forKey: Key.dimWhileRecording))
        session.onStop = { [weak self] in self?.stopRecording() }
        self.session = session
        return session
    }

    @objc private func stopRecording() {
        guard recorder.isRecording else { return }
        session?.stopping()
        recorder.stop()
    }

    @objc private func toggleDimWhileRecording() {
        defaults.set(!defaults.bool(forKey: Key.dimWhileRecording), forKey: Key.dimWhileRecording)
    }

    @objc private func toggleShowsCursor() {
        defaults.set(!defaults.bool(forKey: Key.showsCursor), forKey: Key.showsCursor)
    }

    @objc private func toggleReveal() {
        defaults.set(!defaults.bool(forKey: Key.revealAfter), forKey: Key.revealAfter)
    }

    @objc private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: Key.saveFolder)
        }
    }

    @objc private func openSaveFolder() {
        NSWorkspace.shared.open(saveFolder)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showAlert("Could not change Launch at Login", error.localizedDescription)
        }
    }

    @objc private func quit() {
        if recorder.isRecording {
            recorder.onFinish = { _, _ in NSApp.terminate(nil) }
            recorder.stop()
        } else {
            NSApp.terminate(nil)
        }
    }

    // MARK: Recording

    private func startRecording(rect: CGRect) {
        isStarting = true
        let url = nextOutputURL()
        Task { @MainActor in
            do {
                try await recorder.start(rect: rect, showsCursor: defaults.bool(forKey: Key.showsCursor), url: url)
                isStarting = false
                recordingStart = Date()
                session?.recordingStarted()
                timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateStatusItem() }
                updateStatusItem()
            } catch {
                isStarting = false
                session?.close()
                session = nil
                updateStatusItem()
                showStartError(error)
            }
        }
    }

    private func recordingFinished(url: URL?, error: Error?) {
        timer?.invalidate()
        timer = nil
        recordingStart = nil
        session?.close()
        session = nil
        updateStatusItem()

        if let error {
            showAlert("Recording failed", error.localizedDescription)
        }
        if let url, defaults.bool(forKey: Key.revealAfter) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func showStartError(_ error: Error) {
        if !CGPreflightScreenCaptureAccess() {
            let alert = NSAlert()
            alert.messageText = "Screen Recording permission needed"
            alert.informativeText = "Allow MovieCapture in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen MovieCapture."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn,
               let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(settings)
            }
        } else {
            showAlert("Could not start recording", error.localizedDescription)
        }
    }

    // MARK: Status item & menu

    @objc private func statusItemClicked(_ sender: Any?) {
        // While recording, a left click on the menu bar icon stops (like the built-in stop button).
        if recorder.isRecording, NSApp.currentEvent?.type == .leftMouseUp {
            stopRecording()
            return
        }
        statusItem.menu = buildMenu()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        if let start = recordingStart {
            let seconds = Int(Date().timeIntervalSince(start))
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            button.contentTintColor = .systemRed
            button.title = String(format: " %d:%02d", seconds / 60, seconds % 60)
            session?.updateElapsed(seconds)
            button.toolTip = "Click to stop recording"
        } else {
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "MovieCapture")
            button.contentTintColor = nil
            button.title = ""
            button.toolTip = "MovieCapture"
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let shortcutMods: NSEvent.ModifierFlags = [.command, .shift]

        if recorder.isRecording {
            menu.addItem(item("Stop Recording", #selector(stopRecording)))
        } else {
            menu.addItem(item("Select Area & Record…", #selector(recordSelectedArea), key: "6", mods: shortcutMods))
            menu.addItem(item("Adjust Area & Record…", #selector(adjustArea), key: "7", mods: shortcutMods))
            let now = item("Record Last Area Now", #selector(recordLastAreaNow))
            if let rect = lastRect {
                now.toolTip = "\(Int(rect.width)) × \(Int(rect.height)) at (\(Int(rect.minX)), \(Int(rect.minY)))"
            }
            now.isEnabled = lastRect != nil
            menu.addItem(now)
        }

        if !hotKeyFailures.isEmpty {
            let warn = NSMenuItem(title: "Hotkey unavailable: \(hotKeyFailures.joined(separator: ", "))", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }

        menu.addItem(.separator())

        let cursor = item("Show Mouse Pointer", #selector(toggleShowsCursor))
        cursor.state = defaults.bool(forKey: Key.showsCursor) ? .on : .off
        menu.addItem(cursor)

        let dim = item("Dim Outside Area While Recording", #selector(toggleDimWhileRecording))
        dim.state = defaults.bool(forKey: Key.dimWhileRecording) ? .on : .off
        menu.addItem(dim)

        let reveal = item("Reveal in Finder After Recording", #selector(toggleReveal))
        reveal.state = defaults.bool(forKey: Key.revealAfter) ? .on : .off
        menu.addItem(reveal)

        menu.addItem(item("Save to: \(saveFolder.lastPathComponent)…", #selector(chooseSaveFolder)))
        menu.addItem(item("Open Recordings Folder", #selector(openSaveFolder)))

        let login = item("Launch at Login", #selector(toggleLaunchAtLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(item("Quit MovieCapture", #selector(quit), key: "q", mods: .command))
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        return item
    }

    // MARK: Helpers

    private var lastRect: CGRect? {
        guard let s = defaults.string(forKey: Key.lastRect) else { return nil }
        let rect = NSRectFromString(s)
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }

    /// Centered on the display under the mouse, 60% of its size.
    private func defaultRect() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.visibleFrame
        return CGRect(x: f.midX - f.width * 0.3, y: f.midY - f.height * 0.3,
                      width: f.width * 0.6, height: f.height * 0.6).integral
    }

    private func isOnScreen(_ rect: CGRect) -> Bool {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.contains { $0.frame.contains(center) }
    }

    /// Defaults to the same folder macOS screenshots use (com.apple.screencapture location), else Desktop.
    private var saveFolder: URL {
        var isDir: ObjCBool = false
        if let custom = defaults.string(forKey: Key.saveFolder),
           FileManager.default.fileExists(atPath: custom, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: custom)
        }
        if let system = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String {
            let path = (system as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path)
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    private func nextOutputURL() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Screen Recording \(formatter.string(from: Date()))"
        var url = saveFolder.appendingPathComponent("\(base).mov")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = saveFolder.appendingPathComponent("\(base) \(n).mov")
            n += 1
        }
        return url
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
