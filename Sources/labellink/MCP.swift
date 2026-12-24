import Foundation
import LabelCore

typealias JSON = [String: Any]

/// Transport-independent MCP server. Speaks both the stateless 2026-07-28 revision and the
/// older `initialize` handshake, since clients are split between them.
struct MCPServer: Sendable {
    static let modern = "2026-07-28"
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let versionKey = "io.modelcontextprotocol/protocolVersion"

    /// Remote callers must not make the Mac print files from its disk.
    var allowLocalFiles = true

    static let instructions = """
    Prints labels on an Epson LabelWorks LW-600P over Bluetooth. Printing uses real tape, so call \
    preview_labels first and look at the picture unless the user has already approved this exact design. \
    Put many labels in one print_labels call: it wastes less tape than separate calls. \
    For numbered or lettered sets use range, for example "Bin 1-20"; the ready-made design "Numbered" adds a matching QR code. \
    For labels under 20 mm use cut "strip". \
    For a set of similar labels, use one design with {{fields}} and rows, whether the list comes from the user, a file or a photo. \
    Keep text short: it fills the height of the tape, so fewer words print larger. \
    The app keeps every set. "Print my drawer labels again" means list_labels, then kept. \
    When the user wants labels to look over or finish themselves, use save_labels. \
    If a print fails after labels were sent, ask the user what came out before printing again.
    """

    struct RPCError: Error { var code: Int; var message: String; var data: JSON? }

    /// Returns nil for notifications.
    func handle(_ message: JSON) -> JSON? {
        guard let id = message["id"], !(id is NSNull) else { return nil }
        do {
            guard let method = message["method"] as? String else { throw RPCError(code: -32600, message: "Missing method") }
            return ["jsonrpc": "2.0", "id": id, "result": try dispatch(method, message["params"] as? JSON ?? [:])]
        } catch let e as RPCError {
            var err: JSON = ["code": e.code, "message": e.message]
            if let d = e.data { err["data"] = d }
            return ["jsonrpc": "2.0", "id": id, "error": err]
        } catch { return ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": error.localizedDescription]] }
    }

    private func dispatch(_ method: String, _ params: JSON) throws -> JSON {
        let info: JSON = ["name": "labellink", "title": "labellink", "version": version]
        let requested = (params["_meta"] as? JSON)?[Self.versionKey] as? String
        if let requested, requested != Self.modern {
            throw RPCError(code: -32022, message: "Unsupported protocol version", data: ["supported": [Self.modern] + Self.legacy, "requested": requested])
        }
        func result(_ r: JSON, cacheable: Bool = false) -> JSON {
            guard requested != nil else { return r }
            var out = r
            out["resultType"] = "complete"
            out["_meta"] = ["io.modelcontextprotocol/serverInfo": info]
            if cacheable { out["ttlMs"] = 3_600_000; out["cacheScope"] = "public" }
            return out
        }
        switch method {
        case "initialize":
            let v = params["protocolVersion"] as? String ?? ""
            return ["protocolVersion": Self.legacy.contains(v) ? v : Self.legacy[0], "capabilities": ["tools": JSON()],
                    "serverInfo": info, "instructions": Self.instructions]
        case "server/discover":
            return result(["supportedVersions": [Self.modern] + Self.legacy, "capabilities": ["tools": JSON()], "instructions": Self.instructions], cacheable: true)
        case "ping": return [:]
        case "tools/list": return result(["tools": Tools.list], cacheable: true)
        case "tools/call":
            guard let name = params["name"] as? String, Tools.names.contains(name) else {
                throw RPCError(code: -32602, message: "Unknown tool: \(params["name"] as? String ?? "")")
            }
            do { return result(try Tools.call(name, params["arguments"] as? JSON ?? [:], allowLocalFiles: allowLocalFiles)) }
            catch { return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true]) }
        default: throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    static func encode(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data("{}".utf8) }

    func runStdio() {
        let lock = NSLock(), group = DispatchGroup()
        while let line = readLine() {
            guard !line.isEmpty else { continue }
            let send: @Sendable (Data) -> Void = { d in lock.withLock { FileHandle.standardOutput.write(d + [0x0A]) } }
            guard let data = line.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is JSON else {
                send(Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])); continue
            }
            // In parallel, so a status or cancel request gets through while a print call is waiting.
            DispatchQueue.global().async(group: group) {
                guard let m = try? JSONSerialization.jsonObject(with: data) as? JSON, let r = handle(m) else { return }
                send(Self.encode(r))
            }
        }
        group.wait()
    }
}

