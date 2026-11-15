import AppKit

/// Headphones around a duck's bill. The menu bar uses it directly, and scripts/render-icons.sh draws the app icon from it.
enum QuacklessIcon: Equatable {
    case protecting, ready, off

    /// Shapes use a 36-point square with the origin at the top left.
    static let grid: CGFloat = 36
    static let bandWidth: CGFloat = 2.9
    static let band: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 6, y: 21))
        path.addLine(to: CGPoint(x: 6, y: 17.5))
        path.addArc(center: CGPoint(x: 18, y: 17.5), radius: 12, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        path.addLine(to: CGPoint(x: 30, y: 21))
        return path
    }()
    static let bill = rounded(CGRect(x: 12.8, y: 22, width: 10.4, height: 5.2), radius: 2.6)

    /// The two ear cups, shrunk by `inset` on every side.
    static func cups(inset: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for x in [3, 25.6] as [CGFloat] {
            path.addPath(rounded(CGRect(x: x, y: 18.6, width: 7.4, height: 12.4).insetBy(dx: inset, dy: inset), radius: 3.4 - inset))
        }
        return path
    }

    private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// A template image, so macOS colours it to suit the menu bar.
    func image(description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width / Self.grid, y: rect.height / Self.grid)
            context.setLineCap(.round)
            context.setLineWidth(Self.bandWidth)
            context.addPath(Self.band)
            context.strokePath()
            context.addPath(Self.cups())
            if self != .off { context.addPath(Self.bill) } // The slash would cut it into scraps.
            context.fillPath()
            if self == .protecting { return true }
            context.setBlendMode(.clear)
            context.addPath(Self.cups(inset: 2))
            context.fillPath()
            if self == .ready { return true }
            let slash = [CGPoint(x: 4, y: 3), CGPoint(x: 32, y: 33)]
            context.setLineWidth(8)
            context.strokeLineSegments(between: slash)
            context.setBlendMode(.normal)
            context.setLineWidth(Self.bandWidth)
            context.strokeLineSegments(between: slash)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}
