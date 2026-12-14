// System metrics sampled every 3 s on a background queue: per-core CPU load, memory used and pressure,
// GPU utilization, CPU/GPU temperatures (every ~9 s), plus 5 minutes of history for the charts.
// The main thread is woken only when what the items show changes, or while a popup is open.
import AppKit
import IOKit

let E_CORES = sysctlInt("hw.perflevel1.logicalcpu") // the first logical CPUs on Apple Silicon
let P_CORES = sysctlInt("hw.perflevel0.logicalcpu")
let MEMSIZE = UInt64(sysctlInt("hw.memsize"))
let INTERVAL: TimeInterval = 3
let HISTORY = 100 // 5 min at one sample every 3 s
let TEMP_INTERVAL: TimeInterval = 8.5 // temperatures change slowly; every third tick

func sysctlInt(_ name: String) -> Int {
    var v: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return 0 }
    // 4-byte values land in the low bytes
    return size == 4 ? Int(Int32(truncatingIfNeeded: v)) : Int(v)
}

// What the items show: whole numbers, each held until the reading moves a full point away from it, so a
// value hovering around 49.5 does not flip 49↔50 (and redraw) on every tick.
struct Shown: Equatable {
    var cpu = 0, gpu = 0, ram = 0
    var cpuTemp: Int?, gpuTemp: Int?
    var pressure = 1
}

struct Snapshot {
    var cores: [Double] = [] // 0...100 per logical CPU, E cores first
    var cpu: Double = 0 // average of the cores
    var cpuTemp: Double?
    var gpu: Double = 0
    var gpuTemp: Double?
    var ramUsed: UInt64 = 0
    var pressure = 1
    var shown = Shown()

    var pLoad: Double { avg(cores.dropFirst(E_CORES)) }
    var eLoad: Double { avg(cores.prefix(E_CORES)) }
    var ram: Double { MEMSIZE > 0 ? Double(ramUsed) / Double(MEMSIZE) * 100 : 0 }

    private func avg(_ s: ArraySlice<Double>) -> Double { s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count) }
}

final class Stats {
    // Read on the main thread only.
    private(set) var now = Snapshot()
    var onUpdate: [() -> Void] = []

