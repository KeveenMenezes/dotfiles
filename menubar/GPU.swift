// GPU item: "GPU" over the GPU utilization and the GPU temperature ("35% 44°").
import AppKit

struct GPUMetric: Metric {
    let caption = "GPU"
    let procKind = ProcSampler.Kind.gpu

    func level(_ s: Snapshot) -> Level { Level(percent: s.gpu) }
    func history(_ stats: Stats) -> [Double] { stats.gpuHistory }

    func image(_ s: Snapshot) -> NSImage {
        var values = [(Bar.value(Int(s.gpu.rounded()), unit: "%", level: level(s)), "%")]
        if let t = s.gpuTemp { values.append((Bar.value(Int(t.rounded()), unit: "°", level: Level(celsius: t)), "°")) }
        return Bar.image(caption: caption, values: values)
    }

    func key(_ s: Snapshot) -> String { "\(Int(s.gpu.rounded())) \(s.gpuTemp.map { Int($0.rounded()) } ?? -1)" }

    func headers(_ s: Snapshot) -> [String] {
        ["GPU \(pct(s.gpu))" + (s.gpuTemp.map { " · \(Int($0.rounded()))°" } ?? "")]
    }

    func format(_ r: ProcRow) -> String { r.value < 9.95 ? "\(dec(r.value))%" : pct(r.value) }
}
