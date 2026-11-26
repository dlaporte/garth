import SwiftUI

/// The Garth mark without the app icon's square: a cypress on the sill of a cloister arch.
/// Drawn from the same geometry as `Tools/icon.swift` (1024-unit design space).
struct GarthMark: View {
    var size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let stone = dark ? [c(246, 238, 218), c(205, 191, 159)] : [c(196, 180, 146), c(150, 133, 100)]
        let gold = dark ? [c(240, 214, 160), c(206, 164, 104)] : [c(222, 182, 116), c(176, 130, 70)]
        let jade = dark ? [c(176, 240, 204), c(96, 204, 158)] : [c(112, 210, 166), c(38, 150, 110)]
        ZStack {
            MarkShape(part: .arch).fill(LinearGradient(colors: stone, startPoint: .topLeading, endPoint: .bottomTrailing))
            MarkShape(part: .wood).fill(LinearGradient(colors: gold, startPoint: .top, endPoint: .bottom))
            MarkShape(part: .foliage).fill(LinearGradient(colors: jade, startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
}

/// One layer of the mark, so each can take its own gradient.
private struct MarkShape: Shape {
    enum Part { case arch, wood, foliage }
    var part: Part

    func path(in rect: CGRect) -> Path {
        let k = rect.width / 700
        let base = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -162, y: -193)
        let round = { (w: CGFloat) in StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
        var p = Path()
        switch part {
        case .arch:
            var line = Path()
            line.move(to: CGPoint(x: 262, y: 862)); line.addLine(to: CGPoint(x: 262, y: 474))
            line.addArc(center: CGPoint(x: 512, y: 474), radius: 250, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            line.addLine(to: CGPoint(x: 762, y: 862))
            var sill = Path(); sill.move(to: CGPoint(x: 196, y: 862)); sill.addLine(to: CGPoint(x: 828, y: 862))
            p.addPath(line.strokedPath(round(36))); p.addPath(sill.strokedPath(round(36)))
            return p.applying(base)
        case .wood:
            var trunk = Path()
            trunk.move(to: CGPoint(x: 512, y: 842)); trunk.addLine(to: CGPoint(x: 512, y: 794))
            return trunk.strokedPath(round(22)).applying(base)
        case .foliage:
            p.move(to: CGPoint(x: 512, y: 352))
            p.addCurve(to: CGPoint(x: 512, y: 810), control1: CGPoint(x: 584, y: 504), control2: CGPoint(x: 596, y: 694))
            p.addCurve(to: CGPoint(x: 512, y: 352), control1: CGPoint(x: 428, y: 694), control2: CGPoint(x: 440, y: 504))
            p.closeSubpath()
            return p.applying(base)
        }
    }
}
