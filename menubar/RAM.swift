// RAM item: "RAM" over the memory used ("75%"), colored by the kernel's memory pressure.
import AppKit

struct RAMMetric: Metric {
    let caption = "RAM"
    let procKind = ProcSampler.Kind.ram

    func level(_ s: Snapshot) -> Level { Level(pressure: s.pressure) }
    func history(_ stats: Stats) -> [Double] { stats.ramHistory }

    func image(_ s: Snapshot) -> NSImage {
        Bar.image(caption: caption, values: [(Bar.value(Int(s.ram.rounded()), unit: "%", level: level(s)), "%")])
    }

    func key(_ s: Snapshot) -> String { "\(Int(s.ram.rounded())) \(s.pressure)" }

    func headers(_ s: Snapshot) -> [String] {
        let gb = Double(s.ramUsed) / 1_073_741_824, total = Double(MEMSIZE) / 1_073_741_824
        let pressure = ["normal", "elevada", "crítica"][level(s) == .normal ? 0 : level(s) == .elevated ? 1 : 2]
        return ["RAM \(pct(s.ram)) · \(dec(gb)) de \(Int(total.rounded())) GB · pressão \(pressure)"]
    }

    func format(_ r: ProcRow) -> String { bytes(UInt64(r.value)) }
}
