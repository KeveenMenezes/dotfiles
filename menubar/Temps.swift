// CPU and GPU temperatures on Apple Silicon, from the SMC (AppleSMCKeysEndpoint), as macmon and Stats do.
//
// The IOHID temperature services ("PMU tdie*") only give die-wide readings on this chip: they do not tell the
// CPU from the GPU (a full GPU load barely moves them). The SMC has per-core keys: "Tp*" (performance cores)
// and "Te*" (efficiency cores) for the CPU, "Tg*" for the GPU, as 4-byte floats ("flt "). A powered-down
// cluster's keys read a placeholder (exactly 40.0, or a few °C), so those are dropped. Only the few keys that
// can hold the maximum are read on each sample (about every 9 s, 2–8 keys plus one probe per part); the set is
// rebuilt every 10 minutes, when a powered-down cluster wakes up, or when the keys in use go quiet.
import Foundation
import IOKit

private struct SMCKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

// SMCKeyData_t of the kernel driver (80 bytes); `padding` keeps `result` at offset 40 like the C struct.
private struct SMCKeyData {
    var key: UInt32 = 0
    var vMajor: UInt8 = 0, vMinor: UInt8 = 0, vBuild: UInt8 = 0, vReserved: UInt8 = 0, vRelease: UInt16 = 0
    var plVersion: UInt16 = 0, plLength: UInt16 = 0, cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    var keyInfo = SMCKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
}

private func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }

private typealias Key = (UInt32, SMCKeyInfo)

// The temperature keys of one part (CPU or GPU).
private struct Group {
    var all: [Key] = [] // every candidate key
    var active: [Key] = [] // the few that carry the maximum: the only ones read on each sample
    var dormant: [Key] = [] // powered down at the last discovery
}

final class Temps {
    private var conn: io_connect_t = 0
    private var cpu = Group()
    private var gpu = Group()
    private var scanned = false
    private var discovered = Date.distantPast
    private var probe = 0

    private var lastLive: Date?
    private var broken = false // an SMC call failed at the IPC level (e.g. across a sleep): reconnect

    init() { open() }

    private func open() {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(s, &name)
            if conn == 0, String(cString: name) == "AppleSMCKeysEndpoint" { IOServiceOpen(s, mach_task_self_, 0, &conn) }
            IOObjectRelease(s)
        }
    }

    deinit { if conn != 0 { IOServiceClose(conn) } }

    private func call(_ input: inout SMCKeyData) -> SMCKeyData? {
        var out = SMCKeyData()
        var size = MemoryLayout<SMCKeyData>.stride
        let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCKeyData>.stride, &out, &size)
        if r != KERN_SUCCESS { broken = true }
        return r == KERN_SUCCESS && out.result == 0 ? out : nil
    }

    // Lists the temperature keys once (a few thousand SMC calls, done on the sampler's queue).
    private func scan() {
        scanned = true
        guard conn != 0 else { return }
        var q = SMCKeyData(); q.key = fourCC("#KEY"); q.data8 = 9
        guard let info = call(&q)?.keyInfo else { return }
        q.keyInfo = info; q.data8 = 5
        guard let o = call(&q) else { return }
        let count = withUnsafeBytes(of: o.bytes) { UInt32(bigEndian: $0.load(as: UInt32.self)) }
        let flt = fourCC("flt ")
        for i in 0..<count {
            var k = SMCKeyData(); k.data8 = 8; k.data32 = i
            guard let key = call(&k)?.key else { continue }
            let a = UInt8(key >> 24), b = UInt8((key >> 16) & 0xff)
            guard a == UInt8(ascii: "T"), [UInt8(ascii: "p"), UInt8(ascii: "e"), UInt8(ascii: "g")].contains(b) else { continue }
            var ki = SMCKeyData(); ki.key = key; ki.data8 = 9
            guard let info = call(&ki)?.keyInfo, info.dataType == flt, info.dataSize == 4 else { continue }
            if b == UInt8(ascii: "g") { gpu.all.append((key, info)) } else { cpu.all.append((key, info)) }
        }
        // "Tpx*" / "Tex*" (M4 Pro) read the hottest core of each group: the same maximum with far fewer keys.
        let x = UInt8(ascii: "x")
        let grouped = cpu.all.filter { UInt8(($0.0 >> 8) & 0xff) == x }
        if !grouped.isEmpty { cpu.all = grouped }
    }

    // Reads every key of the group once and keeps, as the ones to sample, the few live keys within 4 °C of
    // the hottest (the per-pair maxima; averages and cooler spots never hold the maximum). Keys that read a
    // placeholder belong to a powered-down cluster and are only checked now and then.
    private func discover(_ g: inout Group) {
        var live: [(Key, Float)] = []
        g.dormant = []
        for k in g.all {
            if let v = read(k) { live.append((k, v)) } else { g.dormant.append(k) }
        }
        let top = live.map(\.1).max() ?? 0
        g.active = live.filter { $0.1 >= top - 4 }.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
    }

    private func hottest(_ keys: [Key]) -> Float? {
        var best: Float?
        for k in keys {
            if let v = read(k), v > (best ?? 0) { best = v }
        }
        return best
    }

    private func read(_ k: Key) -> Float? {
        var q = SMCKeyData(); q.key = k.0; q.keyInfo = k.1; q.data8 = 5
        guard let o = call(&q) else { return nil }
        let v = withUnsafeBytes(of: o.bytes) { Float(bitPattern: UInt32(littleEndian: $0.load(as: UInt32.self))) }
        // placeholders of powered-down clusters: exactly 40.0, or near 0
        return v > 20 && v < 120 && v != 40 ? v : nil
    }

    // The hottest live sensor of each group, in °C; nil when none reads a plausible value.
    func sample() -> (cpu: Double?, gpu: Double?) {
        if broken || (lastLive.map { Date().timeIntervalSince($0) > 60 } ?? false) {
            // the connection failed, or nothing has read for a minute although keys exist: start over
            broken = false
            lastLive = Date()
            if conn != 0 { IOServiceClose(conn) }
            conn = 0
            open()
            discovered = .distantPast // and look for the live keys again
            if cpu.all.isEmpty && gpu.all.isEmpty { scanned = false }
        }
        if !scanned { scan() }
        let now = Date()
        var fresh = false
        if now.timeIntervalSince(discovered) > 600 {
            fresh = true
        } else {
            // a cluster that was powered down at the last discovery has woken up: look again. One dormant key
            // per part and sample (in turn) is enough, as a waking cluster brings all its keys back.
            probe += 1
            fresh = wakes(cpu.dormant) || wakes(gpu.dormant)
        }
        if fresh { rediscover(now) }
        var c = hottest(cpu.active), g = hottest(gpu.active)
        if !fresh, (c == nil && !cpu.all.isEmpty) || (g == nil && !gpu.all.isEmpty) {
            // the cluster that carried the maximum went to sleep
            rediscover(now)
            c = hottest(cpu.active)
            g = hottest(gpu.active)
        }
        if c != nil || g != nil || (cpu.all.isEmpty && gpu.all.isEmpty) { lastLive = Date() }
        return (c.map(Double.init), g.map(Double.init))
    }

    private func wakes(_ dormant: [Key]) -> Bool {
        !dormant.isEmpty && read(dormant[probe % dormant.count]) != nil
    }

    private func rediscover(_ now: Date) {
        discover(&cpu)
        discover(&gpu)
        discovered = now
    }
}
