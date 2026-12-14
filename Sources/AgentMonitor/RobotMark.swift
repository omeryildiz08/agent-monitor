import AppKit
import SwiftUI

@MainActor
enum RobotMark {
    static let idle = image(attention: false)
    static let attentive = image(attention: true)

    private static func image(attention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let face = NSBezierPath()
            face.lineWidth = 1.45
            face.lineCapStyle = .round
            face.move(to: NSPoint(x: 10, y: 3.7))
            face.line(to: NSPoint(x: 10, y: 5.9))
            face.move(to: NSPoint(x: 3.1, y: 10.6))
            face.line(to: NSPoint(x: 3.1, y: 13.1))
            face.move(to: NSPoint(x: 16.9, y: 10.6))
            face.line(to: NSPoint(x: 16.9, y: 13.1))
            face.move(to: NSPoint(x: 8.2, y: 14.2))
            face.line(to: NSPoint(x: 11.8, y: 14.2))
            face.appendRoundedRect(NSRect(x: 5, y: 6, width: 10, height: 11), xRadius: 3, yRadius: 3)
            face.stroke()

            for x in [6.7, 11.3] {
                NSBezierPath(ovalIn: NSRect(x: x, y: 9.6, width: 2, height: 2)).fill()
            }
            NSBezierPath(ovalIn: NSRect(x: 8.9, y: 1.8, width: 2.2, height: 2.2)).fill()

            if attention {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 13.6, y: 13.6, width: 6.4, height: 6.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 14.8, y: 14.8, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
