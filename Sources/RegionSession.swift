import AppKit

/// ⌘⇧5-style area UI. While adjusting: the outside is dimmed, the area can be moved/resized,
/// and a toolbar with Record sits next to it. While recording: click-through overlay with a red frame
/// (outside optionally dimmed) and a toolbar with Stop + elapsed time.
/// Every window here belongs to this app, which the recorder excludes from capture.
final class RegionSession {
    enum Mode { case adjusting, starting, recording, stopping }

    private(set) var mode: Mode
    private(set) var rect: CGRect // global Cocoa coordinates

    var onRecord: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?

    private let dimWhileRecording: Bool
    private var overlays: [RegionOverlayWindow] = []
    private let toolbar = RegionToolbar()
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?

    // Drag state (adjusting only)
    private enum Drag {
        case none
        case pendingNew(start: CGPoint, screen: CGRect)
        case new(start: CGPoint, screen: CGRect, previous: CGRect)
        case move(down: CGPoint, original: CGRect)
        case resize(edges: Edges, down: CGPoint, original: CGRect)
    }
    private var drag: Drag = .none
    private static let minSize: CGFloat = 16

    init(rect: CGRect, dimWhileRecording: Bool) {
        self.rect = rect.integral
        self.mode = .adjusting
        self.dimWhileRecording = dimWhileRecording
        toolbar.onRecord = { [weak self] in self?.record() }
        toolbar.onCancel = { [weak self] in self?.cancel() }
        toolbar.onStop = { [weak self] in self?.onStop?() }
    }

    // MARK: Lifecycle

    func beginAdjusting() {
        mode = .adjusting
        previousApp = NSWorkspace.shared.frontmostApplication
        for screen in NSScreen.screens {
            let window = RegionOverlayWindow(screen: screen, session: self)
            overlays.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let key = overlays.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? overlays.first
        key?.makeKey()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.mode == .adjusting else { return event }
            switch event.keyCode {
            case 53: self.cancel(); return nil              // Esc
            case 36, 76: self.record(); return nil          // Return / Enter
            default: return event
            }
        }
        refresh()
    }

    /// Recording UI only (used after the ⇧⌘6 drag-select flow).
    func beginRecordingUI() {
        mode = .starting
        guard let screen = screenFor(rect) else { return }
        let window = RegionOverlayWindow(screen: screen, session: self)
        window.ignoresMouseEvents = true
        overlays.append(window)
        window.orderFrontRegardless()
        refresh()
    }

