// CPU and GPU temperatures on Apple Silicon, from the SMC (AppleSMCKeysEndpoint), as macmon and Stats do.
//
// The IOHID temperature services ("PMU tdie*") only give die-wide readings on this chip: they do not tell the
// CPU from the GPU (a full GPU load barely moves them). The SMC has per-core keys: "Tp*" (performance cores)
// and "Te*" (efficiency cores) for the CPU, "Tg*" for the GPU, as 4-byte floats ("flt "). A powered-down
// cluster's keys read a placeholder (exactly 40.0, or a few °C), so those are dropped. Read every 4 s.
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

final class Temps {
    private var conn: io_connect_t = 0
    private var cpuKeys: [(UInt32, SMCKeyInfo)] = []
    private var gpuKeys: [(UInt32, SMCKeyInfo)] = []
    private var scanned = false

    var available: Bool { !cpuKeys.isEmpty || !gpuKeys.isEmpty }

    init() {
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
            if b == UInt8(ascii: "g") { gpuKeys.append((key, info)) } else { cpuKeys.append((key, info)) }
        }
        // "Tpx*" / "Tex*" (M4 Pro) read the hottest core of each group: the same maximum with a fifth of the
        // calls, and each SMC call costs kernel time.
        let x = UInt8(ascii: "x")
        let grouped = cpuKeys.filter { UInt8(($0.0 >> 8) & 0xff) == x }
        if !grouped.isEmpty { cpuKeys = grouped }
    }

    private func read(_ k: (UInt32, SMCKeyInfo)) -> Float? {
        var q = SMCKeyData(); q.key = k.0; q.keyInfo = k.1; q.data8 = 5
        guard let o = call(&q) else { return nil }
        let v = withUnsafeBytes(of: o.bytes) { Float(bitPattern: UInt32(littleEndian: $0.load(as: UInt32.self))) }
        // placeholders of powered-down clusters: exactly 40.0, or near 0
        return v > 20 && v < 120 && v != 40 ? v : nil
    }

    // The hottest live sensor of each group, in °C; nil when none reads a plausible value.
    func sample() -> (cpu: Double?, gpu: Double?) {
        if !scanned { scan() }
        let cpu = cpuKeys.compactMap(read).max()
        let gpu = gpuKeys.compactMap(read).max()
        return (cpu.map(Double.init), gpu.map(Double.init))
    }
}
