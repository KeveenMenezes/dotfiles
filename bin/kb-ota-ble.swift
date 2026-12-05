// kb-ota-ble — sends a firmware to the Adafruit nRF52 Bootloader over Bluetooth (Nordic Legacy DFU),
// using only macOS CoreBluetooth. Called by `kb-ota send`; do not use it directly.
//
//   kb-ota-ble <application.bin> <application.dat> [scan seconds] [left|right]
//   kb-ota-ble --learn [scan seconds]          only tells which half is in OTA mode, writes nothing
//
// Both halves' bootloaders advertise "AdaDFU", so with a side given it makes sure it writes to that
// half (a left firmware in the right half turns it into a second left one, which then needs the USB
// cable). After the first "AdaDFU" it keeps scanning for a few seconds to see every half in OTA mode:
//   - a known Bluetooth identity for the side (env KB_OTA_LEFT_ID / KB_OTA_RIGHT_ID) picks that device;
//   - one half only: the right half is the central, the one connected to the Mac, so the keyboard
//     ("Crosses…") still connected means the left is in OTA mode, and a dropped link means the right;
//   - both halves (one key puts both into OTA mode): the unknown one is the side whose identity is
//     not known yet; with neither known it refuses.
// Every side it works out is written as "side identifier" lines to env KB_OTA_LEARN_FILE.
//
// Protocol (Adafruit_nRF52_Bootloader, lib/sdk11/.../ble_dfu.c e dfu_transport_ble.c):
//   service 00001530-1212-EFDE-1523-785FEABCD123 · control point …1531 (write + notify)
//   packets …1532 (write without response) · the bootloader advertises "AdaDFU", no pairing
//   1 START [0x01,0x04] + sizes (sd, bl, app: 3×u32 LE) on …1532   → response [0x10,0x01,0x01]
//   2 INIT  [0x02,0x00] + init packet on …1532 + [0x02,0x01]      → response [0x10,0x02,0x01]
//   3 PRN   [0x08, N u16]   (receipt [0x11, bytes u32] every N packets; N ≤ 8)
//   failure → just disconnect. NEVER [0x06] SYS_RESET: it reboots without the OTA flag and, with no valid
//   app, the nice!nano comes back in USB mode (no DEFAULT_TO_OTA_DFU). Once disconnected, the bootloader
//   drops the transfer after 6 min of inactivity (DFU_TIMEOUT_INTERVAL 360000) and reboots back into OTA.
//   4 FW    [0x03] + image in 20-byte packets                      → response [0x10,0x03,0x01]
//   5 VALIDATE [0x04] (the bootloader checks the CRC16)            → response [0x10,0x04,0x01]
//   6 ACTIVATE [0x05] → the bootloader writes it and reboots into the new firmware
import CoreBluetooth
import Foundation

let base = "-1212-EFDE-1523-785FEABCD123"
let svcUUID = CBUUID(string: "00001530" + base)
let ctrlUUID = CBUUID(string: "00001531" + base)
let pktUUID = CBUUID(string: "00001532" + base)

let packetSize = 20  // multiple of 4 (the bootloader writes flash in 32-bit words)
// receipt every 4 packets: the bootloader's BLE receive queue has 8 slots
// (hci_mem_pool_internal.h: RX_BUF_QUEUE_SIZE 8u) and the receipt is sent when the packet ARRIVES,
// not when it is written; with 10 the queue overflowed ("operation failed" in step 3).
let prn: UInt16 = 4

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func fail(_ s: String) -> Never { log("kb-ota: " + s); exit(1) }

