// Dark Chrome icon: Google ships no dark variant, so macOS's dark icon style leaves Chrome white in the Dock.
// Draws the Chrome logo on a dark squircle and sets it as the app's custom icon.
// Chrome updates replace the bundle and drop the icon: run it again (install.sh runs it).
//   swift desktop/chrome-dark-icon.swift [app path] [--png out.png]
import AppKit

var app = "/Applications/Google Chrome.app"
var pngOut: String?
var args = Array(CommandLine.arguments.dropFirst())
while let a = args.first {
    args.removeFirst()
    if a == "--png", let p = args.first { pngOut = p; args.removeFirst() } else { app = a }
}

let size: CGFloat = 1024
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// macOS icon grid: an 824 pt squircle centered on the 1024 canvas
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

// drop shadow under the tile
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.45))
ctx.addPath(squircle)
ctx.setFillColor(color(0x1c1c1e))
ctx.fillPath()
ctx.restoreGState()

// tile: dark vertical gradient
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
let bg = CGGradient(colorsSpace: rgb, colors: [color(0x3a3a3c), color(0x1c1c1e)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
ctx.restoreGState()

// thin light edge, like the system's dark icons
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(color(0xffffff, 0.12))
ctx.setLineWidth(3)
ctx.strokePath()

// Chrome logo: three sectors whose edges are tangent to the inner circle, 120° apart
let c = CGPoint(x: size / 2, y: size / 2)
let R: CGFloat = 330            // outer radius
let ring: CGFloat = R * 0.4545  // the gap around the center
let dot: CGFloat = R * 0.3636   // the blue center

func pt(_ r: CGFloat, _ deg: CGFloat) -> CGPoint {
    CGPoint(x: c.x + r * cos(deg * .pi / 180), y: c.y + r * sin(deg * .pi / 180))
}
// The edge k is tangent to the ring at angle 90-120k and runs in direction -120k until it meets the outer circle,
// which it does at angle (90-120k) - (90 - asin(ring/R)) = -120k + asin(ring/R).
let lift = asin(ring / R) * 180 / .pi
func tangent(_ k: CGFloat) -> CGFloat { 90 - 120 * k }
func outer(_ k: CGFloat) -> CGFloat { -120 * k + lift }

// sector between edge k (start) and edge k+1 going counterclockwise: red on top (from edge 0 to edge -1)
let sectors: [(from: CGFloat, to: CGFloat, top: UInt32, bottom: UInt32)] = [
    (0, -1, 0xf06d5c, 0xd93025),  // red
    (-1, -2, 0x4ec46d, 0x188038), // green
    (-2, -3, 0xfcd04f, 0xf9ab00), // yellow
]
for s in sectors {
    let p = CGMutablePath()
    p.move(to: pt(ring, tangent(s.from)))
    p.addLine(to: pt(R, outer(s.from)))
    p.addArc(center: c, radius: R, startAngle: outer(s.from) * .pi / 180,
             endAngle: outer(s.to) * .pi / 180, clockwise: false)
    p.addLine(to: pt(ring, tangent(s.to)))
    p.addArc(center: c, radius: ring, startAngle: tangent(s.to) * .pi / 180,
             endAngle: tangent(s.from) * .pi / 180, clockwise: true)
    p.closeSubpath()
    ctx.saveGState()
    ctx.addPath(p)
    ctx.clip()
    let g = CGGradient(colorsSpace: rgb, colors: [color(s.top), color(s.bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: c.y + R), end: CGPoint(x: 0, y: c.y - R), options: [])
    ctx.restoreGState()
}

// blue center
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - dot, y: c.y - dot, width: dot * 2, height: dot * 2))
ctx.clip()
let blue = CGGradient(colorsSpace: rgb, colors: [color(0x5e97f6), color(0x1a73e8)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(blue, start: CGPoint(x: 0, y: c.y + dot), end: CGPoint(x: 0, y: c.y - dot), options: [])
ctx.restoreGState()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
rep.size = NSSize(width: 512, height: 512)

if let out = pngOut {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")
    exit(0)
}

guard FileManager.default.fileExists(atPath: app) else {
    FileHandle.standardError.write("\(app) not found\n".data(using: .utf8)!)
    exit(1)
}
let icon = NSImage(size: rep.size)
icon.addRepresentation(rep)
if NSWorkspace.shared.setIcon(icon, forFile: app, options: []) {
    print("dark icon set on \(app)")
} else {
    FileHandle.standardError.write("could not set the icon on \(app)\n".data(using: .utf8)!)
    exit(1)
}
