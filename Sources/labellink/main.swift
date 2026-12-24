import Foundation
import LabelCore

let version = "0.2.0"

func fail(_ m: String) -> Never { FileHandle.standardError.write(Data("labellink: \(m)\n".utf8)); exit(1) }

let usage = """
labellink \(version) - print labels on an Epson LW-600P over Bluetooth or USB

  labellink status                       printer state and loaded tape
  labellink print TEXT...                one label per TEXT ("A\\nB" makes two lines)
  labellink print --template NAME        fill a saved template (with --csv, --set or --sequence)
  labellink print --file job.json        full control; "-" reads standard input
  labellink preview ... -o out.png       same options as print, but makes a picture
  labellink feed [--no-cut]              feed blank tape, or push out a held label
  labellink jobs | cancel ID             recent jobs, or stop one
  labellink labels [WORDS]               the sets kept in the app; print one with --kept NAME
  labellink templates                    list saved templates
  labellink template save NAME FILE.json | show NAME | delete NAME
  labellink probe [NAME]                 describe a printer, to add a new model; prints nothing
  labellink use NAME | default           try a model labellink doesn't know yet
  labellink app                          open the window
  labellink mcp                          MCP server on standard input and output
  labellink mcp --http [--port 8765] [--allow-origin URL]

Options for print and preview
  --qr DATA            add a QR code in front of the text
  --barcode DATA       add a Code 128 barcode (--type ean13, code39, ... for others)
  --image FILE         add a picture (--dither for photos)
  --font NAME  --bold  --italic  --size MM  --align left|center|right
  --border line|thick|rounded|double   --inverted   --mirror
  --length MM  --margin MM  --flag MM (cable flag with an exact gap)
  --cable MM           cable flag for a cable this thick: text on both halves, gap to fit
  --shape flag|wrap|tab  round a cable, flat round a cable, or over the edge of a page
  --csv FILE           one label per row; {{column}} in TEXT is filled in
  --set name=value     value for a {{name}} field (repeatable)
  --range "A1-C4"      a set: "Bin 1-20", "Shelf A-F", "Mon-Fri"
  --kept NAME          labels kept in the app
  --import FILE        Excel, CSV, text or .labels file; a list gives one label per line
  --sequence 001:10    ten labels, {{n}} = 001 to 010
  --hold               keep the last label in the printer until the next print, to save tape
  --lead even|right|cut  the 9 mm of blank before a new print: even ends (default),
                       right end only (least tape), or cut off as a loose piece
  --copies N  --cut each|end|strip|none  --density -5..5  --tape MM
"""

struct Arguments {
    var words: [String] = [], options: [String: [String]] = [:]
    static let flags: Set<String> = ["bold", "italic", "inverted", "mirror", "dither", "no-cut", "http", "help", "json", "hold"]
    static let valued: Set<String> = ["qr", "barcode", "type", "image", "font", "size", "align", "border", "length", "margin", "flag", "cable", "shape", "csv", "set", "range", "import", "kept",
                                      "sequence", "copies", "cut", "density", "tape", "template", "file", "lead", "o", "port", "allow-origin"]
    init(_ a: [String]) throws {
        var i = 0, plain = false
        while i < a.count {
            let x = a[i]; i += 1
            if plain || !x.hasPrefix("-") || x == "-" { words.append(x); continue }
            if x == "--" { plain = true; continue }
            let name = String(x.drop { $0 == "-" })
            if Self.flags.contains(name) { options[name, default: []].append("") } else if Self.valued.contains(name) {
                guard i < a.count else { throw LabelError("\(x) needs a value.") }
                options[name, default: []].append(a[i]); i += 1
            } else { throw LabelError("Unknown option \(x). Run labellink help.") }
        }
    }
    func has(_ n: String) -> Bool { options[n] != nil }
    func string(_ n: String) -> String? { options[n]?.last }
    func double(_ n: String) throws -> Double? { try string(n).map { guard let v = Double($0) else { throw LabelError("--\(n) needs a number.") }; return v } }
    func int(_ n: String) throws -> Int? { try string(n).map { guard let v = Int($0) else { throw LabelError("--\(n) needs a whole number.") }; return v } }
    func choice<T: RawRepresentable & CaseIterable>(_ n: String, _: T.Type) throws -> T? where T.RawValue == String {
        try string(n).map { guard let v = T(rawValue: $0) else { throw LabelError("--\(n) must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", ")).") }; return v }
    }
}