enum Tools {
    static let names = Set(list.compactMap { $0["name"] as? String })

    private static func prop(_ type: String, _ d: String, _ extra: JSON = [:]) -> JSON { extra.merging(["type": type, "description": d]) { a, _ in a } }
    private static func object(_ p: JSON, required: [String] = []) -> JSON {
        var o: JSON = ["type": "object", "properties": p, "additionalProperties": false]
        if !required.isEmpty { o["required"] = required }
        return o
    }

    private static let element: JSON = [
        "type": "object", "required": ["type"], "additionalProperties": false,
        "properties": [
            "type": prop("string", "row and stack hold child elements: side by side, or on top of each other.", ["enum": Element.Kind.allCases.map(\.rawValue)]),
            "text": prop("string", "For text. \\n starts a new line; emoji work."),
            "font": prop("string", "Name of a font installed on the Mac. Default Helvetica Neue."),
            "bold": prop("boolean", "Bold text"), "italic": prop("boolean", "Italic text"), "underline": prop("boolean", "Underlined text"),
            "size_mm": prop("number", "Text line height in mm. Leave out to fill the tape height."),
            "align": prop("string", "Alignment of text lines or stacked children.", ["enum": ["left", "center", "right"]]),
            "inverted": prop("boolean", "White on black, for text and images"),
            "rotate": prop("integer", "Clockwise degrees. 90 or 270 only for text and images.", ["enum": [0, 90, 180, 270]]),
            "data": prop("string", "Content of a qr or barcode."),
            "symbology": prop("string", "Barcode type, default code128.", ["enum": Barcode.Symbology.allCases.map(\.rawValue)]),
            "correction": prop("string", "QR error correction, default M.", ["enum": ["L", "M", "Q", "H"]]),
            "show_text": prop("boolean", "Print the value under a barcode. Default true."),
            "module_dots": prop("integer", "Width of the narrowest bar in dots of 0.14 mm. Default 2.", ["minimum": 1, "maximum": 8]),
            "path": prop("string", "Absolute path of an image file on the Mac."),
            "image_base64": prop("string", "Image data, instead of path."),
            "dither": prop("boolean", "Show greys as dots. Use for photos, not for logos."),
            "mm": prop("number", "Length of a space element."),
            "weight": prop("number", "Share of the height inside a stack. Default 1."),
            "elements": ["type": "array", "items": ["type": "object"], "description": "Children of a row or stack, in this same format."] as JSON,
        ] as JSON,
    ]

    private static let shape = prop("string", "How it goes on. flag: loops round a cable and sticks to itself, content on both halves; works with the plugs on. wrap: flat round a cable, for tight spots. tab: folds over the edge of a page or folder. Leave out for a flat label.", ["enum": LabelSpec.Shape.allCases.map(\.rawValue)])
    private static let cable = prop("number", "Cable thickness in mm, for a flag or wrap. Sets the gap. Phone charger about 4, network cable 6 (default), power cord 8, extension cord 10.", ["minimum": 1, "maximum": 60])

    private static let label: JSON = [
        "type": "object", "required": ["elements"], "additionalProperties": false,
        "properties": [
            "elements": ["type": "array", "minItems": 1, "items": element, "description": "Parts of the label, laid out left to right."] as JSON,
            "length_mm": prop("number", "Exact length; text shrinks to fit. Leave out for as long as needed.", ["minimum": 10, "maximum": 1000]),
            "min_length_mm": prop("number", "Shortest length."),
            "margin_mm": prop("number", "Blank tape at each end. Default 2."),
            "gap_mm": prop("number", "Space between elements. Default 2."),
            "align": prop("string", "Where content sits if there is spare length.", ["enum": ["left", "center", "right"]]),
            "border": prop("string", "Frame around the label.", ["enum": LabelSpec.Border.allCases.map(\.rawValue)]),
            "inverted": prop("boolean", "White on black"),
            "mirror": prop("boolean", "Mirror image, for transfer tape or the inside of a window."),
            "rotate180": prop("boolean", "Upside down"),
            "shape": shape, "cable_mm": cable,
            "flag_wrap_mm": prop("number", "Exact blank between the halves of a flag, instead of cable_mm."),
            "copies": prop("integer", "Copies of this label. Default 1.", ["minimum": 1, "maximum": PrintJob.maxLabels]),
        ] as JSON,
    ]

