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

    NSBezierPath(ovalIn: NSRect(x: 2.4, y: 0.6, width: 13.2, height: 12.6)).fill()

    NSBezierPath(roundedRect: NSRect(x: 5.0, y: 11.6, width: 8.0, height: 5.4), xRadius: 2.6, yRadius: 2.6).fill()
    context?.compositingOperation = .clear
    NSBezierPath(roundedRect: NSRect(x: 1.2, y: 10.4, width: 15.6, height: 3.0), xRadius: 1.5, yRadius: 1.5).fill()
    context?.compositingOperation = .sourceOver
    NSBezierPath(roundedRect: NSRect(x: 1.8, y: 11.0, width: 14.4, height: 1.8), xRadius: 0.9, yRadius: 0.9).fill()

    context?.compositingOperation = .clear
    NSBezierPath(ovalIn: NSRect(x: 4.6, y: 3.9, width: 3.8, height: 4.4)).fill()
    NSBezierPath(ovalIn: NSRect(x: 9.6, y: 3.9, width: 3.8, height: 4.4)).fill()
    context?.compositingOperation = .sourceOver

    NSBezierPath(ovalIn: NSRect(x: 5.5, y: 4.2, width: 2.4, height: 3.0)).fill()
    NSBezierPath(ovalIn: NSRect(x: 10.1, y: 4.2, width: 2.4, height: 3.0)).fill()
    context?.compositingOperation = .clear
    NSBezierPath(ovalIn: NSRect(x: 6.6, y: 5.8, width: 0.9, height: 0.9)).fill()
    NSBezierPath(ovalIn: NSRect(x: 11.2, y: 5.8, width: 0.9, height: 0.9)).fill()

    let smile = NSBezierPath()
    smile.move(to: NSPoint(x: 7.8, y: 2.9))
    smile.curve(to: NSPoint(x: 10.2, y: 2.9), controlPoint1: NSPoint(x: 8.4, y: 2.0), controlPoint2: NSPoint(x: 9.6, y: 2.0))
    smile.lineWidth = 0.8
    smile.lineCapStyle = .round
    smile.stroke()
    context?.compositingOperation = .sourceOver

    if listening {
        context?.compositingOperation = .clear
        NSBezierPath(ovalIn: NSRect(x: 11.8, y: 11.8, width: 7.2, height: 7.2)).fill()
        context?.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: NSRect(x: 12.8, y: 12.8, width: 5.2, height: 5.2)).fill()
    }
}
