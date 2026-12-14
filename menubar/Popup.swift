// The RAM / GPU / CPU status items and their popup: header lines, a 5-minute chart and the top processes,
// in an NSMenu like the CROSSES item's. Processes are sampled only while the menu is open.
import AppKit
import Charts
import SwiftUI

protocol Metric {
    var caption: String { get }
    var procKind: ProcSampler.Kind { get }
    func level(_ s: Snapshot) -> Level
    func image(_ s: Snapshot) -> NSImage
    func key(_ s: Snapshot) -> String // what the item shows; it is redrawn only when this changes
    func headers(_ s: Snapshot) -> [String]
    func format(_ r: ProcRow) -> String
}

final class PopupModel: ObservableObject {
    @Published var history: [Double] = []
    @Published var level = Level.normal
    @Published var rows: [ProcRow]? // nil while the first measurement is running
    var format: (ProcRow) -> String = { _ in "" }
}

struct PopupView: View {
    @ObservedObject var model: PopupModel
    static let width: CGFloat = 280
    static let rowCount = 5

    private struct Point: Identifiable {
        let id: Int
        let value: Double
    }

    private var points: [Point] {
        let h = model.history
        let start = HISTORY - h.count // the newest sample sits at the right edge
        return h.enumerated().map { Point(id: start + $0.offset, value: $0.element) }
    }

    var body: some View {
        let color = model.level.color
        VStack(alignment: .leading, spacing: 0) {
            Chart(points) { p in
                AreaMark(x: .value("t", p.id), y: .value("v", p.value))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.32), color.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("t", p.id), y: .value("v", p.value))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            .chartXScale(domain: 0...(HISTORY - 1))
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(.secondary.opacity(0.5))
                    AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%").font(.system(size: 8)).foregroundStyle(.secondary) }
                }
            }
            .frame(height: 64)
            .padding(.top, 6)
            HStack {
                Text("5 min atrás")
                Spacer()
                Text("agora")
            }
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
            .padding(.trailing, 26)

            Text("Top processos")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                .padding(.bottom, 3)
            ForEach(0..<Self.rowCount, id: \.self) { i in
                HStack(spacing: 8) {
                    if let rows = model.rows, i < rows.count {
                        Text(rows[i].name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(model.format(rows[i])).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text(i == 0 && model.rows == nil ? "Medindo…" : " ").foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .font(.system(size: 12))
                .frame(height: 18)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 17)
        .padding(.vertical, 6)
        .frame(width: Self.width)
    }
}

final class MetricItem: NSObject, NSMenuDelegate {
    let metric: Metric
    let stats: Stats
    let item: NSStatusItem
    let model = PopupModel()
    private let menu = NSMenu()
    private var headerItems: [NSMenuItem] = []
    private let procs = ProcSampler()
    private var timers: [Timer] = []
    private var open = false

    init(_ metric: Metric, stats: Stats) {
        self.metric = metric
        self.stats = stats
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.autosaveName = "menubar.\(metric.caption.lowercased())"
        model.format = metric.format
        buildMenu()
        render()
        stats.onUpdate.append { [weak self] in self?.update() }
    }

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false
        for _ in metric.headers(stats.now) {
            let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            i.isEnabled = false
            headerItems.append(i)
            menu.addItem(i)
        }
        menu.addItem(chartItem) // its SwiftUI view is made on the first open (memory stays low until then)
        menu.addItem(.separator())
        let monitor = NSMenuItem(title: "Abrir Monitor de Atividade", action: #selector(openActivityMonitor), keyEquivalent: "")
        monitor.target = self
        menu.addItem(monitor)
        let quit = NSMenuItem(title: "Sair", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
    }

    private let chartItem = NSMenuItem()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard chartItem.view == nil else { return }
        refreshPopup()
        let host = NSHostingView(rootView: PopupView(model: model))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        chartItem.view = host
    }

    private func update() {
        render()
        if open { refreshPopup() }
    }

    private var shown = ""

    func render() {
        let s = stats.now
        // Redraw the item only when its text changes: each redraw is copied over to the menu bar.
        let key = metric.key(s)
        guard key != shown else { return }
        shown = key
        let image = metric.image(s)
        if let b = item.button {
            // The values are drawn by a subview over a blank image of the same size: redrawing a subview costs
            // the menu bar less than swapping the button's image, which also re-lays out the item.
            if b.image?.size != image.size {
                let blank = NSImage(size: image.size, flipped: false) { _ in true }
                blank.isTemplate = false
                b.image = blank
            }
            if face.superview == nil {
                face.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin] // stays centered
                b.addSubview(face)
            }
            let bounds = b.bounds
            face.frame = NSRect(x: ((bounds.width - image.size.width) / 2).rounded(), y: ((bounds.height - image.size.height) / 2).rounded(),
                                width: image.size.width, height: image.size.height)
            face.image = image
            b.toolTip = metric.headers(s).joined(separator: "\n")
        }
    }

    private let face = Face()

    private func refreshPopup() {
        let s = stats.now
        for (i, line) in metric.headers(s).enumerated() where i < headerItems.count { headerItems[i].title = line }
        model.history = stats.history(metric.procKind)
        model.level = metric.level(s)
    }

    private func sampleProcs() {
        procs.top(metric.procKind, gpuTotal: stats.now.gpu) { [weak self] rows in
            guard let self, self.open, let rows else { return }
            self.model.rows = rows
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        open = true
        stats.watch(true)
        refreshPopup()
        model.rows = nil
        procs.reset()
        sampleProcs() // the baseline (and memory's first list)
        // The first CPU/GPU list half a second later, then every 1.5 s; the timer runs during menu tracking.
        let first = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in self?.sampleProcs() }
        let every = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.sampleProcs() }
        first.tolerance = 0.1
        every.tolerance = 0.2
        timers.forEach { $0.invalidate() }
        timers = [first, every]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
    }

    func menuDidClose(_ menu: NSMenu) {
        open = false
        stats.watch(false)
        timers.forEach { $0.invalidate() }
        timers = []
        procs.reset()
    }

    @objc func openActivityMonitor() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func quit() { NSApp.terminate(nil) }
}

// Draws the item's current image (see MetricItem.render).
final class Face: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) { image?.draw(in: bounds) }

    // clicks go to the status item's button underneath
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