    private static let request: JSON = [
        "shape": shape, "cable_mm": cable,
        "cut": prop("string", "each: cut after every label (default; shortest label 20 mm). strip: one strip with dashed lines for scissors, for labels under 20 mm. end: one strip, cut once. none: no cut.", ["enum": CutMode.allCases.map(\.rawValue)]),
        "lead": prop("string", "Every new print starts with 9 mm of blank tape. even: part of the first label, same blank at both ends (default). right: only at its right end, least tape. cut: cut off as a loose piece.", ["enum": Lead.allCases.map(\.rawValue)]),
        "texts": ["type": "array", "items": ["type": "string"], "description": "Simplest form: one text label per entry."] as JSON,
        "labels": ["type": "array", "items": label, "description": "Fully designed labels, each different if needed."] as JSON,
        "range": prop("string", "A set in short form: \"Bin 1-20\", \"001-020\", \"A1-C4\", \"Shelf A-F\", \"Mon-Fri\", \"Jan-Dec\". With a template or design, each entry fills all its fields, so a QR code matches its text."),
        "file": prop("string", "Path of an Excel (.xlsx), CSV, text or labellink (.labels) file on the Mac. A list gives one label per line. A table needs a template or design with fields named after its columns."),
        "template": prop("string", "Name of a saved template or ready-made design to fill in. See list_templates."),
        "design": label.merging(["description": "A design whose text or data contains {{field}} placeholders, filled from rows, csv, sequence, range or file."]) { a, _ in a },
        "rows": ["type": "array", "items": ["type": "object", "additionalProperties": ["type": "string"]], "description": "One label per row: field name to value. A blank value drops that part of the label. cable_mm sets the cable thickness of one row."] as JSON,
        "csv": prop("string", "Rows as CSV text with a header line."),
        "sequence": object(["start": prop("string", "First number. Leading zeros set the width, e.g. 001."), "count": prop("integer", "How many"), "step": prop("integer", "Default 1")], required: ["start", "count"])
            .merging(["description": "Numbered labels through the {{n}} field."]) { a, _ in a },
        "kept": prop("string", "Name of labels kept in the app, as list_labels shows it."),
        "copies": prop("integer", "Copies of the whole set. Default 1."),
        "tape_mm": prop("integer", "Tape width to design for. Printing is refused if other tape is loaded. Default: whatever is loaded.", ["enum": Tape.widths]),
    ]

