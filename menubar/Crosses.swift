// CROSSES item — the battery of each half of the Crosses keyboard (ZMK split).
//
// macOS only shows the central half's battery. ZMK (CONFIG_ZMK_SPLIT_BLE_CENTRAL_BATTERY_LEVEL_PROXY)
// also exposes each peripheral's level as another Battery Level characteristic (0x2A19) in the Battery
// Service, with a "Peripheral 0" user description (0x2901). This app attaches to the keyboard the Mac is
// already connected to, subscribes to both levels and draws one mini keyboard half per level.
import AppKit
import CoreBluetooth

let BAS = CBUUID(string: "180F")
let LEVEL = CBUUID(string: "2A19")
let USER_DESC = CBUUID(string: "2901")
let NAME_MATCH = ProcessInfo.processInfo.environment["KB_BATTERY_NAME"] ?? "crosses"
let LOW = 20

// Left half of the Crosses physical layout (boards/shields/crosses/crosses.dtsi in zmk-for-crosses, the one
// keymap-drawer draws), in key units, y down: 3 rows x 6 columns with the column stagger, then the 3 thumbs.
// The right half is its mirror image.
let LEFT_KEYS: [(CGFloat, CGFloat)] = {
    let stagger: [CGFloat] = [1, 1, 0.5, 0, 0.25, 0.25]
    var keys: [(CGFloat, CGFloat)] = []
    for row in 0..<3 { for col in 0..<6 { keys.append((CGFloat(col), stagger[col] + CGFloat(row))) } }
    for t in 0..<3 { keys.append((3.25 + CGFloat(t), 3.75)) }
    return keys
}()
let HALF_W: CGFloat = 6.25 // the last thumb ends at 6.25
let HALF_H: CGFloat = 4.75 // the thumbs end at 4.75

