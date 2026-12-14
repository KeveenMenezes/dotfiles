// Shared look of the status items: a small caption on top and one row of values below, drawn into
// non-template 22 pt images with solid (opaque) colors that follow the menu bar's look.
import AppKit
import SwiftUI

// Solid (opaque) gray that follows the menu bar's look when drawn: `dark` on a dark menu bar, `light` on a light one.
func solidGray(_ dark: CGFloat, _ light: CGFloat) -> NSColor {
    NSColor(name: nil) { a in NSColor(white: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light, alpha: 1) }
}

// Load level of a metric: elevated from 70%, critical from 90% (memory uses the kernel's pressure instead).
enum Level {
    case normal, elevated, critical

    init(percent: Double) { self = percent >= 90 ? .critical : percent >= 70 ? .elevated : .normal }

    // Die temperatures: warm from 85 °C, hot from 95 °C.
    init(celsius: Double) { self = celsius >= 95 ? .critical : celsius >= 85 ? .elevated : .normal }

    // kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical
    init(pressure: Int) { self = pressure >= 4 ? .critical : pressure == 2 ? .elevated : .normal }

    // The value's digits, and the chart.
    var lit: NSColor {
        switch self {
        case .normal: return .labelColor
        case .elevated: return .systemOrange
        case .critical: return .systemRed
        }
    }

    var number: NSColor { lit }

    // The small "%" / "°" suffix after a number.
    var unit: NSColor { self == .normal ? solidGray(0.8, 0.3) : lit }

    var color: Color { self == .normal ? .primary : Color(nsColor: lit) }
}

enum Bar {
    static let height: CGFloat = 22
    static let captionFont = NSFont.systemFont(ofSize: 7, weight: .bold)
    static let captionKern: CGFloat = 1.2
    static let captionY: CGFloat = 13.5
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
    static let unitFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)
    static let valueBaseline: CGFloat = 2 // the digits' baseline; their tops stay well below the caption
    static let spacing: CGFloat = 4 // between two values
    static func caption(_ text: String) -> (NSAttributedString, CGFloat) {
        let s = NSAttributedString(string: text, attributes: [
            .font: captionFont, .kern: captionKern, .foregroundColor: solidGray(0.72, 0.4),
        ])
        return (s, s.size().width - captionKern) // no kern after the last letter
    }

    // "47" in the value font followed by a small raised unit ("%" or "°"), colored by its level.
    static func value(_ number: Int, unit: String, level: Level) -> NSAttributedString {
        let s = NSMutableAttributedString(string: "\(number)", attributes: [.font: valueFont, .foregroundColor: level.number])
        s.append(NSAttributedString(string: unit, attributes: [.font: unitFont, .baselineOffset: 3.3, .foregroundColor: level.unit]))
        return s
    }

    // Width of a value slot: the wider of the text and a two-digit template, so the item keeps its width.
    static func slot(_ s: NSAttributedString, unit: String) -> CGFloat {
        max(s.size().width, value(88, unit: unit, level: .normal).size().width).rounded(.up)
    }

    // A status item of values only, under its caption.
    static func image(caption text: String, values: [(NSAttributedString, String)]) -> NSImage {
        let slots = values.map { slot($0.0, unit: $0.1) }
        let rowW = slots.reduce(0, +) + spacing * CGFloat(max(values.count - 1, 0))
        let baseline = valueBaseline
        // The item keeps the slots' width; the actual text is centered in it, under the caption.
        let textW = values.reduce(0) { $0 + $1.0.size().width } + spacing * CGFloat(max(values.count - 1, 0))
        return image(caption: text, rowW: rowW) { x in
            var left = x + ((rowW - textW) / 2).rounded()
            for v in values {
                v.0.draw(at: NSPoint(x: left, y: baseline + valueFont.descender))
                left += v.0.size().width + spacing
            }
        }
    }

    // The status item image: caption centered on top, `row` (of width rowW) centered below.
    static func image(caption text: String, rowW: CGFloat, row: @escaping (CGFloat) -> Void) -> NSImage {
        let (caption, capW) = caption(text)
        let width = ceil(max(capW, rowW)) + 2
        let draw = {
            caption.draw(at: NSPoint(x: (width - capW) / 2, y: captionY))
            row(((width - rowW) / 2).rounded())
        }
        // The menu bar re-renders the item now and then: lay the text out once per look (dark / light) and
        // scale, then reuse the pixels.
        let cache = Rendered()
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { draw(); return true }
            let scale = max(abs(cg.userSpaceToDeviceSpaceTransform.a), 1)
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if cache.image == nil || cache.scale != scale || cache.dark != dark {
                cache.image = cache.render(size: rect.size, scale: scale, draw)
                cache.scale = scale
                cache.dark = dark
            }
            guard let pixels = cache.image else { draw(); return true }
            cg.draw(pixels, in: rect)
            return true
        }
        // Not a template: a template image is drawn translucent (vibrancy), and the grays should be solid.
        // The colors follow the menu bar's light/dark look when drawn.
        image.isTemplate = false
        return image
    }
}

// Numbers in Brazilian Portuguese: decimal comma.
func dec(_ x: Double, _ digits: Int = 1) -> String {
    String(format: "%.\(digits)f", x).replacingOccurrences(of: ".", with: ",")
}

func pct(_ x: Double) -> String { "\(Int(x.rounded()))%" }

func bytes(_ b: UInt64) -> String {
    let mb = Double(b) / 1_048_576
    return mb >= 1024 ? "\(dec(mb / 1024)) GB" : "\(Int(mb.rounded())) MB"
}

// The pixels of one status item image for one look and scale.
final class Rendered {
    var image: CGImage?
    var scale: CGFloat = 0
    var dark = false

    func render(size: NSSize, scale: CGFloat, _ draw: () -> Void) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                         pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
