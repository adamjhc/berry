import AppKit
import BerryCore
import SwiftUI

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(s, radix: 16) ?? 0
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

extension NSColor {
    convenience init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(s, radix: 16) ?? 0
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

typealias Alert = BerryCore.Alert

enum Palette {
    static let leaf = Color(hex: "#4E9A3A")
    static let leafDark = Color(hex: "#2F6B25")
    static let seed = Color(hex: "#F6D365")

    static func berry(_ key: String) -> Color { Color(hex: Roster.species(key).hex) }
}

/// A berry, drawn with SwiftUI Canvas. Each of the four shapes has its own geometry.
struct BerryAvatar: View {
    var berry: String
    var size: CGFloat = 32
    var dimmed = false

    var body: some View {
        let species = Roster.species(berry)
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            ctx.translateBy(x: (sz.width - s) / 2, y: (sz.height - s) / 2)
            BerryDrawing.draw(species, in: &ctx, size: s)
        }
        .frame(width: size, height: size)
        .saturation(dimmed ? 0.15 : 1)
        .opacity(dimmed ? 0.7 : 1)
        .accessibilityLabel(species.name)
    }
}

enum BerryDrawing {
    static func draw(_ species: BerrySpecies, in ctx: inout GraphicsContext, size s: CGFloat) {
        let body = Color(hex: species.hex)
        switch species.shape {
        case .round: round(&ctx, s, body)
        case .drupelet: drupelet(&ctx, s, body)
        case .strawberry: strawberry(&ctx, s, body)
        case .bunch: bunch(&ctx, s, body)
        }
    }

    static func shaded(_ c: Color, center: CGPoint, radius: CGFloat) -> GraphicsContext.Shading {
        .radialGradient(Gradient(colors: [c.mix(with: .white, by: 0.35), c, c.mix(with: .black, by: 0.3)]),
                        center: CGPoint(x: center.x - radius * 0.35, y: center.y - radius * 0.4),
                        startRadius: 0, endRadius: radius * 1.5)
    }

    static func highlight(_ ctx: inout GraphicsContext, _ c: CGPoint, _ r: CGFloat) {
        let h = CGRect(x: c.x - r * 0.55, y: c.y - r * 0.6, width: r * 0.42, height: r * 0.3)
        ctx.fill(Path(ellipseIn: h), with: .color(.white.opacity(0.55)))
    }

    static func leaves(_ ctx: inout GraphicsContext, at p: CGPoint, width w: CGFloat, count: Int = 5) {
        for i in 0..<count {
            let angle = -Double.pi / 2 + (Double(i) - Double(count - 1) / 2) * 0.55
            var path = Path()
            path.move(to: p)
            let tip = CGPoint(x: p.x + cos(angle) * w * 0.5, y: p.y + sin(angle) * w * 0.32 + w * 0.12)
            let c1 = CGPoint(x: p.x + cos(angle - 0.4) * w * 0.3, y: p.y + sin(angle - 0.4) * w * 0.25)
            let c2 = CGPoint(x: p.x + cos(angle + 0.4) * w * 0.3, y: p.y + sin(angle + 0.4) * w * 0.25)
            path.addQuadCurve(to: tip, control: c1)
            path.addQuadCurve(to: p, control: c2)
            ctx.fill(path, with: .color(i % 2 == 0 ? Palette.leaf : Palette.leafDark))
        }
    }

