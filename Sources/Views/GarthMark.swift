import SwiftUI

/// The Garth mark without the app icon's square: a bonsai on the sill of a cloister arch.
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
        let tree = base.translatedBy(x: 74, y: 187).scaledBy(x: 0.85, y: 0.85)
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
            trunk.move(to: CGPoint(x: 512, y: 704))
            trunk.addCurve(to: CGPoint(x: 524, y: 506), control1: CGPoint(x: 478, y: 630), control2: CGPoint(x: 566, y: 588))
            trunk.addCurve(to: CGPoint(x: 452, y: 428), control1: CGPoint(x: 504, y: 466), control2: CGPoint(x: 474, y: 452))
            var branch = Path()
            branch.move(to: CGPoint(x: 526, y: 566))
            branch.addCurve(to: CGPoint(x: 622, y: 488), control1: CGPoint(x: 572, y: 548), control2: CGPoint(x: 602, y: 524))
            p.addPath(trunk.strokedPath(round(28))); p.addPath(branch.strokedPath(round(17)))
            // the pot and its rim
            p.move(to: CGPoint(x: 404, y: 712)); p.addLine(to: CGPoint(x: 620, y: 712)); p.addLine(to: CGPoint(x: 598, y: 760))
            p.addQuadCurve(to: CGPoint(x: 580, y: 772), control: CGPoint(x: 593, y: 772))
            p.addLine(to: CGPoint(x: 444, y: 772))
            p.addQuadCurve(to: CGPoint(x: 426, y: 760), control: CGPoint(x: 431, y: 772))
            p.closeSubpath()
            p.addRoundedRect(in: CGRect(x: 388, y: 694, width: 248, height: 22), cornerSize: CGSize(width: 11, height: 11))
            return p.applying(tree)
        case .foliage:
            for (cx, cy, rx, ry) in [(436.0, 412.0, 124.0, 58.0), (628.0, 468.0, 92.0, 44.0), (540.0, 330.0, 104.0, 52.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                p.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
            }
            return p.applying(tree)
        }
    }
}
