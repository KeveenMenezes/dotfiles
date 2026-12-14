// CPU item: "CPU" over the total load and the CPU temperature ("4% 47°").
import AppKit

struct CPUMetric: Metric {
    let caption = "CPU"
    let procKind = ProcSampler.Kind.cpu

    func level(_ s: Snapshot) -> Level { Level(percent: Double(s.shown.cpu)) }

    func image(_ s: Snapshot) -> NSImage {
        var values = [(Bar.value(s.shown.cpu, unit: "%", level: level(s)), "%")]
        if let t = s.shown.cpuTemp { values.append((Bar.value(t, unit: "°", level: Level(celsius: Double(t))), "°")) }
        return Bar.image(caption: caption, values: values)
    }

    func key(_ s: Snapshot) -> String { "\(s.shown.cpu) \(s.shown.cpuTemp ?? -1)" }

    func headers(_ s: Snapshot) -> [String] {
        ["CPU \(s.shown.cpu)%" + (s.shown.cpuTemp.map { " · \($0)°" } ?? ""),
         "P-cores \(pct(s.pLoad)) · E-cores \(pct(s.eLoad))"]
    }

    func format(_ r: ProcRow) -> String { r.value < 9.95 ? "\(dec(r.value))%" : pct(r.value) }
}