final class Crosses: NSObject, NSMenuDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    var item: NSStatusItem!
    var central: CBCentralManager!
    var keyboard: CBPeripheral?
    var levels: [CBCharacteristic] = []
    var values: [ObjectIdentifier: Int] = [:]
    var isPeripheral: [ObjectIdentifier: Bool] = [:] // known once the descriptors were checked
    var updated: Date?
    var lastRead = Date.distantPast

    func start() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "menubar.crosses"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        render()
        central = CBCentralManager(delegate: self, queue: nil)
        // Re-attach after sleep or reconnection; refresh the values now and then (notifications cover the rest).
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }.tolerance = 6
    }

    // MARK: values

    var left: Int? { side(peripheral: true) }
    var right: Int? { side(peripheral: false) }

    func side(peripheral: Bool) -> Int? {
        for c in levels {
            let id = ObjectIdentifier(c)
            if isPeripheral[id] == peripheral, let v = values[id] { return v }
        }
        return nil
    }

    var connected: Bool { keyboard?.state == .connected }

    // MARK: drawing

    // The shared layout (small caption on top, row below). Each half is a miniature of the Crosses
    // physical layout (LEFT_KEYS) that fills from the bottom up with its charge. A low half turns red.
    func render() {
        let halves = [connected ? left : nil, connected ? right : nil]
        // Caption in the same type as the RAM / GPU / CPU items; below it, only the two halves.
        let (caption, capW) = Bar.caption("CROSSES")
        // Keys a little wider than tall, like keycaps; the height fills the space under the caption.
        let ux: CGFloat = 3.2, uy: CGFloat = 2.65
        let halfW = HALF_W * ux, halfH = HALF_H * uy
        let mid: CGFloat = 7
        let rowW = 2 * halfW + mid
        let width = ceil(max(capW, rowW)) + 2
        let linked = halves[0] != nil // the split link: lit while the left half reports to the right one

        let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
            // the same line as the other items' captions; the case's top stays below its baseline
            caption.draw(at: NSPoint(x: (width - capW) / 2, y: Bar.captionY))
            let x0 = (width - rowW) / 2, y0: CGFloat = 0.9
            self.half(NSPoint(x: x0, y: y0), ux: ux, uy: uy, mirrored: false, level: halves[0])
            self.half(NSPoint(x: x0 + halfW + mid, y: y0), ux: ux, uy: uy, mirrored: true, level: halves[1])
            // link dot between the halves, at home row height
            let dot = NSRect(x: x0 + halfW + mid / 2 - 1.2, y: y0 + halfH * 0.55 - 1.2, width: 2.4, height: 2.4)
            if linked {
                solidGray(0.9, 0.2).setFill()
                NSBezierPath(ovalIn: dot).fill()
            } else {
                solidGray(0.5, 0.66).setStroke()
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.3, dy: 0.3))
                ring.lineWidth = 0.6
                ring.stroke()
            }
            return true
        }
        // Not a template: a template image is drawn translucent (vibrancy), and the unlit keys should be a
        // solid gray. The colors follow the menu bar's light/dark look when drawn.
        image.isTemplate = false
        item.button?.image = image
        func pct(_ v: Int?) -> String { v.map { "\($0)%" } ?? "sem leitura" }
        item.button?.toolTip = connected
            ? "\(keyboard?.name ?? "Crosses") · esquerda \(pct(halves[0])) · direita \(pct(halves[1]))"
            : "Teclado não conectado ao Mac"
    }

    // One half: the keys light up from the thumbs upward, whole keys only (a key is lit once the charge
    // reaches its middle), the rest stays a solid gray. The lit keys are white, orange from 35% down and red
    // from 20% down. The right half is the left one mirrored.
    func half(_ o: NSPoint, ux: CGFloat, uy: CGFloat, mirrored: Bool, level: Int?) {
        let lit = NSBezierPath(), dim = NSBezierPath(), body = NSBezierPath()
        let charge = CGFloat(min(max(level ?? 0, 0), 100)) / 100
        let gap: CGFloat = 0.55, radius = min(ux, uy) * 0.24
        for (x, y) in LEFT_KEYS {
            let kx = mirrored ? HALF_W - 1 - x : x
            let bottom = HALF_H - 1 - y // from the bottom of the half
            let r = NSRect(x: o.x + kx * ux, y: o.y + bottom * uy, width: ux, height: uy).insetBy(dx: gap / 2, dy: gap / 2)
            let key = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
            // the case: every key grown past the gaps, so together they trace the half's staggered outline
            let c = r.insetBy(dx: -(gap / 2 + 0.75), dy: -(gap / 2 + 0.75))
            body.append(NSBezierPath(roundedRect: c, xRadius: radius + 0.75, yRadius: radius + 0.75))
            let on = level != nil && (bottom + 0.5) / HALF_H <= max(charge, 0.12) // a live half shows at least its thumbs
            (on ? lit : dim).append(key)
        }
        solidGray(0.1, 0.94).setFill()
        body.fill()
        solidGray(0.5, 0.66).setFill()
        dim.fill()
        let l = level ?? 100
        (l <= LOW ? NSColor.systemRed : l <= 35 ? NSColor.systemOrange : NSColor.labelColor).setFill()
        lit.fill()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func line(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        if connected {
            line(keyboard?.name ?? "Teclado")
            line("Esquerda: \(left.map { "\($0)%" } ?? "sem leitura")")
            line("Direita: \(right.map { "\($0)%" } ?? "sem leitura")")
            if let u = updated {
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                line("Atualizado às \(f.string(from: u))")
            }
        } else {
            line("Teclado não conectado ao Mac")
        }
        if let n = FirmwareLag.behind() { line("F" + FirmwareLag.text(n).dropFirst()) } // the map is ahead of the keyboard
        menu.addItem(.separator())
        let keymap = menu.addItem(withTitle: "Mapa de teclas…", action: #selector(KeymapWindow.show), keyEquivalent: "k")
        keymap.keyEquivalentModifierMask = [.control, .option] // the global hot key (KeymapWindow.swift)
        keymap.target = KeymapWindow.shared
        menu.addItem(withTitle: "Atualizar agora", action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Sair", action: #selector(quit), keyEquivalent: "q").target = self
    }

    @objc func refresh() { attach(); readAll() }
    @objc func quit() { NSApp.terminate(nil) }

    // MARK: Bluetooth

    func tick() {
        if !connected { attach(); return }
        if Date().timeIntervalSince(lastRead) > 300 { readAll() }
    }

    func readAll() {
        guard connected, let p = keyboard else { return }
        lastRead = Date()
        levels.forEach { p.readValue(for: $0) }
    }

    func attach() {
        guard central.state == .poweredOn, !connected else { return }
        let found = central.retrieveConnectedPeripherals(withServices: [BAS])
            .first { ($0.name ?? "").localizedCaseInsensitiveContains(NAME_MATCH) }
        guard let p = found else { keyboard = nil; reset(); return }
        keyboard = p
        p.delegate = self
        central.connect(p) // the Mac already has the link: this only attaches the app to it
    }

    func reset() {
        levels = []
        values = [:]
        isPeripheral = [:]
        render()
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn { attach() } else { keyboard = nil; reset() }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        reset()
        p.discoverServices([BAS])
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        reset()
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        keyboard = nil
        reset()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == BAS { p.discoverCharacteristics([LEVEL], for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] where c.uuid == LEVEL {
            levels.append(c)
            p.discoverDescriptors(for: c)
            p.setNotifyValue(true, for: c)
            p.readValue(for: c)
        }
        lastRead = Date()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverDescriptorsFor c: CBCharacteristic, error: Error?) {
        if let d = c.descriptors?.first(where: { $0.uuid == USER_DESC }) {
            p.readValue(for: d)
        } else {
            isPeripheral[ObjectIdentifier(c)] = false // the central's own level has no description
            render()
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor d: CBDescriptor, error: Error?) {
        guard let c = d.characteristic else { return }
        let text = (d.value as? String) ?? ""
        isPeripheral[ObjectIdentifier(c)] = text.localizedCaseInsensitiveContains("peripheral")
        render()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == LEVEL, error == nil, let b = c.value?.first else { return }
        values[ObjectIdentifier(c)] = Int(b)
        updated = Date()
        render()
    }
}
