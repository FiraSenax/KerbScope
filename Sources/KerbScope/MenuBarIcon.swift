import AppKit

enum MenuBarIcon {
    case ready, noTickets, realmMismatch

    // Draw the template at the display's scale. Coordinates are in points from the top left.
    var image: NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.black.set()
            Self.drawCerberus()
            switch self {
            case .ready: break
            case .noTickets: Self.drawSlash(in: context)
            case .realmMismatch: Self.drawWarning(in: context)
            }
            context.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawCerberus() {
        func polygon(_ points: [(CGFloat, CGFloat)]) -> NSBezierPath {
            let path = NSBezierPath()
            for (x, y) in points {
                let point = NSPoint(x: x, y: y)
                if path.isEmpty { path.move(to: point) } else { path.line(to: point) }
            }
            path.close()
            return path
        }

        let heads = polygon([
            (6, 0.5), (9, 3), (13, 3), (16, 0.5), (15, 5.5), (15.5, 9), (14, 10.5),
            (13.5, 12.5), (12, 13.5), (10, 13.5), (8.5, 12.5), (8, 10.5), (6.5, 9), (7, 5.5),
        ])
        heads.append(polygon([(9.5, 10), (12.5, 10), (12, 11.5), (11, 12), (10, 11.5)]))

        // Mirror the profile and the central eye. Cutouts stay transparent in both appearances.
        let side = polygon([
            (5.5, 3.5), (5, 9.5), (7, 11.5), (7.5, 14), (11, 15.5), (11, 17.5),
            (5.5, 16), (4, 12.5), (1, 12), (0, 9), (2.5, 8.5), (3, 6.5),
        ])
        side.appendOval(in: NSRect(x: 3, y: 7.5, width: 1.5, height: 1.5))
        side.append(polygon([(8, 6), (10, 7), (10, 8.5), (8, 8)]))
        heads.append(side)
        side.transform(using: AffineTransform(m11: -1, m12: 0, m21: 0, m22: 1, tX: 22, tY: 0))
        heads.append(side)
        heads.windingRule = .evenOdd
        heads.fill()
    }

    private static func drawSlash(in context: CGContext) {
        let slash = NSBezierPath()
        slash.move(to: NSPoint(x: 3, y: 1.5))
        slash.line(to: NSPoint(x: 19, y: 16.5))
        slash.lineCapStyle = .round
        context.setBlendMode(.clear)
        slash.lineWidth = 5
        slash.stroke()
        context.setBlendMode(.normal)
        slash.lineWidth = 2
        slash.stroke()
    }

    private static func drawWarning(in context: CGContext) {
        context.setBlendMode(.clear)
        let inset = NSRect(x: 10.5, y: 6.5, width: 15, height: 13)
        NSBezierPath(roundedRect: inset, xRadius: 6.5, yRadius: 6.5).fill()
        context.setBlendMode(.normal)
        let badge = NSBezierPath(ovalIn: NSRect(x: 12, y: 8, width: 10, height: 10))
        badge.appendRoundedRect(NSRect(x: 16, y: 9.5, width: 2, height: 4), xRadius: 1, yRadius: 1)
        badge.appendOval(in: NSRect(x: 16, y: 14.5, width: 2, height: 2))
        badge.windingRule = .evenOdd
        badge.fill()
    }
}
