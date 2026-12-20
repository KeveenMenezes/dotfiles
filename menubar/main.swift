// Menubar — four status items, left to right: CROSSES (keyboard battery), RAM, GPU, CPU — and the Crosses keymap
// window (⌃⌥K or the CROSSES menu; KeymapWindow.swift). Build and install: ./install.sh.
// Development: `menubar --render DIR` writes the item images, the popups and the keymap window to PNGs (for
// checking the look without clicking the menu bar) and exits; `--render-keymap DIR` only the keymap window;
// `--dump-keymap [file]` prints the parsed keymap as JSON; `--firmware-lag [file]` how many firmware commits the
// keyboard is behind the file's repository (or "none"); `--selftest` checks the keymap parser and keys.
// `menubar --toggle-keymap` asks the running app to open or close the keymap window (herdr's prefix+ctrl+k, the
// keyboard's "mapa" key) and exits.
import AppKit
import SwiftUI

final class App: NSObject, NSApplicationDelegate {
    let stats = Stats()
    var items: [MetricItem] = []
    let crosses = Crosses()

    func applicationDidFinishLaunching(_ n: Notification) {
        // First launch: ask for the order CROSSES, RAM, GPU, CPU (left to right). A preferred position is the
        // distance from the right edge of the screen; after a ⌘-drag, the system keeps the user's order.
        let d = UserDefaults.standard
        let keys = ["cpu", "gpu", "ram", "crosses"].map { "NSStatusItem Preferred Position menubar.\($0)" }
        if keys.allSatisfy({ d.object(forKey: $0) == nil }) {
            for (i, k) in keys.enumerated() { d.set(280 + 60 * i, forKey: k) }
        }
        // Status items created later sit to the left, so create them right to left.
        for m in [CPUMetric(), GPUMetric(), RAMMetric()] as [Metric] { items.append(MetricItem(m, stats: stats)) }
        crosses.start()
        stats.start()
        KeymapHotKey.register()
        KeymapWindow.listenForToggle()
    }
}

// MARK: development render

func writePNG(_ rep: NSBitmapImageRep, _ path: String) {
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

func renderView<V: View>(_ view: V, dark: Bool, to path: String) {
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    writePNG(rep, path)
}

func renderImage(_ image: NSImage, dark: Bool, scale: CGFloat, to path: String) {
    let size = NSSize(width: image.size.width * scale, height: 32 * scale)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        NSColor(white: dark ? 0.16 : 0.92, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(x: 0, y: 5 * scale, width: image.size.width * scale, height: 22 * scale))
    }
    NSGraphicsContext.restoreGraphicsState()
    writePNG(rep, path)
}

func renderAll(to dir: String) {
    let stats = Stats()
    stats.start()
    let seconds = Double(ProcessInfo.processInfo.environment["RENDER_SECONDS"] ?? "7") ?? 7
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    let s = stats.now
    print("cpu \(pct(s.cpu)) cores \(s.cores.map { Int($0.rounded()) }) temp \(s.cpuTemp.map { dec($0) } ?? "-")")
    print("gpu \(pct(s.gpu)) temp \(s.gpuTemp.map { dec($0) } ?? "-") · ram \(pct(s.ram)) \(bytes(s.ramUsed)) pressure \(s.pressure)")
    for m in [CPUMetric(), GPUMetric(), RAMMetric()] as [Metric] {
        let name = m.caption.lowercased()
        for dark in [true, false] { renderImage(m.image(s), dark: dark, scale: 4, to: "\(dir)/item-\(name)-\(dark ? "dark" : "light").png") }
        let model = PopupModel()
        model.history = stats.history(m.procKind)
        if ProcessInfo.processInfo.environment["RENDER_FAKE_HISTORY"] != nil {
            // a made-up 5-minute history ending at the real samples, to judge the chart's look
            var v = model.history.first ?? 30
            model.history = (0..<(HISTORY - model.history.count)).map { _ in v = min(max(v + .random(in: -9...9), 2), 98); return v } + model.history
        }
        model.level = m.level(s)
        model.format = m.format
        let procs = ProcSampler()
        var rows: [ProcRow]?
        for _ in 0..<2 {
            var done = false
            procs.top(m.procKind, gpuTotal: s.gpu) { rows = $0; done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        }
        model.rows = rows
        print(m.headers(s).joined(separator: " | "), "→", (rows ?? []).map { "\($0.name) \(m.format($0))" }.joined(separator: ", "))
        for dark in [true, false] { renderView(PopupView(model: model), dark: dark, to: "\(dir)/popup-\(name)-\(dark ? "dark" : "light").png") }
    }
    KeymapWindow.render(to: dir)
}

let args = CommandLine.arguments
if args.contains("--toggle-keymap") { // no NSApplication: only the notification to the running app
    KeymapWindow.postToggle()
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
    renderAll(to: args[i + 1])
    exit(0)
}
if let i = args.firstIndex(of: "--render-keymap"), i + 1 < args.count {
    KeymapWindow.render(to: args[i + 1])
    exit(0)
}
if let i = args.firstIndex(of: "--dump-keymap") {
    do {
        print(try Keymap.load(path: i + 1 < args.count ? args[i + 1] : Keymap.path).json())
        exit(0)
    } catch {
        FileHandle.standardError.write("menubar: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
if let i = args.firstIndex(of: "--firmware-lag") {
    print(FirmwareLag.behind(yaml: i + 1 < args.count ? args[i + 1] : Keymap.path).map(String.init) ?? "none")
    exit(0)
}
if args.contains("--selftest") { exit(keymapSelftest() ? 0 : 1) }
let delegate = App()
app.delegate = delegate
app.run()
