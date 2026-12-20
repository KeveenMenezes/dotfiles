// The keymap window — the Crosses layers drawn on the keyboard's physical layout (LEFT_KEYS in Crosses.swift,
// the right half mirrored), in black: dark glass (the system's blur, made stronger and darkened, with a specular rim
// and a sheen along the top drawn on it), each half's plate traced as a hairline outline, matte engraved keys, white labels and a single accent, amber, for
// holds and for the key holding the layer. Always dark and the material pinned to its active state, so it looks the
// same focused or not, in light or dark mode; `--render` draws the same with the background in its solid tone. A
// transparent key shows, faint, the Base key it falls through to; switching layer ripples the labels out from the
// key holding the new layer.
// Opened by "Mapa de teclas…" in the CROSSES menu, the global ⌃⌥K or
// `menubar --toggle-keymap` (herdr's prefix+ctrl+k, the keyboard's "mapa" key); the last two also close it.
// ←/→ or h/l switch layer, 1–9 jump to one, a click on a tab picks it, esc or q close. The keymap comes from
// Keymap.swift and is read again on every opening and whenever the file changes while the window is open.
import AppKit
import Carbon.HIToolbox

// What a key press does in the window.
enum KeymapNav: Equatable {
    case select(Int), close, none

    static func action(chars: String, keyCode: UInt16, index: Int, count: Int) -> KeymapNav {
        switch Int(keyCode) {
        case kVK_Escape: return .close
        case kVK_LeftArrow: return count > 0 ? .select((index - 1 + count) % count) : .none
        case kVK_RightArrow: return count > 0 ? .select((index + 1) % count) : .none
        default: break
        }
        switch chars {
        case "q": return .close
        case "h": return count > 0 ? .select((index - 1 + count) % count) : .none
        case "l": return count > 0 ? .select((index + 1) % count) : .none
        default:
            if let n = Int(chars), (1...9).contains(n), n <= count { return .select(n - 1) }
            return .none
        }
    }
}

// The keys of one half: (index in the keymap's 42 entries, x, y) in key units, y down. The keymap lists each
// row left to right across both halves (6 + 6), then the thumbs (3 + 3). The right half mirrors LEFT_KEYS: its
// column j is the mirror of the left column 5 - j, its thumb j the mirror of the left thumb 2 - j.
func halfKeys(right: Bool) -> [(Int, CGFloat, CGFloat)] {
    var out: [(Int, CGFloat, CGFloat)] = []
    for row in 0..<3 {
        for j in 0..<6 {
            let (x, y) = LEFT_KEYS[row * 6 + (right ? 5 - j : j)]
            out.append((row * 12 + (right ? 6 : 0) + j, right ? HALF_W - 1 - x : x, y))
        }
    }
    for j in 0..<3 {
        let (x, y) = LEFT_KEYS[18 + (right ? 2 - j : j)]
        out.append((36 + (right ? 3 : 0) + j, right ? HALF_W - 1 - x : x, y))
    }
    return out
}

// The look: matte black and one accent, amber, for what holds or is held. Fixed colors, not the system's
// semantic ones, so the window is the same in light and dark mode, focused or not, and in `--render`.
enum Obsidian {
    static func white(_ a: CGFloat) -> NSColor { NSColor(white: 1, alpha: a) }
    static let panel = NSColor(srgbRed: 0.043, green: 0.043, blue: 0.047, alpha: 1) // #0B0B0C, the darkest tone
    // In the window the panel is the system's translucent material, lightly darkened by this black on top; `--render`
    // has no compositor to blur with, so it paints `solidTint`, the tone that gives over a dark desktop.
    static let tint = NSColor(white: 0, alpha: 0.45)
    static let solidTint = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.08, alpha: 1)
    static let cap = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.122, alpha: 1) // #1C1C1F, a step above the case
    static let capEdge = NSColor(srgbRed: 0.016, green: 0.016, blue: 0.02, alpha: 1)
    static let text = NSColor(srgbRed: 0.902, green: 0.902, blue: 0.902, alpha: 1) // #E6E6E6
    static let amber = NSColor(srgbRed: 0.784, green: 0.537, blue: 0.227, alpha: 1) // #C8893A
    static let cornerRadius: CGFloat = 26
    static let keyRadius: CGFloat = 8
}

// What one key shows: its key on the layer on screen and, for a transparent key, the Base layer's label at the
// same position (what the key really does there).
struct KeyFace: Equatable {
    var key: KeymapKey
    var ghost: String?
}

final class KeymapView: NSView {
    static let ux: CGFloat = 68, uy: CGFloat = 58 // a key unit: a little wider than tall, like the CROSSES item
    static let mid: CGFloat = 64 // between the halves
    static let margin: CGFloat = 40
    static let tabsY: CGFloat = 30
    static let boardTop: CGFloat = 92
    static let gap: CGFloat = 8
    static let baseLayer = "Base" // the bottom layer: transparent keys fall through to it
    static var halfW: CGFloat { HALF_W * ux }
    static var halfH: CGFloat { HALF_H * uy }
    static var size: NSSize { NSSize(width: 2 * halfW + mid + 2 * margin, height: boardTop + halfH + 70) }

