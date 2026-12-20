// How far the firmware on the keyboard is behind the keyboard repository the keymap window reads.
//
// `kb-ota send` records the commit whose CI built each half's firmware in ~/.cache/kb-ota/flashed.json
// (KB_OTA_FLASHED: another file). The keymap window draws img/crosses.yaml from the repository's working copy, so
// once that repository has firmware commits past the recorded one, the map shows keys the keyboard does not have
// yet: the window and the CROSSES menu then say "firmware atrás: N commits".
import Foundation

enum FirmwareLag {
    // What goes into the firmware: the paths that trigger zmk-for-crosses' CI build (.github/workflows/build.yml).
    // keymap-drawer's renders (img/), the README and docs do not count.
    static let paths = ["config", "boards", "src", "dts", "include", "zephyr", "CMakeLists.txt", "Kconfig", "build.yaml"]

    static var flashedPath: String {
        ProcessInfo.processInfo.environment["KB_OTA_FLASHED"].flatMap { $0.isEmpty ? nil : $0 }
            ?? NSString(string: "~/.cache/kb-ota/flashed.json").expandingTildeInPath
    }

    // Firmware commits in the YAML's repository past the recorded SHA, for the half furthest behind. nil means no
    // warning: no record, no SHA (a package of unknown origin), a SHA the repository does not have, not a git
    // repository, or nothing new.
    static func behind(yaml: String = Keymap.path, flashed: String = flashedPath) -> Int? {
        guard let data = FileManager.default.contents(atPath: flashed),
              let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let shas = ["left", "right"].compactMap { (record[$0] as? [String: Any])?["sha"] as? String }
            .filter { $0.count >= 7 && $0.allSatisfy(\.isHexDigit) }
        guard !shas.isEmpty,
              let top = git(["-C", (yaml as NSString).deletingLastPathComponent, "rev-parse", "--show-toplevel"]) else { return nil }
        let counts = Set(shas).compactMap { sha -> Int? in
            guard git(["-C", top, "cat-file", "-e", "\(sha)^{commit}"]) != nil else { return nil }
            return git(["-C", top, "rev-list", "--count", "\(sha)..HEAD", "--"] + paths).flatMap { Int($0) }
        }
        guard let n = counts.max(), n > 0 else { return nil }
        return n
    }

    static func text(_ n: Int) -> String { "firmware atrás: \(n) commit\(n == 1 ? "" : "s")" }

    // The app runs from launchd with a short PATH: Homebrew's git when present, else the system's.
    static let gitPath = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"

    // The command's output, trimmed; nil when it fails.
    static func git(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gitPath)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