let args = CommandLine.arguments
let learnOnly = args.count > 1 && args[1] == "--learn"
guard learnOnly || args.count >= 3 else {
    fail("usage: kb-ota-ble <application.bin> <application.dat> [scan seconds] [left|right] | --learn [scan seconds]")
}
let image = learnOnly ? Data() : (FileManager.default.contents(atPath: args[1]) ?? { fail("could not read \(args[1])") }())
let initPacket = learnOnly ? Data() : (FileManager.default.contents(atPath: args[2]) ?? { fail("could not read \(args[2])") }())
let scanArg = learnOnly ? 2 : 3
let scanTimeout = args.count > scanArg ? (Double(args[scanArg]) ?? 90) : 90
let side = !learnOnly && args.count > 4 ? args[4] : ""
guard ["", "left", "right"].contains(side) else { fail("side must be left or right, not \(side)") }
let env = ProcessInfo.processInfo.environment
let keyboardName = env["KB_OTA_KEYBOARD_NAME"] ?? "Crosses"
let knownIds: [String: UUID] = ["left": env["KB_OTA_LEFT_ID"], "right": env["KB_OTA_RIGHT_ID"]]
    .compactMapValues { $0.flatMap(UUID.init(uuidString:)) }
let learnFile = env["KB_OTA_LEARN_FILE"]
func otherSide(_ s: String) -> String { s == "left" ? "right" : "left" }
/// Seconds to wait after finding "AdaDFU" before checking the keyboard's link to the Mac: when the
/// right half reboots into the bootloader, macOS takes a few seconds (supervision timeout) to notice.
let settleSeconds = 8.0

func u32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }

let statusText: [UInt8: String] = [
    2: "invalid state", 3: "operation not supported", 4: "data size over the limit",
    5: "CRC mismatch (packet corrupted in transfer)", 6: "operation failed",
]