    var keymap: Keymap? { didSet { rebuild() } }
    var error: String? { didSet { rebuild() } }
    var lag: Int? { didSet { needsDisplay = true } } // firmware commits the keyboard lacks (Firmware.swift)
    private(set) var index = 0
    var onClose: () -> Void = {}
    var solidBackground = false { didSet { needsDisplay = true } } // `--render`: see Obsidian.tint
    private let tabs = KeymapTabs()
    private var keys: [Int: KeyView] = [:]
    private var generation = 0 // a newer layer switch drops the older one's pending wave steps

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for i in 0..<42 {
            let k = KeyView()
            keys[i] = k
            addSubview(k)
        }
        tabs.onSelect = { [weak self] in self?.select($0, animated: true) }
        addSubview(tabs)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false } // the corners outside the rounded panel are clear
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var names: [String] { keymap?.names ?? [] }

    // Shows layer i; animated, the labels change in a wave (see updateKeys) and the tab underline slides.
    func select(_ i: Int, animated: Bool) {
        guard names.indices.contains(i) else { return }
        let changed = i != index
        index = i
        tabs.select(i, animated: animated && changed)
        updateKeys(animated: animated && changed)
    }

    private func rebuild() {
        index = min(index, max(names.count - 1, 0))
        tabs.set(names: names, index: index)
        updateKeys(animated: false)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        tabs.maxWidth = bounds.width - 2 * Self.margin
        let w = tabs.fittingWidth
        tabs.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: Self.tabsY, width: w, height: KeymapTabs.height)
        for (i, r) in Self.keyRects(width: bounds.width) { keys[i]?.frame = r }
    }

    // Every key's rect in a view this wide, by its index in the keymap's 42 entries.
    static func keyRects(width: CGFloat) -> [Int: NSRect] {
        let x0 = boardX(width: width)
        var out: [Int: NSRect] = [:]
        for right in [false, true] {
            let ox = right ? x0 + halfW + mid : x0
            for (i, x, y) in halfKeys(right: right) {
                out[i] = NSRect(x: ox + x * ux, y: boardTop + y * uy, width: ux, height: uy).insetBy(dx: gap / 2, dy: gap / 2)
            }
        }
        return out
    }

    static func boardX(width: CGFloat) -> CGFloat { ((width - (2 * halfW + mid)) / 2).rounded() }

    // The faces of a layer's keys: a transparent key gets the Base layer's tap at its position as a ghost.
    static func faces(layer: [KeymapKey], base: [KeymapKey]?) -> [KeyFace] {
        layer.indices.map { i in
            let k = layer[i]
            guard k.isTrans, let base, base.indices.contains(i), !base[i].isTrans, !base[i].tap.isEmpty else { return KeyFace(key: k, ghost: nil) }
            return KeyFace(key: k, ghost: base[i].tap)
        }
    }

    // How long each key waits before changing, growing with its distance from `origin`: 0 at the origin, `spread`
    // for the farthest key.
    static func waveDelays(_ rects: [Int: NSRect], from origin: NSPoint, spread: TimeInterval) -> [Int: TimeInterval] {
        let d = rects.mapValues { hypot($0.midX - origin.x, $0.midY - origin.y) }
        let far = d.values.max() ?? 0
        return d.mapValues { far > 0 ? spread * $0 / far : 0 }
    }

    // The keys show the layer on screen. Animated, each key crossfades to the new layer after a delay that grows
    // with its distance from the key holding the new layer (from the board's center when none does, as on Base),
    // so the change ripples out from the finger that made it; with Reduce Motion all keys crossfade at once.
    private func updateKeys(animated: Bool) {
        generation += 1
        guard let keymap, names.indices.contains(index), let layer = keymap.layers[names[index]] else {
            keys.values.forEach { $0.isHidden = true }
            return
        }
        let faces = Self.faces(layer: layer, base: keymap.layers[Self.baseLayer])
        let rects = Self.keyRects(width: bounds.width)
        var delays: [Int: TimeInterval] = [:]
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let x0 = Self.boardX(width: bounds.width)
            let center = NSPoint(x: x0 + Self.halfW + Self.mid / 2, y: Self.boardTop + Self.halfH / 2)
            let origin = layer.firstIndex(where: \.isHeld).flatMap { rects[$0] }.map { NSPoint(x: $0.midX, y: $0.midY) } ?? center
            delays = Self.waveDelays(rects, from: origin, spread: 0.1)
        }
        let fade: TimeInterval = animated ? 0.11 : 0
        let g = generation
        for (i, v) in keys {
            v.isHidden = false
            let face = faces[i]
            let d = delays[i] ?? 0
            if d <= 0.004 { v.show(face, fade: fade); continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                guard self?.generation == g else { return }
                v.show(face, fade: fade)
            }
        }
    }

    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty == false { super.keyDown(with: e); return }
        switch KeymapNav.action(chars: e.charactersIgnoringModifiers ?? "", keyCode: e.keyCode, index: index, count: names.count) {
        case .select(let i): select(i, animated: true)
        case .close: onClose()
        case .none: super.keyDown(with: e)
        }
    }

    override func cancelOperation(_ sender: Any?) { onClose() }

    // MARK: drawing

    // The panel (the translucent material darkened, drawn as glass), each half's plate as a hairline outline, the
    // hint line; the keys and the tabs are subviews.
    override func draw(_ dirtyRect: NSRect) {
        let r = Obsidian.cornerRadius
        (solidBackground ? Obsidian.solidTint : Obsidian.tint).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
        glass()

        let hintY = Self.boardTop + Self.halfH + 36
        if keymap != nil, names.indices.contains(index) {
            let x0 = Self.boardX(width: bounds.width)
            plate(NSPoint(x: x0, y: Self.boardTop), right: false)
            plate(NSPoint(x: x0 + Self.halfW + Self.mid, y: Self.boardTop), right: true)
            hint("←  →   ·   1–\(min(names.count, 9))   ·   esc", y: hintY)
            if let lag { lagNote(FirmwareLag.text(lag), y: hintY) }
        } else {
            let msg = NSAttributedString(string: error ?? "Carregando…", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Obsidian.white(0.55),
                .paragraphStyle: Self.centered(.byWordWrapping),
            ])
            let box = NSRect(x: Self.margin, y: Self.boardTop + Self.halfH / 2 - 30, width: bounds.width - 2 * Self.margin, height: 60)
            msg.draw(with: box, options: [.usesLineFragmentOrigin])
            hint("esc", y: hintY)
        }
    }

    // "firmware atrás: N commits": small, amber, at the right end of the hint line — the map shows keys the
    // keyboard does not have yet.
    private func lagNote(_ s: String, y: CGFloat) {
        let a = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .kern: 0.6, .foregroundColor: Obsidian.amber.withAlphaComponent(0.8),
        ])
        a.draw(at: NSPoint(x: (bounds.width - Self.margin - a.size().width).rounded(), y: y))
    }

    private func hint(_ s: String, y: CGFloat) {
        let a = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .kern: 0.6, .foregroundColor: Obsidian.white(0.26),
        ])
        a.draw(at: NSPoint(x: ((bounds.width - a.size().width) / 2).rounded(), y: y))
    }

    // One half's plate, drawn like a technical drawing: the union of every key's cell grown past the gaps, so it
    // traces the staggered outline (the thumbs make their own island), as a hairline over an almost invisible fill.
    // The glass, drawn so it never depends on focus (the system's Liquid Glass goes frosted when the panel loses it):
    // a soft sheen along the top edge, inside, and a specular rim, bright at the top left and fading out at the bottom.
    private func glass() {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let r = Obsidian.cornerRadius
        let space = CGColorSpaceCreateDeviceRGB()
        func gradient(_ stops: [(CGFloat, CGFloat)]) -> CGGradient {
            CGGradient(colorsSpace: space, colors: stops.map { NSColor(white: 1, alpha: $0.1).cgColor } as CFArray,
                       locations: stops.map(\.0))!
        }
        cg.saveGState()
        cg.addPath(CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil))
        cg.clip()
        cg.drawLinearGradient(gradient([(0, 0.07), (0.45, 0.015), (1, 0)]),
                              start: CGPoint(x: 0, y: bounds.minY), end: CGPoint(x: 0, y: bounds.minY + 56), options: [])
        cg.restoreGState()

        cg.saveGState()
        let rim = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: r - 0.5, cornerHeight: r - 0.5,
                         transform: nil)
        cg.addPath(rim.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .round, miterLimit: 10))
        cg.clip()
        // Top left to bottom right (the view is flipped: the top is minY).
        cg.drawLinearGradient(gradient([(0, 0.42), (0.35, 0.16), (0.75, 0.05), (1, 0.03)]),
                              start: CGPoint(x: bounds.minX + bounds.width * 0.2, y: bounds.minY),
                              end: CGPoint(x: bounds.maxX - bounds.width * 0.2, y: bounds.maxY), options: [])
        cg.restoreGState()
    }

    private func plate(_ o: NSPoint, right: Bool) {
        let grow: CGFloat = 6, radius: CGFloat = Obsidian.keyRadius + 6
        var outline: CGPath?
        for (_, x, y) in halfKeys(right: right) {
            let cell = NSRect(x: o.x + x * Self.ux, y: o.y + y * Self.uy, width: Self.ux, height: Self.uy).insetBy(dx: -grow, dy: -grow)
            let p = CGPath(roundedRect: cell, cornerWidth: radius, cornerHeight: radius, transform: nil)
            outline = outline.map { $0.union(p) } ?? p
        }
        guard let outline, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.setFillColor(Obsidian.white(0.014).cgColor)
        ctx.fillPath()
        ctx.translateBy(x: 0.5, y: 0.5) // on the pixel grid at 1x; harmless at 2x
        ctx.addPath(outline)
        ctx.setStrokeColor(Obsidian.white(0.07).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func centered(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = mode
        return p
    }

    // A key, engraved rather than raised: a matte cap with a 1pt line of light along its top and a darker edge
    // below. The tap in the middle, the hold (small caps, amber) at the bottom. A transparent key shows what it
    // falls through to, faint, with a dot in its corner; the key holding the layer gets a thin amber ring with a
    // soft glow inside, the only glow on screen.
    static func drawKey(_ f: KeyFace, in r: NSRect) {
        let k = f.key, radius = Obsidian.keyRadius
        let outer = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        Obsidian.capEdge.setFill()
        outer.fill()
        var capRect = r
        capRect.size.height -= 1.5
        let cap = NSBezierPath(roundedRect: capRect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        cap.addClip()
        (k.isTrans ? Obsidian.white(0.025) : Obsidian.white(0.07)).setFill()
        cap.fill()
        let body = NSBezierPath(roundedRect: capRect.offsetBy(dx: 0, dy: 1), xRadius: radius, yRadius: radius)
        (k.isTrans ? Obsidian.panel : Obsidian.cap).setFill()
        body.fill()
        if k.isHeld {
            // the glow: a shadow cast inward by a fill around the cap, clipped to the cap
            let around = NSBezierPath(rect: r.insetBy(dx: -24, dy: -24))
            around.append(cap)
            around.windingRule = .evenOdd
            let glow = NSShadow()
            glow.shadowColor = Obsidian.amber.withAlphaComponent(0.42)
            glow.shadowBlurRadius = 10
            glow.shadowOffset = .zero
            glow.set()
            Obsidian.capEdge.setFill()
            around.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        if k.isHeld {
            let ring = NSBezierPath(roundedRect: capRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            ring.lineWidth = 1
            Obsidian.amber.withAlphaComponent(0.9).setStroke()
            ring.stroke()
        }
        label(f, in: capRect)
    }

    private static func label(_ f: KeyFace, in r: NSRect) {
        let k = f.key
        let inner = r.insetBy(dx: 5, dy: 4)
        if k.isTrans {
            Obsidian.white(0.22).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - 8.5, y: r.minY + 6, width: 2.5, height: 2.5)).fill()
            if let g = f.ghost {
                fit(g, in: inner, sizes: stride(from: 14, through: 8, by: -0.5), weight: .regular, kern: 0,
                    color: Obsidian.text.withAlphaComponent(0.18), lines: 3)
            }
            return
        }
        let text = k.isHeld ? Obsidian.amber : Obsidian.text
        var tapBox = inner
        if !k.hold.isEmpty {
            let holdH: CGFloat = 12
            tapBox.size.height -= holdH
            let holdBox = NSRect(x: inner.minX, y: inner.maxY - holdH, width: inner.width, height: holdH)
            fit(k.hold.uppercased(), in: holdBox, sizes: stride(from: 8.5, through: 6.5, by: -0.5), weight: .semibold, kern: 0.7,
                color: Obsidian.amber.withAlphaComponent(0.85), lines: 1)
        }
        let tap = k.tap.isEmpty && k.isHeld ? "●" : k.tap
        guard !tap.isEmpty else { return }
        fit(tap, in: tapBox, sizes: stride(from: 14, through: 8, by: -0.5), weight: .semibold, kern: 0, color: text, lines: 3)
    }

    // Draws text centered in box at the largest size that fits without breaking a word (up to `lines` lines);
    // when nothing fits, at the smallest size, truncated.
    static func fit(_ s: String, in box: NSRect, sizes: StrideThrough<CGFloat>, weight: NSFont.Weight, kern: CGFloat, color: NSColor, lines: Int) {
        func attrs(_ size: CGFloat, _ mode: NSLineBreakMode) -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size, weight: weight), .kern: kern, .foregroundColor: color, .paragraphStyle: centered(mode)]
        }
        let words = s.split(separator: " ").map(String.init)
        for size in sizes {
            let a = attrs(size, .byWordWrapping)
            let font = a[.font] as! NSFont
            let lineH = ceil(font.ascender - font.descender + font.leading)
            guard words.allSatisfy({ NSAttributedString(string: $0, attributes: a).size().width - kern <= box.width }) else { continue }
            let str = NSAttributedString(string: s, attributes: a)
            let h = ceil(str.boundingRect(with: NSSize(width: box.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
            guard h <= box.height, h <= lineH * CGFloat(lines) + 1 else { continue }
            str.draw(with: NSRect(x: box.minX + kern / 2, y: box.midY - h / 2, width: box.width, height: h), options: [.usesLineFragmentOrigin])
            return
        }
        let small = Array(sizes).last ?? 8
        let str = NSAttributedString(string: s, attributes: attrs(small, .byTruncatingTail))
        let h = ceil(str.size().height)
        str.draw(with: NSRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

// One key (its own layer, so it can crossfade on its own when the layer changes).
final class KeyView: NSView {
    private(set) var face: KeyFace?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks and drags go to the window

    func show(_ f: KeyFace?, fade: TimeInterval) {
        guard f != face else { return }
        if fade > 0, let layer {
            let t = CATransition()
            t.type = .fade
            t.duration = fade
            t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(t, forKey: "fade")
        }
        face = f
        needsDisplay = true
        if fade > 0 { displayIfNeeded() }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let face { KeymapView.drawKey(face, in: bounds) }
    }
}

// The layer tabs: "CROSSES", a hairline, then each layer's number and name in small caps; the one on screen in
// white with an amber underline that slides to the next one. A click picks a layer.
final class KeymapTabs: NSView {
    static let height: CGFloat = 24
    static let spacing: CGFloat = 26 // between tabs; less when they would not fit in maxWidth
    var maxWidth = CGFloat.greatestFiniteMagnitude { didSet { needsDisplay = true; placeUnderline(animated: false) } }
    private(set) var names: [String] = []
    private(set) var index = 0
    var onSelect: (Int) -> Void = { _ in }
    private let underline = FillView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        underline.color = Obsidian.amber
        addSubview(underline)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(names: [String], index: Int) {
        self.names = names
        self.index = index
        needsDisplay = true
        superview?.needsLayout = true
        placeUnderline(animated: false)
    }

    func select(_ i: Int, animated: Bool) {
        index = i
        needsDisplay = true
        placeUnderline(animated: animated)
    }

    private static let title = NSAttributedString(string: "CROSSES", attributes: [
        .font: NSFont.systemFont(ofSize: 10, weight: .bold), .kern: 2.4, .foregroundColor: Obsidian.white(0.24),
    ])
    private static let nameKern: CGFloat = 1.5
    private static let sepGap: CGFloat = 16

    private func nameText(_ i: Int) -> NSAttributedString {
        NSAttributedString(string: names[i].uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .kern: Self.nameKern,
            .foregroundColor: Obsidian.white(i == index ? 0.92 : 0.4),
        ])
    }

    private func numText(_ i: Int) -> NSAttributedString? {
        guard i < 9 else { return nil }
        return NSAttributedString(string: "\(i + 1)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: Obsidian.white(i == index ? 0.45 : 0.2),
        ])
    }

    // Each tab's number and name rects (x along the line, top at the text's top), and where a click picks it.
    struct Item { var num: NSRect?; var name: NSRect; var hit: NSRect }

    private var textTop: CGFloat { 4 }

    func items() -> [Item] {
        let lead = Self.title.size().width + 2 * Self.sepGap + 1
        let tabsW = names.indices.reduce(CGFloat(0)) { $0 + nameText($1).size().width - Self.nameKern + (numText($1).map { $0.size().width + 6 } ?? 0) }
        let spacing = names.count > 1 ? max(8, min(Self.spacing, (maxWidth - lead - tabsW) / CGFloat(names.count - 1))) : Self.spacing
        var x = lead
        var out: [Item] = []
        for i in names.indices {
            let start = x
            var num: NSRect?
            if let n = numText(i) {
                let s = n.size()
                num = NSRect(x: x, y: textTop + 1.5, width: s.width, height: s.height)
                x += s.width + 6
            }
            let s = nameText(i).size()
            let name = NSRect(x: x, y: textTop, width: s.width, height: s.height)
            x += s.width
            out.append(Item(num: num, name: name, hit: NSRect(x: start - spacing / 2, y: 0, width: x - start + spacing, height: Self.height)))
            x += spacing - Self.nameKern
        }
        return out
    }

    var fittingWidth: CGFloat { items().last.map { $0.name.maxX - Self.nameKern } ?? Self.title.size().width }

    func tab(at p: NSPoint) -> Int? { items().firstIndex { $0.hit.contains(p) } }

    override func mouseDown(with e: NSEvent) {
        if let i = tab(at: convert(e.locationInWindow, from: nil)) { onSelect(i) }
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.title.draw(at: NSPoint(x: 0, y: textTop + 0.5))
        let sx = Self.title.size().width + Self.sepGap
        Obsidian.white(0.12).setFill()
        NSRect(x: sx, y: textTop + 1.5, width: 1, height: 11).fill()
        for (i, it) in items().enumerated() {
            if let n = numText(i), let r = it.num { n.draw(at: r.origin) }
            nameText(i).draw(at: it.name.origin)
        }
    }

    private func placeUnderline(animated: Bool) {
        let all = items()
        guard all.indices.contains(index) else { underline.isHidden = true; return }
        underline.isHidden = false
        let n = all[index].name
        let f = NSRect(x: n.minX, y: n.maxY + 3, width: n.width - Self.nameKern, height: 2)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.22
                c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                c.allowsImplicitAnimation = true
                underline.animator().frame = f
            }, completionHandler: { [weak self] in self?.underline.needsDisplay = true }) // drawn again at its new width
        } else {
            underline.frame = f
        }
    }
}

