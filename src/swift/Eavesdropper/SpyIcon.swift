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

    let ghost = NSBezierPath()
    let left = 2.0, right = 16.0, base = 3.4, bump = (right - left) / 3
    ghost.move(to: NSPoint(x: left, y: base))
    ghost.line(to: NSPoint(x: left, y: 9.6))
    ghost.curve(to: NSPoint(x: right, y: 9.6), controlPoint1: NSPoint(x: left, y: 17.8), controlPoint2: NSPoint(x: right, y: 17.8))
    ghost.line(to: NSPoint(x: right, y: base))
    for i in 0..<3 {
        let from = right - Double(i) * bump
        ghost.curve(to: NSPoint(x: from - bump, y: base), controlPoint1: NSPoint(x: from, y: -0.6), controlPoint2: NSPoint(x: from - bump, y: -0.6))
    }
    ghost.close()
    ghost.fill()

    context?.compositingOperation = .clear
    NSBezierPath(ovalIn: NSRect(x: 5.0, y: 8.0, width: 2.8, height: 3.8)).fill()
    NSBezierPath(ovalIn: NSRect(x: 10.2, y: 8.0, width: 2.8, height: 3.8)).fill()
    NSBezierPath(ovalIn: NSRect(x: 7.8, y: 4.6, width: 2.4, height: 2.2)).fill()
    context?.compositingOperation = .sourceOver

    if listening {
        context?.compositingOperation = .clear
        NSBezierPath(ovalIn: NSRect(x: 11.8, y: 11.8, width: 7.2, height: 7.2)).fill()
        context?.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: NSRect(x: 12.8, y: 12.8, width: 5.2, height: 5.2)).fill()
    }
}
