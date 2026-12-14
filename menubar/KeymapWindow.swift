// The keymap window — the Crosses layers drawn on the keyboard's physical layout (LEFT_KEYS in Crosses.swift,
// the right half mirrored): a Liquid Glass panel (like Control Center, so it follows the system's glass setting,
// clear or tinted, and the appearance) with the CROSSES item's dark case tracing each half's staggered outline and
// a glass tile per key on it. `--render` (no compositor, so no glass) draws solid gray keys on the case instead.
// Opened by "Mapa de teclas…" in the CROSSES menu, the global ⌃⌥K or
// `menubar --toggle-keymap` (herdr's prefix+ctrl+k, the keyboard's "mapa" key); the last two also close it.
// ←/→ or h/l switch layer, 1–9 jump to one, esc or q close. The keymap comes from Keymap.swift and is read
// again on every opening and whenever the file changes while the window is open.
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

final class KeymapView: NSView {
    static let ux: CGFloat = 68, uy: CGFloat = 58 // a key unit: a little wider than tall, like the CROSSES item
    static let mid: CGFloat = 64 // between the halves
    static let margin: CGFloat = 36
    static let boardTop: CGFloat = 92
    static let gap: CGFloat = 8
    static var halfW: CGFloat { HALF_W * ux }
    static var halfH: CGFloat { HALF_H * uy }
    static var size: NSSize { NSSize(width: 2 * halfW + mid + 2 * margin, height: boardTop + halfH + 64) }

    var keymap: Keymap? { didSet { rebuildTabs() } }
    var error: String? { didSet { needsDisplay = true } }
    var index = 0 { didSet { tabs.selectedSegment = index; updateKeys(); needsDisplay = true } }
    var onClose: () -> Void = {}
    // In the window the keys are glass tiles on the panel's glass; `--render` cannot capture glass (the compositor
    // draws it), so there `solid` paints the background, the case and the keys.
    var solid = false { didSet { updateKeys(); needsDisplay = true } }
    private let tabs = NSSegmentedControl()
    private let glassKeys = NSGlassEffectContainerView()
    private var caps: [Int: (glass: NSGlassEffectView, cap: KeyCapView)] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        let holder = FlippedView(frame: NSRect(origin: .zero, size: frame.size))
        glassKeys.contentView = holder
        glassKeys.spacing = 0 // each key its own tile, never melted into its neighbours
        addSubview(glassKeys)
        for right in [false, true] {
            for (i, _, _) in halfKeys(right: right) {
                let g = NSGlassEffectView(), c = KeyCapView()
                g.cornerRadius = 14
                g.contentView = c
                holder.addSubview(g)
                caps[i] = (g, c)
            }
        }
        tabs.trackingMode = .selectOne
        tabs.segmentStyle = .automatic
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.refusesFirstResponder = true // the keys stay with the view
        addSubview(tabs)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var names: [String] { keymap?.names ?? [] }

    private func rebuildTabs() {
        tabs.segmentCount = names.count
        for (i, n) in names.enumerated() {
            tabs.setLabel(n, forSegment: i)
            tabs.setWidth(0, forSegment: i)
            if i < 9 { tabs.setToolTip("\(i + 1)", forSegment: i) }
        }
        index = min(index, max(names.count - 1, 0))
        tabs.selectedSegment = names.isEmpty ? -1 : index
        tabs.isHidden = names.isEmpty
        tabs.sizeToFit()
        updateKeys()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        tabs.frame.origin = NSPoint(x: ((bounds.width - tabs.frame.width) / 2).rounded(), y: 44)
        glassKeys.frame = bounds
        glassKeys.contentView?.frame = bounds
        for (i, r) in keyRects() { caps[i]?.glass.frame = r }
    }

    // Every key's rect in the view, by its index in the keymap's 42 entries.
    private func keyRects() -> [(Int, NSRect)] {
        let x0 = ((bounds.width - (2 * Self.halfW + Self.mid)) / 2).rounded()
        return [false, true].flatMap { right in
            let ox = right ? x0 + Self.halfW + Self.mid : x0
            return halfKeys(right: right).map { i, x, y in
                (i, NSRect(x: ox + x * Self.ux, y: Self.boardTop + y * Self.uy, width: Self.ux, height: Self.uy).insetBy(dx: Self.gap / 2, dy: Self.gap / 2))
            }
        }
    }

