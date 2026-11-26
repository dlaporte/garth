import AppKit

// Garth icon: a bonsai seen through a single cloister arch at first light.
// Pale stone arch and sill, jade foliage, gold trunk and pot, on deep ink green.
// Usage: swift Tools/icon.swift <output.png>
let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r/255, green: g/255, blue: b/255, alpha: a) }
func grad(_ c: [CGColor]) -> CGGradient { CGGradient(colorsSpace: cs, colors: c as CFArray, locations: nil)! }
let both: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

// work in top-left coordinates, like the design sketch
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

/// Fills a path with a linear gradient.
func fill(_ path: CGPath, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(grad(colors), start: a, end: b, options: both)
    ctx.restoreGState()
}
func stroked(_ path: CGPath, width: CGFloat) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

// ground: deep ink green, with dawn light gathering inside the arch
ctx.drawLinearGradient(grad([rgb(23, 68, 60), rgb(7, 26, 24)]), start: .zero, end: CGPoint(x: 0, y: S), options: [])
ctx.saveGState()
ctx.translateBy(x: 512, y: 576); ctx.scaleBy(x: 1, y: 1.2)
ctx.drawRadialGradient(grad([rgb(243, 217, 160, 0.36), rgb(243, 217, 160, 0)]), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 300, options: [])
ctx.restoreGState()

// centre the arch and tree optically in the square
ctx.translateBy(x: 0, y: -34)

// the arch and its sill, in pale stone
let stone = [rgb(246, 238, 218), rgb(205, 191, 159)]
let arch = CGMutablePath()
arch.move(to: CGPoint(x: 262, y: 862)); arch.addLine(to: CGPoint(x: 262, y: 474))
arch.addArc(center: CGPoint(x: 512, y: 474), radius: 250, startAngle: .pi, endAngle: 0, clockwise: false)
arch.addLine(to: CGPoint(x: 762, y: 862))
fill(stroked(arch, width: 36), stone, from: CGPoint(x: 240, y: 220), to: CGPoint(x: 790, y: 880))
let sill = CGMutablePath(); sill.move(to: CGPoint(x: 196, y: 862)); sill.addLine(to: CGPoint(x: 828, y: 862))
fill(stroked(sill, width: 36), stone, from: CGPoint(x: 196, y: 844), to: CGPoint(x: 828, y: 880))

// the bonsai, set on the sill inside the arch
ctx.saveGState()
ctx.translateBy(x: 74, y: 187); ctx.scaleBy(x: 0.85, y: 0.85)
let gold = [rgb(240, 214, 160), rgb(206, 164, 104)]
let trunk = CGMutablePath()
trunk.move(to: CGPoint(x: 512, y: 704))
trunk.addCurve(to: CGPoint(x: 524, y: 506), control1: CGPoint(x: 478, y: 630), control2: CGPoint(x: 566, y: 588))
trunk.addCurve(to: CGPoint(x: 452, y: 428), control1: CGPoint(x: 504, y: 466), control2: CGPoint(x: 474, y: 452))
fill(stroked(trunk, width: 28), gold, from: CGPoint(x: 440, y: 420), to: CGPoint(x: 560, y: 710))
let branch = CGMutablePath()
branch.move(to: CGPoint(x: 526, y: 566))
branch.addCurve(to: CGPoint(x: 622, y: 488), control1: CGPoint(x: 572, y: 548), control2: CGPoint(x: 602, y: 524))
fill(stroked(branch, width: 17), gold, from: CGPoint(x: 520, y: 480), to: CGPoint(x: 630, y: 570))

let jade = [rgb(176, 240, 204), rgb(96, 204, 158)]
for (cx, cy, rx, ry) in [(540.0, 330.0, 104.0, 52.0), (436.0, 412.0, 124.0, 58.0), (628.0, 468.0, 92.0, 44.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
    fill(CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil), jade,
         from: CGPoint(x: cx - rx, y: cy - ry), to: CGPoint(x: cx + rx, y: cy + ry))
}

let pot = CGMutablePath()
pot.move(to: CGPoint(x: 404, y: 712)); pot.addLine(to: CGPoint(x: 620, y: 712)); pot.addLine(to: CGPoint(x: 598, y: 760))
pot.addQuadCurve(to: CGPoint(x: 580, y: 772), control: CGPoint(x: 593, y: 772))
pot.addLine(to: CGPoint(x: 444, y: 772))
pot.addQuadCurve(to: CGPoint(x: 426, y: 760), control: CGPoint(x: 431, y: 772))
pot.closeSubpath()
fill(pot, gold, from: CGPoint(x: 404, y: 712), to: CGPoint(x: 620, y: 772))
fill(CGPath(roundedRect: CGRect(x: 388, y: 694, width: 248, height: 22), cornerWidth: 11, cornerHeight: 11, transform: nil),
     [rgb(246, 226, 180), rgb(226, 196, 140)], from: CGPoint(x: 388, y: 694), to: CGPoint(x: 636, y: 716))
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