    /// Record button / Enter / second ⇧⌘7 press.
    func record() {
        guard mode == .adjusting else { return }
        mode = .starting
        drag = .none
        removeKeyMonitor()
        // Keep only the overlay on the recorded display; make it click-through.
        let center = CGPoint(x: rect.midX, y: rect.midY)
        overlays.removeAll { window in
            if window.frame.contains(center) { return false }
            window.orderOut(nil)
            return true
        }
        overlays.forEach { $0.ignoresMouseEvents = true }
        NSCursor.arrow.set()
        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }
        refresh()
        onRecord?(rect)
    }

    func cancel() {
        guard mode == .adjusting else { return }
        close()
        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }
        onCancel?()
    }

    func recordingStarted() {
        mode = .recording
        refresh()
    }

    func updateElapsed(_ seconds: Int) {
        toolbar.setElapsed(seconds)
    }

    func stopping() {
        mode = .stopping
        refresh()
    }

    func close() {
        removeKeyMonitor()
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        toolbar.orderOut(nil)
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Drawing state

    var dimAlpha: CGFloat {
        switch mode {
        case .adjusting: return 0.35
        default: return dimWhileRecording ? 0.35 : 0
        }
    }

    private func refresh() {
        overlays.forEach { $0.contentView?.needsDisplay = true }
        toolbar.configure(for: mode, size: rect.size)
        if let screen = screenFor(rect) {
            toolbar.place(near: rect, in: screen.visibleFrame)
        }
        toolbar.orderFrontRegardless()
    }

    private func screenFor(_ r: CGRect) -> NSScreen? {
        let center = CGPoint(x: r.midX, y: r.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    // MARK: Interaction (points are global)

    func cursor(at p: CGPoint) -> NSCursor {
        switch hit(p) {
        case .inside: return .openHand
        case .outside: return .crosshair
        case .edges(let edges): return NSCursor.frameResize(position: edges.cursorPosition, directions: .all)
        }
    }

    func mouseDown(at p: CGPoint, screenFrame: CGRect, clickCount: Int) {
        guard mode == .adjusting else { return }
        switch hit(p) {
        case .inside:
            if clickCount >= 2 { record(); return }
            drag = .move(down: p, original: rect)
            NSCursor.closedHand.set()
        case .edges(let edges):
            drag = .resize(edges: edges, down: p, original: rect)
        case .outside:
            drag = .pendingNew(start: p, screen: screenFrame)
        }
    }

    func mouseDragged(to p: CGPoint) {
        guard mode == .adjusting else { return }
        switch drag {
        case .none:
            return
        case .pendingNew(let start, let screen):
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
            drag = .new(start: start, screen: screen, previous: rect)
            mouseDragged(to: p)
            return
        case .new(let start, let screen, _):
            let q = clamp(p, to: screen)
            rect = CGRect(x: min(start.x, q.x), y: min(start.y, q.y),
                          width: abs(start.x - q.x), height: abs(start.y - q.y)).integral
        case .move(let down, let original):
            guard let screen = screenFor(original)?.frame else { return }
            var r = original.offsetBy(dx: p.x - down.x, dy: p.y - down.y)
            r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
            r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
            rect = r.integral
        case .resize(let edges, let down, let original):
            guard let screen = screenFor(original)?.frame else { return }
            let dx = p.x - down.x, dy = p.y - down.y
            var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
            if edges.contains(.left) { minX = min(max(original.minX + dx, screen.minX), maxX - Self.minSize) }
            if edges.contains(.right) { maxX = max(min(original.maxX + dx, screen.maxX), minX + Self.minSize) }
            if edges.contains(.bottom) { minY = min(max(original.minY + dy, screen.minY), maxY - Self.minSize) }
            if edges.contains(.top) { maxY = max(min(original.maxY + dy, screen.maxY), minY + Self.minSize) }
            rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).integral
        }
        refresh()
    }

    func mouseUp() {
        if case .new(_, _, let previous) = drag, rect.width < Self.minSize || rect.height < Self.minSize {
            rect = previous
            refresh()
        }
        drag = .none
    }

    private enum Hit { case inside, outside, edges(Edges) }

    private func hit(_ p: CGPoint) -> Hit {
        let tolerance: CGFloat = 8
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return .outside }
        var edges: Edges = []
        if abs(p.x - rect.minX) <= tolerance { edges.insert(.left) } else if abs(p.x - rect.maxX) <= tolerance { edges.insert(.right) }
        if abs(p.y - rect.maxY) <= tolerance { edges.insert(.top) } else if abs(p.y - rect.minY) <= tolerance { edges.insert(.bottom) }
        return edges.isEmpty ? .inside : .edges(edges)
    }

    private func clamp(_ p: CGPoint, to frame: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, frame.minX), frame.maxX), y: min(max(p.y, frame.minY), frame.maxY))
    }
}

struct Edges: OptionSet {
    let rawValue: Int
    static let left = Edges(rawValue: 1)
    static let right = Edges(rawValue: 2)
    static let top = Edges(rawValue: 4)
    static let bottom = Edges(rawValue: 8)

    var cursorPosition: NSCursor.FrameResizePosition {
        switch (contains(.left), contains(.right), contains(.top), contains(.bottom)) {
        case (true, _, true, _): return .topLeft
        case (true, _, _, true): return .bottomLeft
        case (_, true, true, _): return .topRight
        case (_, true, _, true): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .top
        default: return .bottom
        }
    }
}

// MARK: - Overlay window (one per display)