    private static func tool(_ name: String, _ title: String, _ d: String, _ schema: JSON, readOnly: Bool, destructive: Bool = false) -> JSON {
        ["name": name, "title": title, "description": d, "inputSchema": schema,
         "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": destructive, "idempotentHint": readOnly, "openWorldHint": false]]
    }

    static let list: [JSON] = [
        tool("printer_status", "Printer status", "Checks the printer: ready or busy, errors such as an open cover or empty tape, and the width of the loaded tape.", object([:]), readOnly: true),
        tool("preview_labels", "Preview labels", "Shows exactly what would be printed, as a picture, with the length of each label. Uses no tape.", object(request), readOnly: true),
        tool("print_labels", "Print labels", "Prints one or many labels as a single job. Uses tape. Returns when printing finishes, or after wait_seconds with the job still running.",
             object(request.merging([
                "density": prop("integer", "Darkness from -5 to 5. Default 0.", ["minimum": -5, "maximum": 5]),
                "hold": prop("boolean", "Keep the last label inside the printer until the next print pushes it out. Saves about 9 mm of tape per print when more prints will follow soon. It comes out by itself after 10 minutes, or with feed_tape."),
                "wait_seconds": prop("number", "How long to wait for the job. Default 50.", ["minimum": 0, "maximum": 600]),
             ]) { a, _ in a }), readOnly: false),
        tool("print_job", "Print job progress", "Progress of a job from print_labels. Without job_id, lists recent jobs.",
             object(["job_id": prop("integer", "Job number"), "wait_seconds": prop("number", "Wait up to this long for it to finish. Default 0.")]), readOnly: true),
        tool("cancel_print", "Stop a print job", "Stops a job. A label that was already sent still comes out.", object(["job_id": prop("integer", "Job number")], required: ["job_id"]), readOnly: false),
        tool("feed_tape", "Feed tape", "Feeds a short piece of blank tape, and cuts it unless cut is false. If a label is being held in the printer, cuts it and lets it out instead.", object(["cut": prop("boolean", "Default true")]), readOnly: false),
        tool("list_labels", "List kept labels", "The user's own label sets, kept in the app: made in its window, printed, or saved by an AI tool. Newest first. Print one again with kept.",
             object(["search": prop("string", "Only sets with these words.")]), readOnly: true),
        tool("save_labels", "Save labels", "Puts labels in the app's list without printing, so the user can look, change and print them. Never replaces other labels.",
             object(request.filter { !["kept", "tape_mm", "copies", "cut", "lead"].contains($0.key) }.merging(["name": prop("string", "Name for the set. Leave out to name it after its labels.")]) { a, _ in a }), readOnly: false),
        tool("list_templates", "List templates", "Ready-made designs and the user's saved ones, with the fields each one needs.", object([:]), readOnly: true),
        tool("save_template", "Save template", "Saves a design for reuse. Put {{field}} where values change. Replaces a template with the same name.",
             object(["name": prop("string", "Template name"), "design": label], required: ["name", "design"]), readOnly: false, destructive: true),
        tool("delete_template", "Delete template", "Moves a saved template to the Trash.", object(["name": prop("string", "Template name")], required: ["name"]), readOnly: false, destructive: true),
    ]

    private static func decode<T: Decodable>(_ t: T.Type, _ args: JSON) throws -> T { try LabelJSON.decode(t, from: MCPServer.encode(args)) }
    private static func content(_ text: String, png: Data? = nil) -> JSON {
        var c: [JSON] = [["type": "text", "text": text]]
        if let png { c.append(["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]) }
        return ["content": c]
    }

    static func call(_ name: String, _ args: JSON, allowLocalFiles: Bool) throws -> JSON {
        func job() throws -> PrintJob {
            if !allowLocalFiles && args["file"] != nil { throw LabelError("Files on the Mac can't be read over HTTP. Send the content as csv or texts.") }
            let j = try decode(JobRequest.self, args).resolve()
            if !allowLocalFiles && JobRequest.readsFiles(j) { throw LabelError("Image paths aren't allowed over HTTP. Send image_base64 instead.") }
            return j
        }
        let wait = (args["wait_seconds"] as? NSNumber)?.doubleValue
        switch name {
        case "printer_status":
            let r = try ServiceClient.send(ServiceRequest(.status))
            return content(describe(r))
        case "preview_labels":
            let j = try job()
            let (plan, note) = try plan(j)
            var lines = plan.pieces.prefix(100).enumerated().map { i, l in
                "\(i + 1). \(Int(l.lengthMm.rounded())) mm" + l.warnings.map { " Warning: \($0)" }.joined()
            }
            lines.insert("\(try j.expanded().count) label(s) on \(plan.pieces[0].tapeMm) mm tape\(note), using \(Int(plan.tapeUsedMm.rounded())) mm of tape.", at: 0)
            let shown = Array(plan.pieces.prefix(12))
            if plan.pieces.count > shown.count { lines.append("The picture shows the first \(shown.count).") }
            return content(lines.joined(separator: "\n"), png: PreviewSheet.png(shown))
        case "print_labels":
            var r = ServiceRequest(.print); r.job = try job(); r.waitSeconds = wait ?? 50
            r.sets = try decode(JobRequest.self, args).sets()
            let j = try ServiceClient.send(r).job
            if j?.state == .failed { throw LabelError(j?.message ?? "Printing failed.") }
            return content(describe(j!))
        case "print_job":
            var r = ServiceRequest(args["job_id"] == nil ? .jobs : .job)
            r.id = args["job_id"] as? Int; r.waitSeconds = wait
            let reply = try ServiceClient.send(r)
            let jobs = reply.job.map { [$0] } ?? reply.jobs ?? []
            return content(jobs.isEmpty ? "No jobs since the app started." : jobs.map(describe).joined(separator: "\n"))
        case "cancel_print":
            var r = ServiceRequest(.cancel); r.id = args["job_id"] as? Int
            let j = try ServiceClient.send(r).job!
            return content(j.state == .printing ? "Stopping job \(j.id) after the current label." : describe(j))
        case "feed_tape":
            var r = ServiceRequest(.feed); r.cut = args["cut"] as? Bool ?? true
            return content("Done. " + describe(try ServiceClient.send(r)))
        case "list_labels":
            return content(listKept(args["search"] as? String))
        case "save_labels":
            _ = try PrintPlan(job(), tapeMm: 24, continuing: false)
            let sets = try decode(JobRequest.self, args).sets(), library = LabelLibrary()
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let made = try sets.enumerated().map { i, s in
                var c = Kept.Content(s)
                c.design = library.adoptingPictures(c.design)
                let k = Kept(name: name.flatMap { $0.isEmpty ? nil : i == 0 ? String($0.prefix(100)) : "\($0.prefix(96)) \(i + 1)" }, content: c)
                try library.save(k)
                return k
            }
            let hasWiFi = sets.contains(where: \.isWiFi)
            return content("Saved in the labellink app: " + made.map(describe).joined(separator: "; ") + (hasWiFi ? ". The Wi-Fi password isn't stored; the user types it in the app." : ""))
        case "list_templates":
            let store = TemplateStore(), names = store.names()
            let ready = Starter.all().map { s in "\(s.title): fields " + s.design.fields.map { f in s.defaults[f].map { "\(f) (\($0) if left out)" } ?? f }.joined(separator: ", ") }
            return content("Ready-made:\n" + ready.joined(separator: "\n") + "\n\nSaved:\n" + (names.isEmpty ? "none yet" : names.map { n in
                guard let t = try? store.load(n) else { return "\(n): can't be read" }
                return "\(n): " + (t.fields.isEmpty ? "no fields" : "fields " + t.fields.joined(separator: ", "))
            }.joined(separator: "\n")))
        case "save_template":
            guard let d = args["design"] as? JSON, let n = args["name"] as? String else { throw LabelError("name and design are required.") }
            let spec = try decode(LabelSpec.self, d)
            // Renders with the field names as sample values, so a broken design isn't saved.
            let sample = try Renderer.render(spec.filled(with: Dictionary(uniqueKeysWithValues: spec.fields.map { ($0, "1") })), tapeMm: 24)
            _ = sample
            try TemplateStore().save(spec, as: n)
            return content("Saved \"\(n)\". Fields: \(spec.fields.isEmpty ? "none" : spec.fields.joined(separator: ", ")).")
        case "delete_template":
            let n = args["name"] as? String ?? ""
            try TemplateStore().delete(n)
            return content("Moved \"\(n)\" to the Trash.")
        default: throw LabelError("Unknown tool.")
        }
    }

    /// Laid out for the requested tape, else the loaded tape, else 12 mm if the printer can't be asked.
    static func plan(_ job: PrintJob) throws -> (PrintPlan, String) {
        let reply = try? ServiceClient.send(ServiceRequest(job.tapeMm == nil ? .status : .ping))
        let tape = job.tapeMm ?? reply?.status?.tapeMm
        return (try PrintPlan(job, tapeMm: tape ?? 12, continuing: reply?.holding == true && job.cut != .strip),
                tape == nil ? " (assumed: the printer couldn't be asked)" : "")
    }

    static func describe(_ r: ServiceReply) -> String {
        guard let s = r.status else { return "No status." }
        return "\(r.printer ?? "Printer"): \(s.error.map { "error, \($0)" } ?? s.state). Tape: \(s.tapeMm.map { "\($0) mm" } ?? "none recognised")." + (r.holding == true ? " A printed label is waiting inside." : "")
    }
    static func describe(_ k: Kept) -> String {
        let t = k.content.texts, n = max(1, k.content.rows.count)
        return "\(k.title.isEmpty ? "Labels" : k.title) (\(k.shortID)): \(n) label\(n == 1 ? "" : "s")" + (k.name == nil || t.isEmpty ? "" : ", " + t.prefix(6).joined(separator: ", ") + (t.count > 6 ? ", …" : ""))
            + ". " + (k.printed.map { "Printed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never printed") + ", changed \(k.modified.formatted(date: .abbreviated, time: .shortened))"
    }
    static func listKept(_ search: String?) -> String {
        let l = LabelLibrary().load().filter { $0.deleted == nil && (search ?? "").isEmpty || $0.deleted == nil && $0.matches(search ?? "") }.sorted { $0.lastUsed > $1.lastUsed }
        return l.isEmpty ? "No kept labels." : l.prefix(100).map(describe).joined(separator: "\n") + (l.count > 100 ? "\n… and \(l.count - 100) more; use search." : "")
    }
    static func describe(_ j: JobRecord) -> String {
        let what: String
        switch j.state {
        case .queued: what = "waiting"
        case .printing: what = "printing, \(j.sent) of \(j.total) sent"
        case .done: what = "printed \(j.total) label(s)" + (j.tapeMm.map { " on \($0) mm tape" } ?? "") + (j.message.map { ". \($0)" } ?? "")
        case .failed: what = "failed. \(j.message ?? "")"
        case .cancelled: what = "stopped after \(j.sent) of \(j.total)"
        }
        return "Job \(j.id): \(what)"
    }
}