func readFile(_ path: String) throws -> Data {
    if path == "-" { return FileHandle.standardInput.readDataToEndOfFile() }
    guard let d = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else { throw LabelError("Can't read \(path).") }
    return d
}

func jobFromArguments(_ a: Arguments) throws -> PrintJob {
    var r: JobRequest
    if let f = a.string("file") { r = try LabelJSON.decode(JobRequest.self, from: readFile(f)) } else {
        r = JobRequest()
        if let t = a.string("template") { r.template = t } else {
            let texts = a.words.map { $0.replacingOccurrences(of: "\\n", with: "\n") }
            func design(_ text: String?) throws -> LabelSpec {
                var parts: [Element] = []
                if let p = a.string("image") {
                    var e = Element(type: .image); e.dither = a.has("dither")
                    e.path = p.hasPrefix("/") || p.hasPrefix("~") ? p : FileManager.default.currentDirectoryPath + "/" + p
                    parts.append(e)
                }
                if let q = a.string("qr") { parts.append(.qr(q)) }
                if let text {
                    var e = Element.text(text)
                    e.font = a.string("font"); e.sizeMm = try a.double("size"); e.align = try a.choice("align", Element.Align.self)
                    if a.has("bold") { e.bold = true }; if a.has("italic") { e.italic = true }
                    parts.append(e)
                }
                if let b = a.string("barcode") { parts.append(.barcode(b, try a.choice("type", Barcode.Symbology.self) ?? .code128)) }
                guard !parts.isEmpty else { throw LabelError("There is nothing to print. Run labellink help.") }
                var s = LabelSpec(parts)
                s.border = try a.choice("border", LabelSpec.Border.self); s.lengthMm = try a.double("length"); s.marginMm = try a.double("margin")
                s.flagWrapMm = try a.double("flag")
                if a.has("inverted") { s.inverted = true }; if a.has("mirror") { s.mirror = true }
                return s
            }
            // A set, a file or kept labels need no text.
            let isGiven = texts.isEmpty && ["range", "import", "kept"].contains(where: a.has) && !["qr", "barcode", "image"].contains(where: a.has)
            let specs = isGiven ? [] : texts.isEmpty ? [try design(nil)] : try texts.map(design)
            if isGiven {} else if a.has("csv") || a.has("set") || a.has("sequence") {
                guard specs.count == 1 else { throw LabelError("Give a single TEXT when filling in fields.") }
                r.design = specs[0]
            } else { r.labels = specs }
        }
        if let c = a.string("csv") { r.csv = String(decoding: try readFile(c), as: UTF8.self) }
        if let sets = a.options["set"] {
            r.rows = [try Dictionary(sets.map { s in
                guard let i = s.firstIndex(of: "=") else { throw LabelError("--set needs name=value.") }
                return (String(s[..<i]), String(s[s.index(after: i)...]))
            }, uniquingKeysWith: { _, b in b })]
        }
        r.range = a.string("range")
        r.kept = a.string("kept")
        r.file = a.string("import")
        if let s = a.string("sequence") {
            let p = s.split(separator: ":")
            guard p.count == 2, let n = Int(p[1]) else { throw LabelError("--sequence looks like 001:10.") }
            r.sequence = .init(start: String(p[0]), count: n)
        }
    }
    if a.has("hold") { r.hold = true }; if let v = try a.choice("lead", Lead.self) { r.lead = v }
    r.cableMm = try a.double("cable"); r.shape = try a.choice("shape", LabelSpec.Shape.self)
    if let v = try a.int("copies") { r.copies = v }
    if let v = try a.choice("cut", CutMode.self) { r.cut = v }
    if let v = try a.int("density") { r.density = v }
    if let v = try a.int("tape") { r.tapeMm = v }
    return try r.resolve()
}