    // The glass tiles show the layer on screen: the key holding it lit, a transparent key faded.
    private func updateKeys() {
        let layer = keymap.flatMap { names.indices.contains(index) ? $0.layers[names[index]] : nil }
        glassKeys.isHidden = solid || layer == nil
        guard let layer, !solid else { return }
        for (i, (g, c)) in caps {
            let k = layer[i]
            c.key = k
            g.tintColor = k.isHeld ? solidGray(0.92, 0.16) : nil
            g.alphaValue = k.isTrans ? 0.45 : 1
        }
    }

    @objc private func tabChanged() { index = tabs.selectedSegment }

    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty == false { super.keyDown(with: e); return }
        switch KeymapNav.action(chars: e.charactersIgnoringModifiers ?? "", keyCode: e.keyCode, index: index, count: names.count) {
        case .select(let i): index = i
        case .close: onClose()
        case .none: super.keyDown(with: e)
        }
    }

    override func cancelOperation(_ sender: Any?) { onClose() }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        if solid {
            solidGray(0.12, 0.95).setFill()
            bounds.fill()
        }

        // the caption, in the type of the menu bar items' captions, larger
        let caption = NSAttributedString(string: "CROSSES", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .bold), .kern: 2.4, .foregroundColor: solidGray(0.72, 0.4),
        ])
        caption.draw(at: NSPoint(x: ((bounds.width - caption.size().width + 2.4) / 2).rounded(), y: 16))

        let hintY = Self.boardTop + Self.halfH + 30
        if let keymap, let layer = keymap.layers[names[index]] {
            let x0 = ((bounds.width - (2 * Self.halfW + Self.mid)) / 2).rounded()
            half(NSPoint(x: x0, y: Self.boardTop), right: false, layer: layer)
            half(NSPoint(x: x0 + Self.halfW + Self.mid, y: Self.boardTop), right: true, layer: layer)
            let n = min(names.count, 9)
            hint("←/→ ou h/l troca a camada · 1–\(n) pula direto · esc fecha · laranja = segurar · ▽ = transparente", y: hintY)
        } else {
            let msg = NSAttributedString(string: error ?? "Carregando…", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: Self.centered(.byWordWrapping),
            ])
            let box = NSRect(x: Self.margin, y: Self.boardTop + Self.halfH / 2 - 30, width: bounds.width - 2 * Self.margin, height: 60)
            msg.draw(with: box, options: [.usesLineFragmentOrigin])
            hint("esc fecha", y: hintY)
        }
    }

    private func hint(_ s: String, y: CGFloat) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor])
        a.draw(at: NSPoint(x: ((bounds.width - a.size().width) / 2).rounded(), y: y))
    }

    static func centered(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = mode
        return p
    }

    // One half: first the case (every key grown past the gaps, so together they trace the staggered outline,
    // as in the CROSSES item), then the keys — drawn here only for `--render`; in the window they are glass tiles
    // over this case.
    private func half(_ o: NSPoint, right: Bool, layer: [KeymapKey]) {
        let ux = Self.ux, uy = Self.uy, gap = Self.gap, radius: CGFloat = 9, rim: CGFloat = 7
        let keys = halfKeys(right: right).map { i, x, y in
            (layer[i], NSRect(x: o.x + x * ux, y: o.y + y * uy, width: ux, height: uy).insetBy(dx: gap / 2, dy: gap / 2))
        }
        let body = NSBezierPath()
        for (_, r) in keys {
            body.append(NSBezierPath(roundedRect: r.insetBy(dx: -(gap / 2 + rim), dy: -(gap / 2 + rim)), xRadius: radius + rim, yRadius: radius + rim))
        }
        solidGray(0.06, 0.8).setFill()
        body.fill()
        if solid { for (k, r) in keys { key(k, in: r, radius: radius) } }
    }

    // A key: the tap in the middle, the hold (orange, smaller) at the bottom. A transparent key is dimmed, the
    // key holding this layer lit like the CROSSES item's charged keys.
    private func key(_ k: KeymapKey, in r: NSRect, radius: CGFloat) {
        let fill = k.isHeld ? solidGray(0.92, 0.16) : k.isTrans ? solidGray(0.16, 0.89) : solidGray(0.27, 0.99)
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        Self.label(k, in: r, trans: solidGray(0.36, 0.68))
    }

    // The key's text: the tap in the middle, the hold (orange, smaller) at the bottom.
    static func label(_ k: KeymapKey, in r: NSRect, trans: NSColor) {
        let text = k.isHeld ? solidGray(0.08, 0.97) : k.isTrans ? trans : NSColor.labelColor
        let inner = r.insetBy(dx: 4, dy: 4)
        var tapBox = inner
        if !k.hold.isEmpty && !k.isTrans {
            let holdH: CGFloat = 13
            tapBox.size.height -= holdH
            let holdBox = NSRect(x: inner.minX, y: inner.maxY - holdH, width: inner.width, height: holdH)
            fit(k.hold, in: holdBox, sizes: stride(from: 10, through: 7.5, by: -0.5), weight: .semibold,
                     color: k.isHeld ? text : .systemOrange, lines: 1)
        }
        let tap = k.tap.isEmpty && k.isHeld ? "●" : k.tap
        guard !tap.isEmpty else { return }
        fit(tap, in: tapBox, sizes: stride(from: 14, through: 8, by: -0.5), weight: k.isTrans ? .regular : .semibold,
                 color: text, lines: 3)
    }

    // Draws text centered in box at the largest size that fits without breaking a word (up to `lines` lines);
    // when nothing fits, at the smallest size, truncated.
    static func fit(_ s: String, in box: NSRect, sizes: StrideThrough<CGFloat>, weight: NSFont.Weight, color: NSColor, lines: Int) {
        func attrs(_ size: CGFloat, _ mode: NSLineBreakMode) -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: centered(mode)]
        }
        let words = s.split(separator: " ").map(String.init)
        for size in sizes {
            let a = attrs(size, .byWordWrapping)
            let font = a[.font] as! NSFont
            let lineH = ceil(font.ascender - font.descender + font.leading)
            guard words.allSatisfy({ NSAttributedString(string: $0, attributes: a).size().width <= box.width }) else { continue }
            let str = NSAttributedString(string: s, attributes: a)
            let h = ceil(str.boundingRect(with: NSSize(width: box.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
            guard h <= box.height, h <= lineH * CGFloat(lines) + 1 else { continue }
            str.draw(with: NSRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h), options: [.usesLineFragmentOrigin])
            return
        }
        let small = Array(sizes).last ?? 8
        let str = NSAttributedString(string: s, attributes: attrs(small, .byTruncatingTail))
        let h = ceil(str.size().height)
        str.draw(with: NSRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// The text on a key's glass tile (the tile is the NSGlassEffectView this view is the content of).
final class KeyCapView: NSView {
    var key: KeymapKey? { didSet { if key != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks and drags go to the window

    override func draw(_ dirtyRect: NSRect) {
        if let key { KeymapView.label(key, in: bounds, trans: .tertiaryLabelColor) }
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
    // gets the focus back on closing), on whichever space is current. No title bar: the whole panel is one Liquid
    // Glass pane, like Control Center (esc, q or the shortcut close it).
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
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: KeymapView.size))
        glass.cornerRadius = 26
        glass.contentView = view
        p.contentView = glass
        p.delegate = self
        return p
    }()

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
            if let c = current, let i = k.names.firstIndex(of: c) { view.index = i }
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

    // `menubar --render[-keymap] DIR`: keymap-<layer>-dark|light.png, one per layer (or keymap-error-*.png).
    static func render(to dir: String) {
        let v = KeymapView(frame: NSRect(origin: .zero, size: KeymapView.size))
        v.solid = true
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = v
        do { v.keymap = try Keymap.load() } catch { v.error = "\(error)" }
        let names = v.keymap?.names ?? ["error"]
        for (i, name) in names.enumerated() {
            if v.keymap != nil { v.index = i }
            for dark in [true, false] {
                v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                v.layoutSubtreeIfNeeded()
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                writePNG(rep, "\(dir)/keymap-\(name)-\(dark ? "dark" : "light").png")
            }
        }
        print("keymap: \(names.joined(separator: ", "))\(v.error.map { " — \($0)" } ?? "")")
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
    print(failures == 0 ? "selftest ok" : "selftest: \(failures) failure(s)")
    return failures == 0
}
