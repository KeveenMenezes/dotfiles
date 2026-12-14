// GPU item: "GPU" over the GPU utilization and the GPU temperature ("35% 44°").
import AppKit

struct GPUMetric: Metric {
    let caption = "GPU"
    let procKind = ProcSampler.Kind.gpu

    func level(_ s: Snapshot) -> Level { Level(percent: Double(s.shown.gpu)) }

    func image(_ s: Snapshot) -> NSImage {
        var values = [(Bar.value(s.shown.gpu, unit: "%", level: level(s)), "%")]
        if let t = s.shown.gpuTemp { values.append((Bar.value(t, unit: "°", level: Level(celsius: Double(t))), "°")) }
        return Bar.image(caption: caption, values: values)
    }

    func key(_ s: Snapshot) -> String { "\(s.shown.gpu) \(s.shown.gpuTemp ?? -1)" }

    func headers(_ s: Snapshot) -> [String] {
        ["GPU \(s.shown.gpu)%" + (s.shown.gpuTemp.map { " · \($0)°" } ?? "")]
    }

    func format(_ r: ProcRow) -> String { r.value < 9.95 ? "\(dec(r.value))%" : pct(r.value) }
}
