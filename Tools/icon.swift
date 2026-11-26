import AppKit

// Garth icon: a cypress seen through a single cloister arch at first light.
// Pale stone arch and sill, jade crown, gold trunk, on deep ink green.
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

// a cypress, the tree of cloister gardens, planted on the sill inside the arch
let gold = [rgb(240, 214, 160), rgb(206, 164, 104)]
let trunk = CGMutablePath()
trunk.move(to: CGPoint(x: 512, y: 842)); trunk.addLine(to: CGPoint(x: 512, y: 794))
fill(stroked(trunk, width: 22), gold, from: CGPoint(x: 500, y: 794), to: CGPoint(x: 524, y: 842))
let jade = [rgb(176, 240, 204), rgb(96, 204, 158)]
let crown = CGMutablePath()
crown.move(to: CGPoint(x: 512, y: 352))
crown.addCurve(to: CGPoint(x: 512, y: 810), control1: CGPoint(x: 584, y: 504), control2: CGPoint(x: 596, y: 694))
crown.addCurve(to: CGPoint(x: 512, y: 352), control1: CGPoint(x: 428, y: 694), control2: CGPoint(x: 440, y: 504))
crown.closeSubpath()
fill(crown, jade, from: CGPoint(x: 440, y: 352), to: CGPoint(x: 590, y: 810))

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
