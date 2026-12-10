// Dark Dock icons for Chrome and Figma. Both ship a dark variant in their asset catalog (Assets.car), but the
// Dock keeps showing the light one; this renders the app's own icon in the dark appearance and sets it as
// the app's custom icon, so it is always the dark one.
// How: a stub bundle (the app's Info.plist + Assets.car + an empty executable) in a temp folder, whose icon
// macOS draws at 1024 px with the dark appearance; the stub avoids the custom icon already set on the app.
// An app update replaces the bundle and drops the icon: run it again (install.sh runs it). Setting the
// icon needs the terminal under Privacy & Security → App Management.
//   swift desktop/dark-app-icons.swift [chrome|figma …]             (default: both)
//   swift desktop/dark-app-icons.swift --png DIR [chrome|figma …]   previews only, sets nothing
import AppKit

let apps: [String: String] = [
    "chrome": "/Applications/Google Chrome.app",
    "figma": "/Applications/Figma.app",
]
var pngDir: String?
var names: [String] = []
var argv = Array(CommandLine.arguments.dropFirst())
while let a = argv.first {
    argv.removeFirst()
    if a == "--png", let d = argv.first { pngDir = d; argv.removeFirst() } else { names.append(a) }
}
if names.isEmpty { names = ["chrome", "figma"] }

let fm = FileManager.default

func darkIcon(of app: String) throws -> NSBitmapImageRep {
    let tmp = fm.temporaryDirectory.appendingPathComponent("dark-icon-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: tmp) }
    let stub = tmp.appendingPathComponent((app as NSString).lastPathComponent)
    let contents = stub.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
    try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    let src = URL(fileURLWithPath: app).appendingPathComponent("Contents")
    try fm.copyItem(at: src.appendingPathComponent("Info.plist"), to: contents.appendingPathComponent("Info.plist"))
    for res in try fm.contentsOfDirectory(atPath: src.appendingPathComponent("Resources").path)
    where res.hasSuffix(".car") || res.hasSuffix(".icns") {
        try fm.copyItem(at: src.appendingPathComponent("Resources/" + res), to: contents.appendingPathComponent("Resources/" + res))
    }
    // an executable, or macOS draws the icon with a "can't open" mark
    let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
    let exe = info?["CFBundleExecutable"] as? String ?? "stub"
    try fm.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/" + exe).path)

    var rep: NSBitmapImageRep?
    NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
        let icon = NSWorkspace.shared.icon(forFile: stub.path)
        var rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        if let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) { rep = NSBitmapImageRep(cgImage: cg) }
    }
    guard let r = rep else { throw NSError(domain: "dark-icon", code: 1) }
    r.size = NSSize(width: 512, height: 512)
    return r
}

var failed = false
for name in names {
    guard let app = apps[name] else { FileHandle.standardError.write("unknown app \(name)\n".data(using: .utf8)!); exit(2) }
    guard fm.fileExists(atPath: app) else { print("skip \(name): \(app) not found"); continue }
    do {
        let rep = try darkIcon(of: app)
        if let dir = pngDir {
            let out = "\(dir)/\(name)-dark.png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
            print("wrote \(out)")
            continue
        }
        let icon = NSImage(size: rep.size)
        icon.addRepresentation(rep)
        if NSWorkspace.shared.setIcon(icon, forFile: app, options: []) {
            print("dark icon set on \(app)")
        } else {
            FileHandle.standardError.write("could not set the icon on \(app) (App Management permission?)\n".data(using: .utf8)!)
            failed = true
        }
    } catch {
        FileHandle.standardError.write("\(name): \(error)\n".data(using: .utf8)!)
        failed = true
    }
}
exit(failed ? 1 : 0)
