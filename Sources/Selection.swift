import AppKit

/// Full-screen overlay (one window per display) to drag out a capture area, like ⌘⇧4.
final class SelectionController {
    private var windows: [OverlayWindow] = []
    private var completion: ((CGRect?) -> Void)?
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?

    var isActive: Bool { completion != nil }

    /// Calls completion with the selected rect in global Cocoa coordinates, or nil if cancelled.
    func begin(completion: @escaping (CGRect?) -> Void) {
        guard !isActive else { return }
        self.completion = completion
        previousApp = NSWorkspace.shared.frontmostApplication

        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen, controller: self)
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let keyWindow = windows.first { $0.frame.contains(mouse) } ?? windows.first
        keyWindow?.makeKey()
        keyWindow?.makeFirstResponder(keyWindow?.contentView)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.finish(nil)
                return nil
            }
            return event
        }
    }

    func finish(_ rect: CGRect?) {
        guard let completion else { return }
        self.completion = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        // Give focus back to the app the user was working in.
        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }
        previousApp = nil
        completion(rect)
    }

    /// Clears in-progress drags on other displays when a new drag starts.
    func dragStarted(in view: SelectionView) {
        for window in windows {
            if let other = window.contentView as? SelectionView, other !== view { other.reset() }
        }
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen, controller: SelectionController) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), controller: controller)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    private weak var controller: SelectionController?
    private var start: NSPoint?
    private var current: NSPoint?

    init(frame: NSRect, controller: SelectionController) {
        self.controller = controller
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let start, let current else { return nil }
        return NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(start.x - current.x), height: abs(start.y - current.y)).integral
    }

    func reset() {
        start = nil
        current = nil
        needsDisplay = true
    }

    private func clamped(_ p: NSPoint) -> NSPoint {
        NSPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        controller?.dragStarted(in: self)
        start = clamped(convert(event.locationInWindow, from: nil))
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = clamped(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let rect = selection, rect.width >= 8, rect.height >= 8, let window else {
            reset()
            return
        }
        let global = rect.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        controller?.finish(global)
    }

    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()

        if let rect = selection {
            NSColor.clear.setFill()
            rect.fill(using: .copy)
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
            path.lineWidth = 1
            path.stroke()
            drawLabel("\(Int(rect.width)) × \(Int(rect.height))", near: rect)
        } else {
            drawHint()
        }
    }

    private func drawLabel(_ text: String, near rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 6
        var origin = NSPoint(x: rect.maxX - size.width - pad * 2, y: rect.minY - size.height - pad * 2 - 4)
        if origin.y < bounds.minY { origin.y = rect.minY + 4 }
        origin.x = max(origin.x, bounds.minX + 4)
        let box = NSRect(origin: origin, size: NSSize(width: size.width + pad * 2, height: size.height + pad))
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + pad, y: box.minY + pad / 2), withAttributes: attrs)
    }

    private func drawHint() {
        guard let window, window.frame.contains(NSEvent.mouseLocation) || window.isKeyWindow else { return }
        let text = "Drag to select an area to record  ·  Esc to cancel"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let box = NSRect(x: bounds.midX - size.width / 2 - 12, y: bounds.midY - size.height / 2 - 8,
                         width: size.width + 24, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + 12, y: box.minY + 8), withAttributes: attrs)
    }
}
