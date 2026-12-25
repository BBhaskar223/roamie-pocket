// Colours and the character, shared by the app, the widgets and the Dynamic Island. They match the Design folder.
import SwiftUI
import UIKit

enum Look {
    static let back = pair(0xF5F6F4, 0x0B100F)
    static let card = pair(0xFFFFFF, 0x171F1D)
    static let ink = pair(0x14201C, 0xEFF5F2)
    static let muted = pair(0x5A6662, 0xA0AEA9)
    static let line = pair(0xE3E7E4, 0x26312E)
    static let accent = pair(0x0B6B55, 0x6FE6C4)
    static let onAccent = pair(0xFFFFFF, 0x06241C)
    static let soft = pair(0xDDF5EC, 0x17382F)
    static let warning = pair(0x8F4300, 0xFFB778)
    static let glow = Color(uiColor: rgb(0x6FE6C4))   // on the island's black
    static let onGlow = Color(uiColor: rgb(0x06241C))

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// What the character shows. Always something real.
enum Mood: String, Codable, Hashable { case calm, listening, thinking, done, needsYou, asleep }

/// One still picture of the character, drawn on a 200 by 200 grid.
struct Face: View {
    var mood: Mood = .calm
    var blink = false
    var shadow = true

    var body: some View {
        Canvas { context, size in Self.draw(context, size, mood: mood, blink: blink, shadow: shadow) }
            .accessibilityLabel("Roamie")
    }

    static func draw(_ original: GraphicsContext, _ size: CGSize, mood: Mood, blink: Bool, shadow: Bool, lift: CGFloat = 0) {
        let scale = min(size.width, size.height) / 200
        var context = original
        context.translateBy(x: (size.width - 200 * scale) / 2, y: (size.height - 200 * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        let dark = Color(uiColor: Look.rgb(0x0B2A22)), body = Color(uiColor: Look.rgb(0x3DD9B0))
        if shadow {
            context.fill(Path(ellipseIn: CGRect(x: 50 + lift, y: 170, width: 100 - lift * 2, height: 12)), with: .color(Look.muted.opacity(0.3)))
        }
        context.translateBy(x: 0, y: -lift)

        var shape = Path()
        shape.move(to: CGPoint(x: 100, y: 36))
        shape.addCurve(to: CGPoint(x: 166, y: 100), control1: CGPoint(x: 144, y: 36), control2: CGPoint(x: 166, y: 58))
        shape.addCurve(to: CGPoint(x: 100, y: 162), control1: CGPoint(x: 166, y: 140), control2: CGPoint(x: 144, y: 162))
        shape.addCurve(to: CGPoint(x: 34, y: 100), control1: CGPoint(x: 56, y: 162), control2: CGPoint(x: 34, y: 140))
        shape.addCurve(to: CGPoint(x: 100, y: 36), control1: CGPoint(x: 34, y: 58), control2: CGPoint(x: 56, y: 36))
        context.fill(shape, with: .color(body))

        var shade = Path()
        shade.move(to: CGPoint(x: 163, y: 82))
        shade.addCurve(to: CGPoint(x: 100, y: 162), control1: CGPoint(x: 171, y: 134), control2: CGPoint(x: 149, y: 162))
        shade.addCurve(to: CGPoint(x: 39, y: 130), control1: CGPoint(x: 68, y: 162), control2: CGPoint(x: 48, y: 151))
        shade.addCurve(to: CGPoint(x: 163, y: 82), control1: CGPoint(x: 79, y: 152), control2: CGPoint(x: 143, y: 138))
        var inside = context
        inside.clip(to: shape)
        inside.fill(shade, with: .color(Color(uiColor: Look.rgb(0x22BC95))))

        var shine = Path()
        shine.move(to: CGPoint(x: 58, y: 66))
        shine.addCurve(to: CGPoint(x: 94, y: 48), control1: CGPoint(x: 66, y: 54), control2: CGPoint(x: 78, y: 49))
        context.stroke(shine, with: .color(Color(uiColor: Look.rgb(0xC9FFEF))), style: StrokeStyle(lineWidth: 7, lineCap: .round))

        for x in [CGFloat(80), 120] { eye(context, x, mood: blink && mood != .done ? .asleep : mood, dark: dark) }
        switch mood {
        case .listening:
            var waves = Path()
            waves.move(to: CGPoint(x: 22, y: 82))
            waves.addQuadCurve(to: CGPoint(x: 22, y: 118), control: CGPoint(x: 13, y: 100))
            waves.move(to: CGPoint(x: 178, y: 82))
            waves.addQuadCurve(to: CGPoint(x: 178, y: 118), control: CGPoint(x: 187, y: 100))
            context.stroke(waves, with: .color(body), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        case .thinking:
            let dots: [(CGFloat, CGFloat, CGFloat)] = [(146, 30, 6), (164, 19, 4.5), (178, 11, 3)]
            for (x, y, r) in dots { dot(context, x, y, r, body) }
        case .needsYou:
            dot(context, 150, 42, 13, Color(uiColor: Look.rgb(0xFF7A45)))
        case .done:
            var smile = Path()
            smile.move(to: CGPoint(x: 90, y: 120))
            smile.addQuadCurve(to: CGPoint(x: 110, y: 120), control: CGPoint(x: 100, y: 129))
            context.stroke(smile, with: .color(dark), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
        case .calm, .asleep: break
        }
    }

    private static func dot(_ context: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color))
    }

    private static func eye(_ context: GraphicsContext, _ x: CGFloat, mood: Mood, dark: Color) {
        func bar(_ rect: CGRect, _ shineX: CGFloat, _ shineY: CGFloat, _ r: CGFloat) {
            context.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: .color(dark))
            dot(context, shineX, shineY, r, .white)
        }
        func arc(_ y: CGFloat, _ bend: CGFloat, _ width: CGFloat) {
            var path = Path()
            path.move(to: CGPoint(x: x - 8, y: y))
            path.addQuadCurve(to: CGPoint(x: x + 8, y: y), control: CGPoint(x: x, y: y + bend))
            context.stroke(path, with: .color(dark), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        switch mood {
        case .calm: bar(CGRect(x: x - 5, y: 86, width: 10, height: 25), x + 1.5, 92, 2.2)
        case .listening: bar(CGRect(x: x - 6, y: 82, width: 12, height: 31), x + 2, 89, 2.6)
        case .thinking: bar(CGRect(x: x + 2, y: 78, width: 10, height: 21), x + 8.5, 83, 2)
        case .done: arc(102, -14, 6)
        case .needsYou: bar(CGRect(x: x - 8, y: 89, width: 16, height: 16), x + 2.5, 93.5, 2.5)
        case .asleep: arc(100, 7, 5)
        }
    }
}