func run() throws {
    let all = Array(CommandLine.arguments.dropFirst())
    guard let command = all.first, !["help", "-h", "--help"].contains(command) else { print(usage); return }
    if command == "version" || command == "--version" { print(version); return }
    let a = try Arguments(Array(all.dropFirst()))
    if a.has("help") { print(usage); return }
    switch command {
    case "status": print(Tools.describe(try ServiceClient.send(ServiceRequest(.status))))
    case "print":
        var r = ServiceRequest(.print); r.job = try jobFromArguments(a); r.waitSeconds = 3600
        let j = try ServiceClient.send(r).job!
        if j.state == .failed { throw LabelError(j.message ?? "Printing failed.") }
        print(Tools.describe(j))
    case "preview":
        let job = try jobFromArguments(a), (plan, note) = try Tools.plan(job)
        let out = a.string("o") ?? "labels.png"
        guard let png = PreviewSheet.png(plan.pieces) else { throw LabelError("Nothing to preview.") }
        try png.write(to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath))
        print("\(try job.expanded().count) label(s) on \(plan.pieces[0].tapeMm) mm tape\(note), \(Int(plan.tapeUsedMm.rounded())) mm of tape in all, saved to \(out)")
        for (i, l) in plan.pieces.enumerated() { print("  \(i + 1). \(Int(l.lengthMm.rounded())) mm\(l.warnings.map { "  Warning: \($0)" }.joined())") }
    case "feed":
        var r = ServiceRequest(.feed); r.cut = !a.has("no-cut")
        print(Tools.describe(try ServiceClient.send(r)))
    case "probe":
        var r = ServiceRequest(.probe); r.name = a.words.first
        print(try ServiceClient.send(r).text ?? "")
    case "use":
        guard let n = a.words.first else { throw LabelError("Give part of the printer's Bluetooth name, or \"default\".") }
        var r = ServiceRequest(.use); r.name = n == "default" ? nil : n
        print(try ServiceClient.send(r).text ?? "")
    case "jobs":
        let j = try ServiceClient.send(ServiceRequest(.jobs)).jobs ?? []
        print(j.isEmpty ? "No jobs since the app started." : j.map(Tools.describe).joined(separator: "\n"))
    case "cancel":
        var r = ServiceRequest(.cancel); r.id = a.words.first.flatMap(Int.init)
        print(Tools.describe(try ServiceClient.send(r).job!))
    case "labels": print(Tools.listKept(a.words.joined(separator: " ")))
    case "templates":
        let s = TemplateStore()
        for n in s.names() { print(n + ((try? s.load(n)).map { $0.fields.isEmpty ? "" : "  (\($0.fields.joined(separator: ", ")))" } ?? "  (can't be read)")) }
    case "template":
        let s = TemplateStore()
        switch (a.words.first, a.words.count) {
        case ("save", 3): try s.save(LabelJSON.decode(LabelSpec.self, from: readFile(a.words[2])), as: a.words[1]); print("Saved \(a.words[1]).")
        case ("show", 2): print(String(decoding: try LabelJSON.encoder(pretty: true).encode(s.load(a.words[1])), as: UTF8.self))
        case ("delete", 2): try s.delete(a.words[1]); print("Moved \(a.words[1]) to the Trash.")
        default: throw LabelError("Use: template save NAME FILE.json, template show NAME, or template delete NAME.")
        }
    case "app": _ = try ServiceClient.send(ServiceRequest(.show))
    case "mcp":
        guard a.has("http") else { MCPServer().runStdio(); return }
        guard let port = UInt16(exactly: try a.int("port") ?? 8765), port > 0 else { throw LabelError("--port must be between 1 and 65535.") }
        let token = try HTTPServer.savedToken()
        print("MCP server: http://127.0.0.1:\(port)/mcp\nToken file: \(AppPaths.support.appendingPathComponent("http-token").path)\nSend it as \"Authorization: Bearer TOKEN\", or use http://127.0.0.1:\(port)/mcp/TOKEN")
        fflush(stdout)
        try HTTPServer(port: port, token: token, origins: a.options["allow-origin"] ?? []).run()
    default: throw LabelError("Unknown command \"\(command)\". Run labellink help.")
    }
}

signal(SIGPIPE, SIG_IGN)
do { try run() } catch { fail(error.localizedDescription) }