    // Owned by `queue`.
    private let queue = DispatchQueue(label: "local.menubar.stats", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let host = mach_host_self()
    private var prevTicks: [UInt32] = []
    private var temps: Temps?
    private var accelerator: io_service_t = 0
    private var lastTemps = Date.distantPast
    private var cpuTemp: Double?
    private var gpuAvg: Double?
    private var gpuTemp: Double?
    private var shown = Shown()
    private var posted: Shown?
    private var watchers = 0 // open popups
    private var cpuHistory: [Double] = []
    private var gpuHistory: [Double] = []
    private var ramHistory: [Double] = []

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        // a generous leeway lets the system batch this wakeup with others
        t.schedule(deadline: .now(), repeating: INTERVAL, leeway: .milliseconds(900))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // A popup opened / closed: while one is open, every sample reaches the main thread.
    func watch(_ on: Bool) {
        queue.async { [self] in watchers = max(watchers + (on ? 1 : -1), 0) }
    }

    // The 5-minute history of a metric, for the charts (called on the main thread).
    func history(_ kind: ProcSampler.Kind) -> [Double] {
        queue.sync {
            switch kind {
            case .cpu: return cpuHistory
            case .gpu: return gpuHistory
            case .ram: return ramHistory
            }
        }
    }

    private func tick() {
        var s = Snapshot()
        s.cores = cpuCores()
        s.cpu = s.cores.isEmpty ? 0 : s.cores.reduce(0, +) / Double(s.cores.count)
        (s.ramUsed, s.pressure) = memory()
        // The accelerator's figure is close to instantaneous and jumps (0 ↔ 15% at idle as frames are drawn);
        // averaged with the previous tick it reads like the CPU's interval average and redraws less often.
        let g = gpuUtilization()
        gpuAvg = gpuAvg.map { ($0 + g) / 2 } ?? g
        s.gpu = gpuAvg ?? g
        let date = Date()
        if date.timeIntervalSince(lastTemps) >= TEMP_INTERVAL {
            lastTemps = date
            if temps == nil { temps = Temps() }
            let t = temps?.sample()
            // light smoothing: a hot spot waking up for a moment should not make the number jump around
            cpuTemp = smooth(cpuTemp, t?.cpu)
            gpuTemp = smooth(gpuTemp, t?.gpu)
        }
        s.cpuTemp = cpuTemp
        s.gpuTemp = gpuTemp
        push(&cpuHistory, s.cpu)
        push(&gpuHistory, s.gpu)
        push(&ramHistory, s.ram)

        shown.cpu = hold(shown.cpu, s.cpu)
        shown.gpu = hold(shown.gpu, s.gpu)
        shown.ram = hold(shown.ram, s.ram)
        shown.cpuTemp = s.cpuTemp.map { hold(shown.cpuTemp, $0) }
        shown.gpuTemp = s.gpuTemp.map { hold(shown.gpuTemp, $0) }
        shown.pressure = s.pressure
        s.shown = shown
        guard shown != posted || watchers > 0 else { return } // nothing new to show: the main thread sleeps on
        posted = shown
        DispatchQueue.main.async { [self] in
            now = s
            onUpdate.forEach { $0() }
        }
    }

    private func hold(_ old: Int?, _ v: Double) -> Int {
        guard let old, abs(v - Double(old)) < 1 else { return Int(v.rounded()) }
        return old
    }

    private func smooth(_ old: Double?, _ new: Double?) -> Double? {
        guard let new else { return nil }
        guard let old else { return new }
        return old * 0.5 + new * 0.5
    }

    private func push(_ h: inout [Double], _ v: Double) {
        if h.count >= HISTORY { h.removeFirst(h.count - HISTORY + 1) }
        h.append(v)
    }

    // MARK: CPU — tick deltas per core since the previous sample

    private func cpuCores() -> [Double] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var n: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &n) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(n) * MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(n)).map { UInt32(bitPattern: info[$0]) }
        defer { prevTicks = ticks }
        guard prevTicks.count == ticks.count else { return [] }
        let states = Int(CPU_STATE_MAX)
        return (0..<Int(count)).map { cpu in
            func d(_ state: Int32) -> Double { Double(ticks[cpu * states + Int(state)] &- prevTicks[cpu * states + Int(state)]) }
            let busy = d(CPU_STATE_USER) + d(CPU_STATE_SYSTEM) + d(CPU_STATE_NICE)
            let total = busy + d(CPU_STATE_IDLE)
            return total > 0 ? busy / total * 100 : 0
        }
    }

    // MARK: memory — "Memory Used" as Activity Monitor counts it: app memory + wired + compressed

    private func memory() -> (UInt64, Int) {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let pressure = sysctlInt("kern.memorystatus_vm_pressure_level")
        guard r == KERN_SUCCESS else { return (0, pressure) }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(vm.internal_page_count) - min(UInt64(vm.purgeable_count), UInt64(vm.internal_page_count))
        let used = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
        return (used, pressure)
    }

    // MARK: GPU — the accelerator's own utilization counter

    private func gpuUtilization() -> Double {
        if accelerator == 0 { accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator")) }
        guard accelerator != 0,
              let stats = IORegistryEntryCreateCFProperty(accelerator, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
              .takeRetainedValue() as? [String: Any],
              let u = stats["Device Utilization %"] as? NSNumber
        else { return 0 }
        return min(max(u.doubleValue, 0), 100)
    }
}

// MARK: processes — sampled only while a popup is open

struct ProcRow: Identifiable, Equatable {
    let id: pid_t
    let name: String
    let value: Double // CPU or GPU % (per core, like Activity Monitor), or bytes for memory
}

final class ProcSampler {
    private let queue = DispatchQueue(label: "local.menubar.procs", qos: .userInitiated)
    private var prevCPU: [pid_t: UInt64] = [:]
    private var prevGPU: [pid_t: UInt64] = [:]
    private var prevTime: UInt64 = 0
    private var names: [pid_t: String] = [:]
    private let timebase: (UInt64, UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(tb.denom))
    }()

    enum Kind { case cpu, ram, gpu }

    func reset() {
        queue.async { [self] in prevCPU = [:]; prevGPU = [:]; prevTime = 0; names = [:] }
    }

    // Top `n` processes; nil until there are two samples to compare (CPU / GPU). `gpuTotal` is the device
    // utilization the GPU shares are scaled to. Calls back on the main thread.
    func top(_ kind: Kind, n: Int = 5, gpuTotal: Double = 0, done: @escaping ([ProcRow]?) -> Void) {
        queue.async { [self] in
            let rows = sample(kind, n: n, gpuTotal: gpuTotal)
            DispatchQueue.main.async { done(rows) }
        }
    }

    private func sample(_ kind: Kind, n: Int, gpuTotal: Double) -> [ProcRow]? {
        let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let dt = Double(t - prevTime)
        let first = prevTime == 0
        prevTime = t
        switch kind {
        case .cpu, .ram:
            var cpu: [pid_t: UInt64] = [:]
            var rows: [ProcRow] = []
            for pid in allPids() {
                var ri = rusage_info_v4()
                let r = withUnsafeMutablePointer(to: &ri) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                guard r == 0 else { continue } // other users' processes (root) are not readable
                if kind == .ram {
                    rows.append(ProcRow(id: pid, name: "", value: Double(ri.ri_phys_footprint)))
                } else {
                    let ns = (ri.ri_user_time + ri.ri_system_time) * timebase.0 / timebase.1 // mach ticks → ns
                    cpu[pid] = ns
                    if !first, let old = prevCPU[pid], ns >= old {
                        rows.append(ProcRow(id: pid, name: "", value: Double(ns - old) / dt * 100))
                    }
                }
            }
            if kind == .cpu {
                prevCPU = cpu
                if first { return nil }
            }
            return named(rows, n: n)
        case .gpu:
            let gpu = gpuTimes()
            defer { prevGPU = gpu }
            if first { return nil }
            var rows: [ProcRow] = []
            for (pid, ns) in gpu {
                if let old = prevGPU[pid], ns > old { rows.append(ProcRow(id: pid, name: "", value: Double(ns - old) / dt * 100)) }
            }
            // The per-client counters run behind the device's own utilization (about half of it under a full
            // load on this Mac), so show each process's share of the GPU time scaled to the device's figure.
            let sum = rows.reduce(0) { $0 + $1.value }
            if sum > 0 { rows = rows.map { ProcRow(id: $0.id, name: "", value: $0.value / sum * gpuTotal) } }
            return named(rows, n: n)
        }
    }

    private func named(_ rows: [ProcRow], n: Int) -> [ProcRow] {
        rows.sorted { $0.value > $1.value }.prefix(n).map { ProcRow(id: $0.id, name: name($0.id), value: $0.value) }
    }

    private func allPids() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(got, 0))).filter { $0 > 0 }
    }

    private func name(_ pid: pid_t) -> String {
        if let n = names[pid] { return n }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let full = proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : ""
        var n = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        if n.isEmpty || n.first?.isNumber == true { n = (full as NSString).lastPathComponent }
        if n.first?.isNumber == true {
            // an executable named after its version (".../claude/versions/2.1.3"): name it after its folder
            n = full.split(separator: "/").reversed().first { c in
                c.first?.isNumber == false && !["versions", "bin", "libexec", "current"].contains(c)
            }.map(String.init) ?? n
        }
        if n.isEmpty {
            var buf = [CChar](repeating: 0, count: 256)
            proc_name(pid, &buf, UInt32(buf.count))
            n = String(cString: buf)
        }
        if n.isEmpty { n = "pid \(pid)" }
        names[pid] = n
        return n
    }

    // GPU time (ns) per process, summed over its AGXDeviceUserClient entries ("AppUsage" →
    // "accumulatedGPUTime"; the owner is in "IOUserClientCreator" = "pid N, name").
    private func gpuTimes() -> [pid_t: UInt64] {
        var out: [pid_t: UInt64] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(it) }
        while case let acc = IOIteratorNext(it), acc != 0 {
            defer { IOObjectRelease(acc) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(acc, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let c = IOIteratorNext(children), c != 0 {
                defer { IOObjectRelease(c) }
                guard let usage = IORegistryEntryCreateCFProperty(c, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [[String: Any]], !usage.isEmpty,
                    let creator = IORegistryEntryCreateCFProperty(c, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String,
                    creator.hasPrefix("pid "),
                    let pid = pid_t(creator.dropFirst(4).prefix { $0.isNumber })
                else { continue }
                let ns = usage.reduce(UInt64(0)) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
                out[pid, default: 0] += ns
            }
        }
        return out
    }
}
