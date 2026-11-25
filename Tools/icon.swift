import AppKit

// Qwensai icon: an enso-like brushed ring (the Q, and the bonsai's canopy) whose tail is the trunk
// sweeping down into a shallow pot. Jade on deep ink green, with a single leaf.
let S: CGFloat = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r/255, green: g/255, blue: b/255, alpha: a) }
func grad(_ c: [CGColor]) -> CGGradient { CGGradient(colorsSpace: cs, colors: c as CFArray, locations: nil)! }

// background
ctx.drawLinearGradient(grad([rgb(16, 46, 42), rgb(6, 20, 20)]), start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])
ctx.drawRadialGradient(grad([rgb(96, 210, 160, 0.20), rgb(96, 210, 160, 0)]), startCenter: CGPoint(x: 480, y: 600), startRadius: 0,
                       endCenter: CGPoint(x: 480, y: 600), endRadius: 560, options: [])

// trunk: a tapered stroke from inside the ring's lower right down to the pot
let gold = [rgb(240, 214, 160), rgb(206, 160, 100)]
let trunk = CGMutablePath()
trunk.move(to: CGPoint(x: 642, y: 440))
trunk.addCurve(to: CGPoint(x: 730, y: 262), control1: CGPoint(x: 700, y: 400), control2: CGPoint(x: 730, y: 340))
trunk.addLine(to: CGPoint(x: 668, y: 262))
trunk.addCurve(to: CGPoint(x: 622, y: 412), control1: CGPoint(x: 668, y: 340), control2: CGPoint(x: 652, y: 384))
trunk.closeSubpath()
ctx.saveGState(); ctx.addPath(trunk); ctx.clip()
ctx.drawLinearGradient(grad(gold), start: CGPoint(x: 560, y: 500), end: CGPoint(x: 720, y: 260), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// brushed ring: outer circle minus an offset inner circle gives a stroke that swells and thins
let c = CGPoint(x: 478, y: 590)
let ring = CGMutablePath()
ring.addEllipse(in: CGRect(x: c.x - 262, y: c.y - 262, width: 524, height: 524))
ring.addEllipse(in: CGRect(x: c.x - 196 + 14, y: c.y - 196 + 20, width: 392, height: 392))
ctx.saveGState()
ctx.addPath(ring); ctx.clip(using: .evenOdd)
ctx.drawLinearGradient(grad([rgb(168, 236, 196), rgb(74, 190, 142), rgb(30, 132, 100)]),
                       start: CGPoint(x: c.x - 200, y: c.y + 260), end: CGPoint(x: c.x + 220, y: c.y - 260), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// pot: a slim shallow bowl
let pot = CGMutablePath()
pot.move(to: CGPoint(x: 548, y: 262)); pot.addLine(to: CGPoint(x: 852, y: 262))
pot.addCurve(to: CGPoint(x: 760, y: 186), control1: CGPoint(x: 846, y: 216), control2: CGPoint(x: 812, y: 186))
pot.addLine(to: CGPoint(x: 640, y: 186))
pot.addCurve(to: CGPoint(x: 548, y: 262), control1: CGPoint(x: 588, y: 186), control2: CGPoint(x: 554, y: 216))
pot.closeSubpath()
ctx.saveGState(); ctx.addPath(pot); ctx.clip()
ctx.drawLinearGradient(grad(gold), start: CGPoint(x: 548, y: 262), end: CGPoint(x: 852, y: 186), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
ctx.addPath(CGPath(roundedRect: CGRect(x: 526, y: 256, width: 348, height: 22), cornerWidth: 11, cornerHeight: 11, transform: nil))
ctx.setFillColor(rgb(246, 226, 180)); ctx.fillPath()

// a single leaf at the ring's upper right
ctx.saveGState()
ctx.translateBy(x: 706, y: 792); ctx.rotate(by: -0.62)
let leaf = CGMutablePath()
leaf.move(to: CGPoint(x: 0, y: 0))
leaf.addCurve(to: CGPoint(x: 132, y: 0), control1: CGPoint(x: 34, y: 52), control2: CGPoint(x: 98, y: 52))
leaf.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: 98, y: -52), control2: CGPoint(x: 34, y: -52))
ctx.addPath(leaf); ctx.setFillColor(rgb(168, 236, 196)); ctx.fillPath()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
