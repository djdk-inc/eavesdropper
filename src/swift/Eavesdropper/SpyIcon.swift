import AppKit

func spyIcon(listening: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        drawSpy(listening: listening)
        return true
    }
    image.isTemplate = true
    return image
}

func drawSpy(listening: Bool) {
    NSColor.black.setFill()
    let context = NSGraphicsContext.current

    NSBezierPath(roundedRect: NSRect(x: 4.6, y: 10.2, width: 8.8, height: 6.8), xRadius: 3.4, yRadius: 3.4).fill()
    NSBezierPath(roundedRect: NSRect(x: 1.0, y: 9.8, width: 16.0, height: 2.0), xRadius: 1.0, yRadius: 1.0).fill()
    context?.compositingOperation = .clear
    NSBezierPath(rect: NSRect(x: 4.0, y: 12.1, width: 10.0, height: 0.8)).fill()
    context?.compositingOperation = .sourceOver

    for centerX in [5.4, 12.6] {
        NSBezierPath(ovalIn: NSRect(x: centerX - 3.5, y: 2.0, width: 7.0, height: 7.0)).fill()
    }
    NSBezierPath(rect: NSRect(x: 8.6, y: 5.4, width: 0.8, height: 1.2)).fill()
    context?.compositingOperation = .clear
    for centerX in [5.4, 12.6] {
        NSBezierPath(ovalIn: NSRect(x: centerX - 2.0, y: 5.4, width: 1.5, height: 1.9)).fill()
    }
    context?.compositingOperation = .sourceOver

    if listening {
        context?.compositingOperation = .clear
        NSBezierPath(ovalIn: NSRect(x: 11.8, y: 11.8, width: 7.2, height: 7.2)).fill()
        context?.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: NSRect(x: 12.8, y: 12.8, width: 5.2, height: 5.2)).fill()
    }
}
