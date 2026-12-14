// The Crosses keymap, read from the YAML that keymap-drawer generates in the keyboard repository
// (zmk-for-crosses/img/crosses.yaml; KEYMAP_YAML points to another file). Drawn by KeymapWindow.swift.
//
// The file is parsed here without a YAML library: keymap-drawer writes a small subset of YAML, which is all
// this reads — a top-level `layers:` mapping of layer name → 42 entries, as a block list (`- x`) or a flow
// list (`[a, b, …]`, possibly over several lines); each entry a scalar (plain, 'single' with '' for a quote,
// or "double") or a flow mapping `{t: tap, h: hold, type: trans|held}`. Plain scalars stay text (`7` is "7";
// `null`, `~` and empty are blank), which is how keymap-drawer's labels read.
import Foundation

struct KeymapKey: Equatable {
    var tap: String
    var hold: String
    var type: String? // "trans" (falls through to a lower layer), "held" (the key holding this layer) or nil

    var isTrans: Bool { type == "trans" }
    var isHeld: Bool { type == "held" }
}

enum KeymapError: Error, CustomStringConvertible {
    case unreadable(String)
    case syntax(line: Int, String)
    case noLayers
    case keyCount(layer: String, Int)

    var description: String {
        switch self {
        case .unreadable(let path): return "Não consegui ler \(path) (KEYMAP_YAML escolhe outro arquivo)."
        case .syntax(let line, let what): return "YAML inválido na linha \(line): \(what)."
        case .noLayers: return "O arquivo não tem a seção layers: do keymap-drawer."
        case .keyCount(let layer, let n): return "A camada \(layer) tem \(n) teclas; o Crosses tem \(Keymap.keyCount)."
        }
    }
}

struct Keymap: Equatable {
    // The layers shown first, in this order (names as defined in the keymap); the others follow in file order.
    static let first = ["Fluxo", "Func", "NumSetas", "Pontuacao", "Base", "Mouse"]
    static let keyCount = 42 // 3 rows x 12, then 6 thumbs (3 per half)

    var names: [String] // display order
    var layers: [String: [KeymapKey]]

    static var path: String {
        ProcessInfo.processInfo.environment["KEYMAP_YAML"]
            ?? NSString(string: "~/Documents/personal/projects/zmk-for-crosses/img/crosses.yaml").expandingTildeInPath
    }

    static func load(path: String = Keymap.path) throws -> Keymap {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
            throw KeymapError.unreadable(path)
        }
        return try parse(text)
    }

    static func parse(_ text: String) throws -> Keymap {
        let fileOrder = try YAMLSubset(text).layers()
        var layers: [String: [KeymapKey]] = [:]
        for (name, node) in fileOrder {
            guard case .seq(let entries) = node else { throw KeymapError.keyCount(layer: name, 0) }
            guard entries.count == keyCount else { throw KeymapError.keyCount(layer: name, entries.count) }
            layers[name] = entries.map(key)
        }
        let all = fileOrder.map(\.0)
        return Keymap(names: first.filter { layers[$0] != nil } + all.filter { !first.contains($0) }, layers: layers)
    }

    private static func key(_ node: YAMLSubset.Node) -> KeymapKey {
        switch node {
        case .scalar(let s): return KeymapKey(tap: s ?? "", hold: "", type: nil)
        case .seq: return KeymapKey(tap: "", hold: "", type: nil)
        case .map(let pairs):
            func text(_ k: String) -> String? {
                guard let v = pairs.first(where: { $0.0 == k })?.1, case .scalar(let s) = v else { return nil }
                return s
            }
            return KeymapKey(tap: text("t") ?? "", hold: text("h") ?? "", type: text("type"))
        }
    }

    // `menubar --dump-keymap [file]`: the parsed layers as JSON, for menubar/test-keymap.sh to compare with PyYAML.
    func json() -> String {
        let obj: [String: Any] = [
            "order": names,
            "layers": layers.mapValues { $0.map { [$0.tap, $0.hold, $0.type as Any? ?? NSNull()] } },
        ]
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }
}