    static func round(_ ctx: inout GraphicsContext, _ s: CGFloat, _ color: Color) {
        let c = CGPoint(x: s / 2, y: s * 0.56)
        let r = s * 0.38
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: shaded(color, center: c, radius: r))
        // Crown (calyx) at the top, like a blueberry's.
        let crown = CGPoint(x: c.x, y: c.y - r * 0.78)
        var star = Path()
        for i in 0..<10 {
            let a = Double(i) * .pi / 5 - .pi / 2
            let rr = i % 2 == 0 ? r * 0.26 : r * 0.1
            let p = CGPoint(x: crown.x + cos(a) * rr, y: crown.y + sin(a) * rr * 0.6)
            if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
        }
        star.closeSubpath()
        ctx.fill(star, with: .color(color.mix(with: .black, by: 0.45)))
        highlight(&ctx, c, r)
        // A tiny leaf.
        var leaf = Path()
        let base = CGPoint(x: crown.x + r * 0.1, y: crown.y - r * 0.08)
        leaf.move(to: base)
        leaf.addQuadCurve(to: CGPoint(x: base.x + r * 0.7, y: base.y - r * 0.5), control: CGPoint(x: base.x + r * 0.1, y: base.y - r * 0.6))
        leaf.addQuadCurve(to: base, control: CGPoint(x: base.x + r * 0.6, y: base.y))
        ctx.fill(leaf, with: .color(Palette.leaf))
    }

    static func drupelet(_ ctx: inout GraphicsContext, _ s: CGFloat, _ color: Color) {
        let d = s * 0.17
        // Rows of drupelets forming a rounded cone.
        let rows: [(y: CGFloat, count: Int, span: CGFloat)] = [
            (0.36, 4, 0.56), (0.50, 5, 0.66), (0.64, 4, 0.56), (0.77, 3, 0.40), (0.88, 1, 0.0),
        ]
        for row in rows {
            for i in 0..<row.count {
                let t = row.count == 1 ? 0.5 : CGFloat(i) / CGFloat(row.count - 1)
                let x = s / 2 - row.span * s / 2 + t * row.span * s
                let c = CGPoint(x: x, y: row.y * s)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2)), with: shaded(color, center: c, radius: d))
                let h = CGRect(x: c.x - d * 0.45, y: c.y - d * 0.55, width: d * 0.45, height: d * 0.35)
                ctx.fill(Path(ellipseIn: h), with: .color(.white.opacity(0.45)))
            }
        }
        leaves(&ctx, at: CGPoint(x: s / 2, y: s * 0.24), width: s * 0.62)
    }

    static func strawberry(_ ctx: inout GraphicsContext, _ s: CGFloat, _ color: Color) {
        var p = Path()
        let top = s * 0.28
        p.move(to: CGPoint(x: s * 0.5, y: s * 0.94))
        p.addCurve(to: CGPoint(x: s * 0.12, y: top + s * 0.08), control1: CGPoint(x: s * 0.28, y: s * 0.86), control2: CGPoint(x: s * 0.08, y: s * 0.55))
        p.addQuadCurve(to: CGPoint(x: s * 0.5, y: top), control: CGPoint(x: s * 0.2, y: top - s * 0.04))
        p.addQuadCurve(to: CGPoint(x: s * 0.88, y: top + s * 0.08), control: CGPoint(x: s * 0.8, y: top - s * 0.04))
        p.addCurve(to: CGPoint(x: s * 0.5, y: s * 0.94), control1: CGPoint(x: s * 0.92, y: s * 0.55), control2: CGPoint(x: s * 0.72, y: s * 0.86))
        let c = CGPoint(x: s * 0.5, y: s * 0.55)
        ctx.fill(p, with: shaded(color, center: c, radius: s * 0.4))
        let seeds: [(CGFloat, CGFloat)] = [(0.3, 0.45), (0.5, 0.42), (0.7, 0.45), (0.38, 0.6), (0.62, 0.6), (0.5, 0.74), (0.26, 0.58), (0.74, 0.58), (0.44, 0.84)]
        for (x, y) in seeds {
            let r = s * 0.022
            ctx.fill(Path(ellipseIn: CGRect(x: x * s - r, y: y * s - r * 1.4, width: r * 2, height: r * 2.8)), with: .color(Palette.seed))
        }
        highlight(&ctx, CGPoint(x: s * 0.42, y: s * 0.5), s * 0.3)
        leaves(&ctx, at: CGPoint(x: s * 0.5, y: top + s * 0.02), width: s * 0.75, count: 6)
    }

    static func bunch(_ ctx: inout GraphicsContext, _ s: CGFloat, _ color: Color) {
        var stem = Path()
        stem.move(to: CGPoint(x: s * 0.5, y: s * 0.1))
        stem.addQuadCurve(to: CGPoint(x: s * 0.45, y: s * 0.55), control: CGPoint(x: s * 0.6, y: s * 0.3))
        ctx.stroke(stem, with: .color(Palette.leafDark), lineWidth: max(1, s * 0.04))
        let berries: [(CGFloat, CGFloat, CGFloat)] = [(0.32, 0.42, 0.15), (0.62, 0.44, 0.15), (0.46, 0.62, 0.17), (0.28, 0.72, 0.14), (0.66, 0.72, 0.15)]
        for (x, y, r) in berries {
            let c = CGPoint(x: x * s, y: y * s)
            let rr = r * s
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)), with: shaded(color, center: c, radius: rr))
            highlight(&ctx, c, rr)
        }
        var leaf = Path()
        let base = CGPoint(x: s * 0.52, y: s * 0.16)
        leaf.move(to: base)
        leaf.addQuadCurve(to: CGPoint(x: s * 0.86, y: s * 0.1), control: CGPoint(x: s * 0.66, y: s * 0.0))
        leaf.addQuadCurve(to: base, control: CGPoint(x: s * 0.72, y: s * 0.24))
        ctx.fill(leaf, with: .color(Palette.leaf))
    }
}