// A filled rounded bar (the tab underline).
final class FillView: NSView {
    var color = NSColor.clear { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .scaleAxesIndependently // stretched while it slides
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
    }
}

final class KeymapPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class KeymapWindow: NSObject, NSWindowDelegate {
    static let shared = KeymapWindow()

    private lazy var view: KeymapView = {
        let v = KeymapView(frame: NSRect(origin: .zero, size: KeymapView.size))
        v.onClose = { [weak self] in self?.hide() }
        return v
    }()

    // A floating panel that takes the keys without activating the app (so the app in front stays active and
    // gets the focus back on closing), on whichever space is current. No title bar (esc, q or the shortcut close it).
    // The background is the system's translucent material (a blur of what is behind the window, twice the usual
    // radius), rounded, and the view darkens it and draws the glass's rim and sheen. Always the same: the material is
    // pinned to its active state (a non-activating panel would otherwise show the inactive one) and to the dark
    // appearance — the system's Liquid Glass, even its clear style, goes frosted whenever the panel loses focus.
    private lazy var panel: KeymapPanel = {
        let p = KeymapPanel(contentRect: NSRect(origin: .zero, size: KeymapView.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.title = "Mapa de teclas"
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        let blur = StrongBlurView(frame: NSRect(origin: .zero, size: KeymapView.size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = Self.roundedMask(radius: Obsidian.cornerRadius)
        view.autoresizingMask = [.width, .height]
        blur.addSubview(view)
        p.contentView = blur
        p.delegate = self
        return p
    }()

    // The material with twice its blur: hudWindow (the strongest of them, radius 30) on its own lets shapes behind
    // show through the dark tint; the radius is the backdrop layer's, set again whenever AppKit rebuilds it.
    final class StrongBlurView: NSVisualEffectView {
        static let radius = 60.0
        override func layout() { super.layout(); strengthen() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); strengthen() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); strengthen() }
        func strengthen() {
            func walk(_ l: CALayer) {
                if NSStringFromClass(type(of: l)) == "CABackdropLayer",
                   (l.filters ?? []).contains(where: { ($0 as? NSObject)?.value(forKey: "name") as? String == "gaussianBlur" }) {
                    l.setValue(Self.radius, forKeyPath: "filters.gaussianBlur.inputRadius")
                }
                l.sublayers?.forEach(walk)
            }
            if let l = layer { walk(l) }
        }
    }

    // A stretchable rounded-rect mask for the material (its corners stay round at any size).
    static func roundedMask(radius: CGFloat) -> NSImage {
        let side = 2 * radius + 1
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    private var watcher: DispatchSourceFileSystemObject?

    var isOpen: Bool { panel.isVisible }

    func toggle() { isOpen ? hide() : show() }

    @objc func show() {
        reload()
        if !isOpen {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            if let f = screen?.visibleFrame {
                let s = panel.frame.size
                panel.setFrameOrigin(NSPoint(x: (f.midX - s.width / 2).rounded(), y: (f.midY - s.height / 2 + f.height * 0.08).rounded()))
            }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        panel.invalidateShadow() // the shadow follows the rounded panel the view drew
        watch()
    }

    func hide() {
        panel.orderOut(nil)
        unwatch()
    }

    func windowWillClose(_ n: Notification) { unwatch() }

    // Reads the keymap again, keeping the layer on screen when it still exists.
    func reload() {
        let current = view.keymap.flatMap { $0.names.indices.contains(view.index) ? $0.names[view.index] : nil }
        do {
            let k = try Keymap.load()
            view.error = nil
            view.keymap = k
            view.lag = FirmwareLag.behind()
            if let c = current, let i = k.names.firstIndex(of: c) { view.select(i, animated: false) }
        } catch {
            view.keymap = nil
            view.error = "\(error)"
        }
    }

    // While the window is open, reload on every change to the file. keymap-drawer may replace the file
    // (delete / rename): then watch the new one.
    private func watch() {
        unwatch()
        let fd = open(Keymap.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let replaced = !src.data.intersection([.delete, .rename]).isEmpty
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { // let the writer finish
                guard self.isOpen else { return }
                self.reload()
                if replaced { self.watch() }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func unwatch() {
        watcher?.cancel()
        watcher = nil
    }

    // `menubar --toggle-keymap` (herdr's prefix+ctrl+k, which the keyboard's "mapa" key sends) reaches the running
    // app through a distributed notification. MENUBAR_KEYMAP_TOGGLE renames what is posted (only the sender reads
    // it), so test-keymap.sh runs the whole path without opening or closing the installed app's window.
    static let toggleNotification = Notification.Name("local.menubar.keymap.toggle")

    static func postToggle() {
        let name = ProcessInfo.processInfo.environment["MENUBAR_KEYMAP_TOGGLE"].map { Notification.Name($0) } ?? toggleNotification
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func listenForToggle() {
        DistributedNotificationCenter.default().addObserver(forName: toggleNotification, object: nil, queue: .main) { _ in
            shared.toggle()
        }
    }

    // MARK: development render

    // `menubar --render[-keymap] DIR`: keymap-<layer>.png, one per layer (or keymap-error.png) — the window's own
    // drawing, with the translucent background painted in its solid dark tone (no compositor to blur with).
    static func render(to dir: String) {
        let v = KeymapView(frame: NSRect(origin: .zero, size: KeymapView.size))
        v.solidBackground = true
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.contentView = v
        do { v.keymap = try Keymap.load() } catch { v.error = "\(error)" }
        v.lag = FirmwareLag.behind()
        let names = v.keymap?.names ?? ["error"]
        for (i, name) in names.enumerated() {
            if v.keymap != nil { v.select(i, animated: false) }
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            writePNG(rep, "\(dir)/keymap-\(name).png")
        }
        print("keymap: \(names.joined(separator: ", "))\(v.error.map { " — \($0)" } ?? "")\(v.lag.map { " · " + FirmwareLag.text($0) } ?? "")")
    }
}

// The global ⌃⌥K. A Carbon hot key needs no Accessibility permission.
enum KeymapHotKey {
    static var ref: EventHotKeyRef?

    static func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { KeymapWindow.shared.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4B4D_4150), id: 1) // 'KMAP'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("menubar: ⌃⌥K is taken by another app (status \(status)); the CROSSES menu still opens the keymap") }
    }
}

// `menubar --selftest`: the keymap parser on the cases keymap-drawer writes, and the window's keys.
func keymapSelftest() -> Bool {
    var failures = 0
    func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL \(what)") } }
    let row = Array(repeating: "x", count: 41).joined(separator: ", ")
    let yaml = """
    layout: {zmk_keyboard: crosses}
    layers:
      Extra: [a, \(row)]
      Base:
      - 'It''s'
      - {t: Esc, h: NumSetas}
      - {t: ▽, type: trans}
      - {type: held}
      - "q\\"x"
      - ''
      - Sft+'
    \((0..<35).map { _ in "  - k" }.joined(separator: "\n"))
      Func: ['[', ']', 'Sft+,', ',', Sft+\\, \(Array(repeating: "y", count: 31).joined(separator: ", ")),
        '7', 8, ~, '', a b, c]
    combos: []
    """
    do {
        let k = try Keymap.parse(yaml)
        check(k.names == ["Func", "Base", "Extra"], "order \(k.names)")
        let b = k.layers["Base"]!
        check(b[0] == KeymapKey(tap: "It's", hold: "", type: nil), "single quote \(b[0])")
        check(b[1] == KeymapKey(tap: "Esc", hold: "NumSetas", type: nil), "tap/hold \(b[1])")
        check(b[2].isTrans && b[2].tap == "▽", "trans \(b[2])")
        check(b[3].isHeld && b[3].tap == "", "held \(b[3])")
        check(b[4].tap == "q\"x", "double quote \(b[4])")
        check(b[5].tap == "" && b[6].tap == "Sft+'", "empty / plain quote \(b[5]) \(b[6])")
        let f = k.layers["Func"]!
        check(f[0].tap == "[" && f[2].tap == "Sft+," && f[3].tap == "," && f[4].tap == "Sft+\\", "flow quotes \(f[0...4])")
        check(f[36].tap == "7" && f[37].tap == "8" && f[38].tap == "" && f[39].tap == "" && f[40].tap == "a b", "flow scalars \(f[36...41])")
    } catch { check(false, "parse: \(error)") }
    do { _ = try Keymap.parse("layers:\n  A: [a, b]\n"); check(false, "short layer accepted") } catch {
        check("\(error)".contains("2 teclas"), "short layer message: \(error)")
    }
    do { _ = try Keymap.parse("layout: {}\n"); check(false, "missing layers accepted") } catch { check(error is KeymapError, "no layers") }
    do { _ = try Keymap.load(path: "/nonexistent/crosses.yaml"); check(false, "missing file accepted") } catch {
        check("\(error)".contains("/nonexistent/crosses.yaml"), "missing file message")
    }

    let nav: [(String, Int, Int, KeymapNav)] = [
        ("", kVK_RightArrow, 0, .select(1)), ("", kVK_LeftArrow, 0, .select(7)), ("l", 0, 7, .select(0)), ("h", 0, 3, .select(2)),
        ("1", 0, 5, .select(0)), ("8", 0, 0, .select(7)), ("9", 0, 0, .none), ("q", 0, 0, .close), ("", kVK_Escape, 2, .close),
        ("x", 0, 2, .none),
    ]
    for (chars, code, index, want) in nav {
        let got = KeymapNav.action(chars: chars, keyCode: UInt16(code == 0 ? 0xFF : code), index: index, count: 8)
        check(got == want, "nav \(chars.isEmpty ? "key \(code)" : chars) from \(index): \(got) != \(want)")
    }
    // the geometry: 21 keys per half, every index once, the right half mirrored
    let l = halfKeys(right: false), r = halfKeys(right: true)
    check(Set((l + r).map(\.0)) == Set(0..<42), "every key drawn once")
    check(r.first { $0.0 == 11 }.map { $0.1 == 5.25 && $0.2 == 1 } == true, "right outer column mirrored")
    check(r.first { $0.0 == 39 }.map { $0.1 == 0 && $0.2 == 3.75 } == true, "right inner thumb mirrored")

    // a transparent key shows the Base key at its position, unless that one is blank or transparent too
    let base = [KeymapKey(tap: "Q", hold: "", type: nil), KeymapKey(tap: "", hold: "", type: nil),
                KeymapKey(tap: "▽", hold: "", type: "trans"), KeymapKey(tap: "W", hold: "Ctrl", type: nil)]
    let top = [KeymapKey(tap: "▽", hold: "", type: "trans"), KeymapKey(tap: "▽", hold: "", type: "trans"),
               KeymapKey(tap: "▽", hold: "", type: "trans"), KeymapKey(tap: "1", hold: "", type: nil)]
    let faces = KeymapView.faces(layer: top, base: base)
    check(faces.map(\.ghost) == ["Q", nil, nil, nil], "ghosts \(faces.map(\.ghost))")
    check(KeymapView.faces(layer: top, base: nil).allSatisfy { $0.ghost == nil }, "no Base, no ghost")

    // the wave: 0 at its origin, growing with the distance, the farthest key at the full spread
    let rects = KeymapView.keyRects(width: KeymapView.size.width)
    check(rects.count == 42, "42 key rects")
    let from = rects[37]!
    let delays = KeymapView.waveDelays(rects, from: NSPoint(x: from.midX, y: from.midY), spread: 0.1)
    check(delays[37] == 0, "wave starts at its origin")
    check(delays[38]! < delays[42 - 1]! && delays[36]! < delays[0]!, "wave grows with the distance")
    check(abs((delays.values.max() ?? 0) - 0.1) < 1e-9, "wave spread \(delays.values.max() ?? 0)")
    check(KeymapView.waveDelays([1: from], from: NSPoint(x: from.midX, y: from.midY), spread: 0.1)[1] == 0, "one key, no wave")

    // the tabs: a click on each tab picks it, none on the title
    let tabs = KeymapTabs(frame: .zero)
    tabs.maxWidth = KeymapView.size.width - 2 * KeymapView.margin
    tabs.set(names: ["Base", "Pontuacao", "NumSetas", "Func", "Mouse", "Fluxo", "Scroll", "Snipe", "Extra", "Mais"], index: 0)
    let items = tabs.items()
    check(items.count == 10 && items[8].num != nil && items[9].num == nil, "numbers on the first nine tabs")
    for (i, it) in items.enumerated() { check(tabs.tab(at: NSPoint(x: it.name.midX, y: it.name.midY)) == i, "click on tab \(i)") }
    check(tabs.tab(at: NSPoint(x: 4, y: 10)) == nil, "click on the title")
    check(tabs.fittingWidth <= tabs.maxWidth + 0.5, "ten tabs fit: \(tabs.fittingWidth)")
    // The stronger blur reaches the material's backdrop layer.
    let blur = KeymapWindow.StrongBlurView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
    // The material builds its layers only on screen: a window far off every display, for a moment.
    let host = NSWindow(contentRect: blur.frame.offsetBy(dx: -30000, dy: -30000), styleMask: .borderless,
                        backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = blur
    host.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    blur.strengthen()
    var radii: [Double] = []
    func radiiOf(_ l: CALayer) {
        if NSStringFromClass(type(of: l)) == "CABackdropLayer", let r = l.value(forKeyPath: "filters.gaussianBlur.inputRadius") as? Double { radii.append(r) }
        l.sublayers?.forEach(radiiOf)
    }
    if let l = blur.layer { radiiOf(l) }
    check(radii == [KeymapWindow.StrongBlurView.radius], "stronger blur: \(radii)")
    host.orderOut(nil)
    print(failures == 0 ? "selftest ok" : "selftest: \(failures) failure(s)")
    return failures == 0
}
