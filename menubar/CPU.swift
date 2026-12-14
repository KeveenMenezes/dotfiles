// CPU item: "CPU" over the total load and the CPU temperature ("4% 47°").
import AppKit

struct CPUMetric: Metric {
    let caption = "CPU"
    let procKind = ProcSampler.Kind.cpu

    func level(_ s: Snapshot) -> Level { Level(percent: s.cpu) }
    func history(_ stats: Stats) -> [Double] { stats.cpuHistory }

    func image(_ s: Snapshot) -> NSImage {
        var values = [(Bar.value(Int(s.cpu.rounded()), unit: "%", level: level(s)), "%")]
        if let t = s.cpuTemp { values.append((Bar.value(Int(t.rounded()), unit: "°", level: Level(celsius: t)), "°")) }
        return Bar.image(caption: caption, values: values)
    }

    func key(_ s: Snapshot) -> String { "\(Int(s.cpu.rounded())) \(s.cpuTemp.map { Int($0.rounded()) } ?? -1)" }

    func headers(_ s: Snapshot) -> [String] {
        ["CPU \(pct(s.cpu))" + (s.cpuTemp.map { " · \(Int($0.rounded()))°" } ?? ""),
         "P-cores \(pct(s.pLoad)) · E-cores \(pct(s.eLoad))"]
    }

    func format(_ r: ProcRow) -> String { r.value < 9.95 ? "\(dec(r.value))%" : pct(r.value) }
}