/// Menu bar icon states.
enum MenuIconState: Equatable {
    case idle(running: Bool)
    case paused
    case badge
    case needsYou(hex: String)
    case rateLimited
}

enum MenuIcon {
    static func image(_ state: MenuIconState) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let body = NSRect(x: 3.5, y: 4.5, width: 12, height: 12)
            let bodyPath = NSBezierPath(ovalIn: body)
            // Calyx / leaf
            let leaf = NSBezierPath()
            leaf.move(to: NSPoint(x: 9.5, y: 5.2))
            leaf.curve(to: NSPoint(x: 15.2, y: 1.2), controlPoint1: NSPoint(x: 10.5, y: 1.6), controlPoint2: NSPoint(x: 13, y: 0.8))
            leaf.curve(to: NSPoint(x: 9.5, y: 5.2), controlPoint1: NSPoint(x: 14.6, y: 3.6), controlPoint2: NSPoint(x: 12, y: 5.2))
            let stem = NSBezierPath()
            stem.move(to: NSPoint(x: 9.5, y: 5.2))
            stem.line(to: NSPoint(x: 8.6, y: 1.8))
            stem.lineWidth = 1.3
            stem.lineCapStyle = .round

            switch state {
            case .needsYou(let hex):
                NSColor(hex: hex).setFill()
                bodyPath.fill()
                NSColor.white.withAlphaComponent(0.5).setFill()
                NSBezierPath(ovalIn: NSRect(x: 6, y: 7, width: 3.2, height: 2.2)).fill()
                NSColor(srgbRed: 0.3, green: 0.6, blue: 0.23, alpha: 1).setFill()
                NSColor(srgbRed: 0.3, green: 0.6, blue: 0.23, alpha: 1).setStroke()
                leaf.fill()
                stem.stroke()
            case .paused:
                NSColor.black.setStroke()
                bodyPath.lineWidth = 1.4
                NSBezierPath(ovalIn: body.insetBy(dx: 0.7, dy: 0.7)).stroke()
                stem.stroke()
                leaf.lineWidth = 1
                leaf.stroke()
            default:
                NSColor.black.setFill()
                NSColor.black.setStroke()
                bodyPath.fill()
                leaf.fill()
                stem.stroke()
                // Seeds cut out of the body so it reads as a berry, not a dot.
                if let ctx = NSGraphicsContext.current {
                    ctx.compositingOperation = .clear
                    for (x, y) in [(7.0, 9.0), (11.0, 9.5), (9.0, 12.5), (12.5, 13.0), (6.5, 13.0)] {
                        NSBezierPath(ovalIn: NSRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)).fill()
                    }
                    ctx.compositingOperation = .sourceOver
                }
                if case .idle(true) = state {
                    // Running: a small arc above the leaf.
                    let arc = NSBezierPath()
                    arc.appendArc(withCenter: NSPoint(x: 4.2, y: 3.6), radius: 2.6, startAngle: 180, endAngle: 300)
                    arc.lineWidth = 1.2
                    arc.stroke()
                }
            }
            switch state {
            case .badge:
                if let ctx = NSGraphicsContext.current {
                    ctx.compositingOperation = .clear
                    NSBezierPath(ovalIn: NSRect(x: 13.2, y: 10.2, width: 7.6, height: 7.6)).fill()
                    ctx.compositingOperation = .sourceOver
                }
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 14.5, y: 11.5, width: 5, height: 5)).fill()
            case .rateLimited:
                if let ctx = NSGraphicsContext.current {
                    ctx.compositingOperation = .clear
                    NSBezierPath(rect: NSRect(x: 13, y: 8.5, width: 7, height: 9.5)).fill()
                    ctx.compositingOperation = .sourceOver
                }
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: 15.6, y: 9.2, width: 2, height: 5.6), xRadius: 1, yRadius: 1).fill()
                NSBezierPath(ovalIn: NSRect(x: 15.6, y: 15.6, width: 2, height: 2)).fill()
            default:
                break
            }
            return true
        }
        if case .needsYou = state { img.isTemplate = false } else { img.isTemplate = true }
        return img
    }
}

/// Renders the app icon (used by scripts/make-icon to produce AppIcon.icns).
struct AppIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: "#FCE9F1"), Color(hex: "#F6C6DA")], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
            BerryAvatar(berry: "raspberry", size: 580)
                .shadow(color: .black.opacity(0.18), radius: 20, y: 12)
        }
        .frame(width: 1024, height: 1024)
    }
}