final class DFU: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Step { case scanning, settling, connecting, waitStart, waitInit, sending, waitReceived, waitValidate, activating, waitingTimeout }
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var ctrl: CBCharacteristic?
    var pkt: CBCharacteristic?
    var step = Step.scanning
    var offset = 0
    var sinceReceipt = 0
    var lastPercent = -5
    var attempt = 1
    var started = Date()
    var seen: [UUID: CBPeripheral] = [:]
    let image: Data
    let initPacket: Data
    let scanTimeout: Double

    init(image: Data, initPacket: Data, scanTimeout: Double) {
        self.image = image
        self.initPacket = initPacket
        self.scanTimeout = scanTimeout
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            log(learnOnly ? "searching for a half in OTA mode (\"AdaDFU\")… press Func + OTA; nothing will be written"
                          : "searching for the keyboard in OTA mode (\"AdaDFU\")… press Func + OTA on the half to update")
            c.scanForPeripherals(withServices: nil, options: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + self.scanTimeout) {
                if self.step == .scanning { fail("no device in OTA mode within \(Int(self.scanTimeout)) s") }
            }
        case .unauthorized:
            fail("no Bluetooth permission: System Settings → Privacy & Security → Bluetooth → allow the terminal (Ghostty)")
        case .poweredOff: fail("the Mac's Bluetooth is off")
        case .unsupported: fail("Bluetooth unavailable on this Mac")
        default: break
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let services = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard step == .scanning || step == .settling, name == "AdaDFU" || services.contains(svcUUID) else { return }
        guard seen[p.identifier] == nil else { return }
        seen[p.identifier] = p
        let known = knownIds.first { $0.value == p.identifier }?.key
        log("found \"\(name.isEmpty ? "no name" : name)\" (RSSI \(rssi))" + (known.map { ", the \($0.uppercased()) half" } ?? ""))
        if side.isEmpty && !learnOnly {  // no side given: the old behavior, connect right away
            c.stopScan()
            connect(c, p)
            return
        }
        if step == .scanning {
            step = .settling
            log("waiting \(Int(settleSeconds)) s to see every half in OTA mode…")
            DispatchQueue.main.asyncAfter(deadline: .now() + settleSeconds) { self.decide(c) }
        }
    }

    /// The keyboard as macOS sees it: the right half (central) connected over Bluetooth. macOS hides
    /// the HID service from apps, but the battery and device information services are visible.
    func keyboardConnected(_ c: CBCentralManager) -> Bool {
        c.retrieveConnectedPeripherals(withServices: [CBUUID(string: "180F"), CBUUID(string: "180A")])
            .contains { ($0.name ?? "").hasPrefix(keyboardName) }
    }

    /// Which side each half in OTA mode is, from the known identities, the link check and elimination.
    func identify(_ c: CBCentralManager) -> [UUID: String] {
        var sides: [UUID: String] = [:]
        for (id, _) in seen { if let s = knownIds.first(where: { $0.value == id })?.key { sides[id] = s } }
        let unknown = seen.keys.filter { sides[$0] == nil }
        if seen.count == 1, let id = unknown.first {
            sides[id] = keyboardConnected(c) ? "left" : "right"
        } else if seen.count == 2, unknown.count == 1, let other = sides.values.first {
            sides[unknown[0]] = otherSide(other)
        }
        return sides
    }

    func remember(_ sides: [UUID: String]) {
        guard let path = learnFile else { return }
        let lines = sides.filter { knownIds[$0.value] != $0.key }.map { "\($0.value) \($0.key.uuidString)\n" }.joined()
        guard !lines.isEmpty else { return }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(Data(lines.utf8)); h.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(lines.utf8))
        }
    }

    func decide(_ c: CBCentralManager) {
        c.stopScan()
        let sides = identify(c)
        if seen.count > 2 { fail("found \(seen.count) devices in OTA mode; expected at most 2. Nothing was written.") }
        if sides.count < seen.count {
            fail("both halves are in OTA mode and I don't know which is which yet. Nothing was written."
                + "\n  Turn both halves off and on, then teach it the left one: kb-ota learn, and press Func + the"
                + "\n  LEFT top outer key (that one puts only the left half into OTA mode).")
        }
        remember(sides)
        if learnOnly {
            for (id, s) in sides { log("the \(s.uppercased()) half is \(id.uuidString)") }
            log("learned. Turn the half (or halves) in OTA mode off and on to get back to typing.")
            exit(0)
        }
        guard let target = sides.first(where: { $0.value == side })?.key, let p = seen[target] else {
            let found = sides.values.map { $0.uppercased() }.sorted().joined(separator: " and ")
            fail("the half in OTA mode is the \(found) one, not the \(side.uppercased()). Nothing was written."
                + "\n  Turn it off and on to leave OTA mode, then press Func + OTA for the \(side.uppercased()) half.")
        }
        if let other = sides.first(where: { $0.value != side }) {
            log("the \(other.value.uppercased()) half is also in OTA mode; it waits there (kb-ota send \(other.value), or turn it off and on)")
        }
        log("writing to the \(side.uppercased()) half (\(target.uuidString.prefix(8))…); connecting…")
        connect(c, p)
    }

    func connect(_ c: CBCentralManager, _ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        step = .connecting
        c.connect(p, options: nil)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([svcUUID]) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        fail("could not connect: \(error?.localizedDescription ?? "?")")
    }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if step == .activating {
            log(String(format: "done: firmware written in %.0f s; the half rebooted with the new version", Date().timeIntervalSince(started)))
            exit(0)
        }
        if step == .waitingTimeout { return }
        fail("the connection dropped midway (\(step)); the half stays in the bootloader: run again or use the cable")
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let s = p.services?.first(where: { $0.uuid == svcUUID }) else { fail("DFU service not found") }
        p.discoverCharacteristics([ctrlUUID, pktUUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        ctrl = s.characteristics?.first { $0.uuid == ctrlUUID }
        pkt = s.characteristics?.first { $0.uuid == pktUUID }
        guard let ctrl, pkt != nil else { fail("DFU characteristics not found") }
        p.setNotifyValue(true, for: ctrl)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        if let error { fail("could not enable notifications: \(error.localizedDescription)") }
        guard ch.uuid == ctrlUUID, step == .connecting else { return }
        started = Date()
        log("starting: \(image.count) bytes")
        step = .waitStart
        writeCtrl([0x01, 0x04])  // START_DFU, application type
        writePkt(Data(u32(0) + u32(0) + u32(UInt32(image.count))))  // sizes: SoftDevice, bootloader, application
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let error { fail("write rejected on the control point: \(error.localizedDescription)") }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == ctrlUUID, let v = ch.value, !v.isEmpty else { return }
        let b = [UInt8](v)
        if b[0] == 0x11 {  // packet receipt
            sinceReceipt = 0
            sendPackets()
            return
        }
        guard b[0] == 0x10, b.count >= 3 else { return }
        let (op, status) = (b[1], b[2])
        if op == 0x01 && status == 2 && attempt == 1 {
            // a previous transfer left halfway: reset the bootloader and try again
            attempt += 1
            waitBootloaderTimeout()
            return
        }
        guard status == 1 else { abort("the bootloader returned an error in step \(op): \(statusText[status] ?? "code \(status)")") }
        switch (op, step) {
        case (0x01, .waitStart):
            step = .waitInit
            writeCtrl([0x02, 0x00])
            var i = 0
            while i < initPacket.count {
                writePkt(initPacket.subdata(in: i..<min(i + packetSize, initPacket.count)))
                i += packetSize
            }
            writeCtrl([0x02, 0x01])
        case (0x02, .waitInit):
            writeCtrl([0x08, UInt8(prn & 0xff), UInt8(prn >> 8)])
            writeCtrl([0x03])
            step = .sending
            sendPackets()
        case (0x03, .waitReceived):
            log("firmware received; validating the CRC…")
            step = .waitValidate
            writeCtrl([0x04])
        case (0x04, .waitValidate):
            log("validated; activating and rebooting…")
            step = .activating
            writeCtrl([0x05])
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                log("done: the bootloader confirmed the firmware and is rebooting")
                exit(0)
            }
        default: break
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { sendPackets() }

    func sendPackets() {
        guard step == .sending, let p = peripheral, let pkt else { return }
        while offset < image.count && sinceReceipt < Int(prn) {
            guard p.canSendWriteWithoutResponse else { return }  // resumes in peripheralIsReady
            let end = min(offset + packetSize, image.count)
            p.writeValue(image.subdata(in: offset..<end), for: pkt, type: .withoutResponse)
            offset = end
            sinceReceipt += 1
            let pct = offset * 100 / image.count
            if pct / 5 != lastPercent / 5 {
                lastPercent = pct
                log(String(format: "  %3d%%  %6d/%d bytes  %.0f s", pct, offset, image.count, Date().timeIntervalSince(started)))
            }
        }
        if offset >= image.count { step = .waitReceived }
    }

    /// Failure after connecting: just disconnect (see the header: SYS_RESET would drop OTA mode).
    func abort(_ msg: String) -> Never {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        fail(msg + "\n  the bootloader drops this transfer on its own after 6 min of inactivity and goes back to OTA mode;"
            + "\n  run `kb-ota send` again after that (or right away: it waits and retries on its own)")
    }

    /// "Invalid state" at the start: disconnect, wait for the bootloader to reset (6 min) and search again.
    func waitBootloaderTimeout() {
        step = .waitingTimeout
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        offset = 0; sinceReceipt = 0; lastPercent = -5
        ctrl = nil; pkt = nil; peripheral = nil; seen = [:]
        let wait = 390
        log("the bootloader has a previous transfer left halfway; it drops it after 6 min of inactivity.")
        for m in stride(from: 60, to: wait, by: 60) {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(m)) { log("  waiting… \((wait - m) / 60 + 1) min") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(wait)) {
            self.step = .scanning
            log("searching again…")
            self.central.scanForPeripherals(withServices: nil, options: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
                if self.step == .scanning { fail("the bootloader did not advertise again; double-press the half's reset and use the cable") }
            }
        }
    }

    func writeCtrl(_ bytes: [UInt8]) { peripheral?.writeValue(Data(bytes), for: ctrl!, type: .withResponse) }
    func writePkt(_ data: Data) { peripheral?.writeValue(data, for: pkt!, type: .withoutResponse) }
}

let dfu = DFU(image: image, initPacket: initPacket, scanTimeout: scanTimeout)
signal(SIGINT) { _ in log("\ninterrupted; the half stays in the bootloader until you run again or press reset"); exit(130) }
RunLoop.main.run()