// The YAML subset described at the top of this file.
struct YAMLSubset {
    indirect enum Node: Equatable {
        case scalar(String?) // nil: null / empty
        case seq([Node])
        case map([(String, Node)])

        static func == (a: Node, b: Node) -> Bool {
            switch (a, b) {
            case (.scalar(let x), .scalar(let y)): return x == y
            case (.seq(let x), .seq(let y)): return x == y
            case (.map(let x), .map(let y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            default: return false
            }
        }
    }

    let lines: [String]

    init(_ text: String) {
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private static func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }
    private static func blank(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("#")
    }

    // The `layers:` mapping, in file order.
    func layers() throws -> [(String, Node)] {
        guard var i = lines.firstIndex(where: { Self.indent($0) == 0 && ($0 == "layers:" || $0.hasPrefix("layers: ") || $0.hasPrefix("layers:#")) })
        else { throw KeymapError.noLayers }
        i += 1
        var out: [(String, Node)] = []
        var keyIndent: Int?
        while i < lines.count {
            let line = lines[i]
            if Self.blank(line) { i += 1; continue }
            let ind = Self.indent(line)
            if ind == 0 { break } // the next top-level key
            if keyIndent == nil { keyIndent = ind }
            guard ind == keyIndent else { throw KeymapError.syntax(line: i + 1, "indentação inesperada") }
            var flow = Flow(Array(line.dropFirst(ind)), line: i + 1)
            let name = try flow.mappingKey()
            let rest = String(flow.rest).trimmingCharacters(in: .whitespaces)
            i += 1
            if rest.isEmpty || rest.hasPrefix("#") {
                // a block list: `- entry` lines at this indentation or deeper
                var items: [Node] = []
                while i < lines.count {
                    let l = lines[i]
                    if Self.blank(l) { i += 1; continue }
                    let li = Self.indent(l)
                    let body = l.dropFirst(li)
                    guard li >= ind, body == "-" || body.hasPrefix("- ") else { break }
                    let start = i
                    var text = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
                    if text.hasPrefix("[") || text.hasPrefix("{") { text = joined(text, from: &i) } else { i += 1 }
                    var f = Flow(Array(text), line: start + 1)
                    items.append(try f.blockEntry())
                }
                out.append((name, .seq(items)))
            } else {
                let start = i
                i -= 1
                let text = joined(rest, from: &i)
                var f = Flow(Array(text), line: start)
                out.append((name, try f.blockEntry()))
            }
        }
        if out.isEmpty { throw KeymapError.noLayers }
        return out
    }

    // A flow collection that starts on line i, joined with the following lines until its brackets close.
    private func joined(_ first: String, from i: inout Int) -> String {
        var text = first
        i += 1
        while Flow.depth(text) > 0 && i < lines.count {
            text += " " + lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
        }
        return text
    }

    struct Flow {
        var s: [Character]
        var p = 0
        let line: Int

        init(_ s: [Character], line: Int) {
            self.s = s
            self.line = line
        }

        var rest: ArraySlice<Character> { s[p...] }

        // Open brackets left at the end of text, quotes taken into account.
        static func depth(_ text: String) -> Int {
            var d = 0, quote: Character?
            let it = Array(text)
            var i = 0
            while i < it.count {
                let c = it[i]
                if let q = quote {
                    if q == "'" && c == "'" { if i + 1 < it.count && it[i + 1] == "'" { i += 1 } else { quote = nil } }
                    else if q == "\"" && c == "\\" { i += 1 }
                    else if q == "\"" && c == "\"" { quote = nil }
                } else if c == "'" || c == "\"" {
                    if i == 0 || " [{,:".contains(it[i - 1]) { quote = c }
                } else if c == "[" || c == "{" { d += 1 }
                else if c == "]" || c == "}" { d -= 1 }
                else if c == "#" && i > 0 && it[i - 1] == " " { break }
                i += 1
            }
            return d
        }

        func fail(_ what: String) -> KeymapError { .syntax(line: line, what) }

        mutating func skipSpaces() { while p < s.count && s[p] == " " { p += 1 } }
        var atEnd: Bool { p >= s.count || (s[p] == "#" && (p == 0 || s[p - 1] == " ")) }

        // `name:` at the start of a mapping line.
        mutating func mappingKey() throws -> String {
            let key: String
            if p < s.count && (s[p] == "'" || s[p] == "\"") {
                key = try quoted()
            } else {
                var k = ""
                while p < s.count && !(s[p] == ":" && (p + 1 == s.count || s[p + 1] == " ")) { k.append(s[p]); p += 1 }
                key = k.trimmingCharacters(in: .whitespaces)
            }
            skipSpaces()
            guard p < s.count, s[p] == ":" else { throw fail("esperava ':' depois de \(key)") }
            p += 1
            return key
        }

        // One entry of a block list, or the value after `name:`: a flow collection, a quoted or a plain scalar.
        mutating func blockEntry() throws -> Node {
            skipSpaces()
            guard p < s.count else { return .scalar(nil) }
            let node: Node
            switch s[p] {
            case "[", "{", "'", "\"": node = try value(flow: false)
            default:
                var t = ""
                while !atEnd { t.append(s[p]); p += 1 }
                // `- a: b` is a one-pair mapping (keymap-drawer quotes labels with ': ', so only by hand)
                if let r = t.range(of: ": ") {
                    return .map([(t[..<r.lowerBound].trimmingCharacters(in: .whitespaces), Self.plain(String(t[r.upperBound...])))])
                }
                return Self.plain(t)
            }
            skipSpaces()
            guard atEnd else { throw fail("texto depois do valor") }
            return node
        }

        // A value inside a flow collection (flow: true) or at the start of a block entry.
        mutating func value(flow: Bool, ends: Set<Character> = [",", "]"]) throws -> Node {
            skipSpaces()
            guard p < s.count else { throw fail("valor incompleto") }
            switch s[p] {
            case "[":
                p += 1
                var items: [Node] = []
                while true {
                    skipSpaces()
                    guard p < s.count else { throw fail("faltou ']'") }
                    if s[p] == "]" { p += 1; break }
                    items.append(try value(flow: true, ends: [",", "]"]))
                    skipSpaces()
                    guard p < s.count else { throw fail("faltou ']'") }
                    if s[p] == "," { p += 1 } else if s[p] != "]" { throw fail("esperava ',' ou ']'") }
                }
                return .seq(items)
            case "{":
                p += 1
                var pairs: [(String, Node)] = []
                while true {
                    skipSpaces()
                    guard p < s.count else { throw fail("faltou '}'") }
                    if s[p] == "}" { p += 1; break }
                    let key: String
                    if s[p] == "'" || s[p] == "\"" { key = try quoted() } else {
                        var k = ""
                        while p < s.count && !(s[p] == ":" && (p + 1 == s.count || " ,}".contains(s[p + 1]))) && s[p] != "," && s[p] != "}" {
                            k.append(s[p]); p += 1
                        }
                        key = k.trimmingCharacters(in: .whitespaces)
                    }
                    skipSpaces()
                    var v = Node.scalar(nil)
                    if p < s.count && s[p] == ":" {
                        p += 1
                        skipSpaces()
                        if p < s.count && s[p] != "," && s[p] != "}" { v = try value(flow: true, ends: [",", "}"]) }
                    }
                    pairs.append((key, v))
                    skipSpaces()
                    guard p < s.count else { throw fail("faltou '}'") }
                    if s[p] == "," { p += 1 } else if s[p] != "}" { throw fail("esperava ',' ou '}'") }
                }
                return .map(pairs)
            case "'", "\"":
                return .scalar(try quoted())
            default:
                // a plain scalar in a flow collection ends at ',', the closing bracket or ': '
                var t = ""
                while p < s.count && !ends.contains(s[p]) && s[p] != "]" && s[p] != "}"
                    && !(s[p] == ":" && p + 1 < s.count && s[p + 1] == " ")
                    && !(s[p] == "#" && p > 0 && s[p - 1] == " ") {
                    t.append(s[p]); p += 1
                }
                return Self.plain(t)
            }
        }

        mutating func quoted() throws -> String {
            let q = s[p]
            p += 1
            var t = ""
            while p < s.count {
                let c = s[p]
                if q == "'" && c == "'" {
                    if p + 1 < s.count && s[p + 1] == "'" { t.append("'"); p += 2; continue }
                    p += 1
                    return t
                }
                if q == "\"" && c == "\"" { p += 1; return t }
                if q == "\"" && c == "\\" && p + 1 < s.count {
                    p += 1
                    switch s[p] {
                    case "n": t.append("\n")
                    case "t": t.append("\t")
                    case "0": t.append("\0")
                    case "u", "U", "x":
                        let n = s[p] == "u" ? 4 : s[p] == "U" ? 8 : 2
                        guard p + n < s.count, let code = UInt32(String(s[(p + 1)...(p + n)]), radix: 16),
                              let u = Unicode.Scalar(code) else { throw fail("escape inválido") }
                        t.append(Character(u))
                        p += n
                    default: t.append(s[p]) // \" \\ \/ and the rest: the character itself
                    }
                    p += 1
                    continue
                }
                t.append(c)
                p += 1
            }
            throw fail("faltou fechar a aspa \(q)")
        }

        static func plain(_ raw: String) -> Node {
            let t = raw.trimmingCharacters(in: .whitespaces)
            return ["", "~", "null", "Null", "NULL"].contains(t) ? .scalar(nil) : .scalar(t)
        }
    }
}