final class RegionOverlayWindow: NSWindow {
    init(screen: NSScreen, session: RegionSession) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        // Set explicitly: by default clicks on fully transparent pixels fall through to the app below.
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = RegionOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), session: session)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class RegionOverlayView: NSView {
    private weak var session: RegionSession?

    init(frame: NSRect, session: RegionSession) {
        self.session = session
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func globalPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let origin = window?.frame.origin ?? .zero
        return CGPoint(x: p.x + origin.x, y: p.y + origin.y)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let session, session.mode == .adjusting else { return }
        session.cursor(at: globalPoint(event)).set()
    }

    override func mouseDown(with event: NSEvent) {
        session?.mouseDown(at: globalPoint(event), screenFrame: window?.frame ?? .zero, clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) { session?.mouseDragged(to: globalPoint(event)) }
    override func mouseUp(with event: NSEvent) { session?.mouseUp() }

    override func draw(_ dirtyRect: NSRect) {
        guard let session, let window else { return }
        let local = session.rect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)

        if session.dimAlpha > 0 {
            NSColor.black.withAlphaComponent(session.dimAlpha).setFill()
            bounds.fill()
        }
        if session.mode == .adjusting {
            // Invisible 1/255 tint so the area itself still receives clicks (to drag/move it).
            NSColor.black.withAlphaComponent(1.0 / 255.0).setFill()
        } else {
            NSColor.clear.setFill() // recording: fully click-through
        }
        local.fill(using: .copy)
        guard bounds.intersects(local.insetBy(dx: -8, dy: -8)) else { return }

        if session.mode == .adjusting {
            NSColor.white.withAlphaComponent(0.9).setStroke()
            let border = NSBezierPath(rect: local.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.setLineDash([4, 3], count: 2, phase: 0)
            border.stroke()
            drawHandles(around: local)
        } else {
            // Red frame drawn just outside the recorded pixels.
            let frame = NSBezierPath(rect: local.insetBy(dx: -1.5, dy: -1.5))
            frame.lineWidth = 2
            frame.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            frame.stroke()
        }
    }

    private func drawHandles(around r: CGRect) {
        let points = [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
        ]
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 2
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.white.setFill()
        for p in points {
            NSBezierPath(ovalIn: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Floating toolbar

final class RegionToolbar: NSPanel {
    var onRecord: (() -> Void)?
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?

    private let stack = NSStackView()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let statusLabel = NSTextField(labelWithString: "")
    private lazy var cancelButton = iconButton("xmark.circle.fill", "Cancel (Esc)", #selector(cancelClicked))
    private lazy var recordButton = makeRecordButton()
    private lazy var stopButton = makeStopButton()
    private var configuredMode: RegionSession.Mode?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true // note: resets `level`, so set level afterwards
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        contentView = background

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        sizeLabel.textColor = .secondaryLabelColor
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func configure(for mode: RegionSession.Mode, size: CGSize) {
        sizeLabel.stringValue = "\(Int(size.width)) × \(Int(size.height))"
        defer {
            stack.layoutSubtreeIfNeeded()
            setContentSize(stack.fittingSize)
        }
        guard mode != configuredMode else { return }
        configuredMode = mode
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch mode {
        case .adjusting:
            [cancelButton, sizeLabel, recordButton].forEach(stack.addArrangedSubview)
        case .starting:
            statusLabel.stringValue = "Starting…"
            stack.addArrangedSubview(statusLabel)
        case .recording:
            setElapsed(0)
            [stopButton, timeLabel].forEach(stack.addArrangedSubview)
        case .stopping:
            statusLabel.stringValue = "Saving…"
            stack.addArrangedSubview(statusLabel)
        }
    }

    func setElapsed(_ seconds: Int) {
        timeLabel.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Below the area if there is room, else above it, else inside its bottom edge.
    func place(near rect: CGRect, in visible: CGRect) {
        let size = frame.size
        let gap: CGFloat = 12
        var x = rect.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        var y = rect.minY - gap - size.height
        if y < visible.minY + 8 {
            y = rect.maxY + gap
            if y + size.height > visible.maxY - 8 {
                y = max(rect.minY + gap, visible.minY + 8)
            }
        }
        setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
    }

    // MARK: Controls

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        let button = NSButton(image: image ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tip
        return button
    }

    private func makeRecordButton() -> NSButton {
        let button = PillButton(title: "Record", symbol: "record.circle", color: .controlAccentColor,
                                target: self, action: #selector(recordClicked))
        button.toolTip = "Start recording (Enter, or ⇧⌘7 again)"
        return button
    }

    private func makeStopButton() -> NSButton {
        let button = PillButton(title: "Stop", symbol: "stop.fill", color: .systemRed,
                                target: self, action: #selector(stopClicked))
        button.toolTip = "Stop recording (⇧⌘6 / ⇧⌘7)"
        return button
    }

    @objc private func recordClicked() { onRecord?() }
    @objc private func cancelClicked() { onCancel?() }
    @objc private func stopClicked() { onStop?() }
}

/// Filled, always-colored button. Standard push buttons render grey in a panel that never becomes key.
private final class PillButton: NSButton {
    private let fill: NSColor

    init(title: String, symbol: String, color: NSColor, target: AnyObject, action: Selector) {
        fill = color
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 8
        imagePosition = .imageLeading
        imageHugsTitle = true
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        contentTintColor = .white
        attributedTitle = NSAttributedString(string: " " + title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 28, height: 30)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateLayer() {
        let color = isHighlighted ? fill.blended(withFraction: 0.2, of: .black) ?? fill : fill
        layer?.backgroundColor = color.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        needsDisplay = true
    }
}
