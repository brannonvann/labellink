import AppKit
import LabelCore
import SwiftUI
import UniformTypeIdentifiers

struct LabelRow: Identifiable, Equatable {
    let id = UUID()
    var values: [String: String] = [:]
    var copies = 1
}

/// One design, many rows: each {{field}} in the design is a column in the list.
@MainActor final class Document: ObservableObject {
    /// What happens to the tape after printing.
    enum Finish: String, CaseIterable { case each, strip, hold }

    @Published var design = LabelSpec([.text("{{Text}}")])
    @Published var rows = [LabelRow()]
    @Published var finish: Finish = .each
    @Published var lead = Lead(rawValue: UserDefaults.standard.string(forKey: "lead") ?? "") ?? .even {
        didSet { UserDefaults.standard.set(lead.rawValue, forKey: "lead") }
    }
    @Published var density = 0
    @Published var message: String?
    /// The part being worked on, by its place in the design.
    @Published var selected: Int?
    /// Shown on a label until something is typed.
    @Published var sample: [String: String] = [:]
    /// Filled in on new labels, such as today's date.
    @Published var defaults: [String: String] = [:]
    @Published var recents = RecentStore().load()
    /// The label on the big tape.
    @Published var current: UUID?
    /// Columns of an imported table, to put on the label.
    @Published var columns: [String] = []
    /// A dropped picture waiting for a choice: put it on the label, or read its text.
    @Published var picture: URL?
    /// Where typing should go next, as a row and field.
    @Published private(set) var focusRequest: (key: String, id: UUID)?
    /// Waiting for Apple Intelligence.
    @Published var isThinking = false

    /// Cables to choose by picture, with their thickness in mm.
    static let cables: [(name: String, mm: Double)] = [("Charger", 4), ("Network", 6), ("Power", 8), ("Extension", 10)]
    /// How thick this row's cable is.
    func cable(_ r: LabelRow) -> Double {
        r.values[LabelSpec.cableKey].flatMap(Double.init) ?? design.cableMm ?? design.flagWrapMm.map { max(1, ($0 - 3) / .pi) } ?? LabelSpec.defaultCableMm
    }
    func setCable(_ mm: Double) {
        if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i].values[LabelSpec.cableKey] = mm.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) }
    }
    private var ownSize: Set<String> { design.mount?.isForCables == true ? [LabelSpec.cableKey] : [] }
    private func sized(_ values: [String: String], _ r: LabelRow) -> [String: String] {
        values.merging(r.values.filter { ownSize.contains($0.key) }) { a, _ in a }
    }

    var row: LabelRow { rows.first { $0.id == current } ?? rows[0] }

    /// What the text parts typed in this row add up to, for suggestions.
    func text(_ r: LabelRow) -> String { fields.compactMap { r.values[$0] }.joined(separator: " ") }

    // MARK: Focus

    func focus(_ field: String? = nil) { if let f = field ?? textField { focusRequest = (focusKey(row, f), UUID()) } }
    /// Typing in a field marks its part on the tape.
    func didFocus(_ key: String) {
        guard let name = fields.first(where: { key.hasSuffix("/" + $0) }) else { return }
        if let i = selected, design.elements.indices.contains(i), LabelSpec([design.elements[i]]).fields.contains(name) { return }
        selected = design.elements.firstIndex { $0.field == name && isTypedOnTape($0) } ?? design.elements.firstIndex { LabelSpec([$0]).fields.contains(name) }
    }
    /// Tab goes to the next label, and past the last one starts a new one.
    func step(_ by: Int) {
        guard let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
        if rows.indices.contains(i + by) { current = rows[i + by].id } else if by > 0, !isEmpty(row), !fields.isEmpty { addRow() }
    }

    // MARK: Undo

    struct Snapshot: Equatable { var design: LabelSpec; var rows: [LabelRow]; var columns: [String] }
    var snapshot: Snapshot { Snapshot(design: design, rows: rows, columns: columns) }
    @Published private(set) var undos: [Snapshot] = []
    @Published private(set) var redos: [Snapshot] = []
    private var lastChange = Date.distantPast
    private var restored: Snapshot?
    private var draftSave: Task<Void, Never>?
    private static let drafts = RecentStore(url: AppPaths.support.appendingPathComponent("draft.json"))

    /// Called after every change. Quick typing counts as one step.
    func changed(from old: Snapshot) {
        saveDraft()
        if restored == snapshot { restored = nil; return }
        restored = nil
        let isTyping = old.design == design && old.rows.map(\.id) == rows.map(\.id)
        if !isTyping || Date().timeIntervalSince(lastChange) > 1 { undos.append(old); if undos.count > 200 { undos.removeFirst() } }
        lastChange = Date(); redos = []
    }
    func undo() { if let s = undos.popLast() { redos.append(snapshot); restore(s) } }
    func redo() { if let s = redos.popLast() { undos.append(snapshot); restore(s) } }
    private func restore(_ s: Snapshot) {
        restored = s; lastChange = .distantPast
        (design, rows, columns, selected) = (s.design, s.rows, s.columns, nil)
    }

    var asRecent: Recent {
        let names = Set(fields).union(ownSize)
        return Recent(design: design, rows: usedRows.map { .init(values: $0.values.filter { names.contains($0.key) }, copies: $0.copies) })
    }
    private func saveDraft() {
        draftSave?.cancel()
        draftSave = Task { await pause(0.7); if !Task.isCancelled { try? Self.drafts.saveDraft(asRecent) } }
    }
    /// Back to where the app was closed.
    func loadDraft() { if let d = Self.drafts.load().first { open(d) } }

    var fields: [String] { design.fields }

    /// The print settings without labels.
    var settings: PrintJob {
        var job = PrintJob(labels: [], cut: finish == .strip ? .strip : .each, density: density)
        job.lead = lead
        job.hold = finish == .hold
        return job
    }

    /// Nothing typed yet; a value that was filled in doesn't count.
    func isEmpty(_ row: LabelRow) -> Bool {
        !fields.isEmpty && fields.allSatisfy { f in let v = row.values[f] ?? ""; return v.isEmpty || v == defaults[f] }
    }
    /// Where plain text goes.
    var textField: String? { fields.first { $0 == "Text" } ?? design.elements.first { isTypedOnTape($0) }?.field ?? fields.first }

    func newRow() -> LabelRow { LabelRow(values: defaults) }

    // MARK: Opening designs

    /// Keeps what was typed when the new design has a place for it.
    func open(_ s: Starter) {
        (design, sample, selected, message, columns) = (s.design, s.sample, nil, nil, [])
        rows = rows.filter { !isEmpty($0) }
        defaults = s.defaults
        for i in rows.indices { rows[i].values.merge(defaults) { old, new in old.isEmpty ? new : old } }
        if rows.isEmpty { rows = [newRow()] }
    }
    func open(_ r: Recent) {
        (design, sample, defaults, selected, message, columns) = (r.design, [:], [:], nil, nil, [])
        rows = r.rows.isEmpty ? [LabelRow()] : r.rows.map { LabelRow(values: $0.values, copies: $0.copies) }
    }
    func open(template d: LabelSpec) { open(Starter(title: "", design: d, sample: [:])) }

    func remember() {
        try? RecentStore().add(asRecent)
        recents = RecentStore().load()
    }

    // MARK: Suggestions

    /// "Bin 1-20" typed in one row.
    func range(_ row: LabelRow) -> (field: String, labels: [String])? {
        for f in fields { if let r = Batch.range(in: row.values[f] ?? "") { return (f, r) } }
        return nil
    }
    func expand(_ row: LabelRow) {
        guard let i = rows.firstIndex(where: { $0.id == row.id }), let r = range(row) else { return }
        rows.replaceSubrange(i...i, with: r.labels.map { var n = LabelRow(values: row.values, copies: row.copies); n.values[r.field] = $0; return n })
        current = rows[i].id
    }
    /// The set that follows this one: 116 to 121 after 110 to 115.
    var nextSet: [String]? {
        // Only where the number is all that differs.
        guard let f = textField, Set(usedRows.map { r in fields.filter { $0 != f }.map { r.values[$0] ?? "" } }).count == 1 else { return nil }
        return Batch.next(after: usedRows.map { $0.values[f] ?? "" })
    }
    func openNextSet() {
        guard let next = nextSet, let f = textField, let like = usedRows.last else { return }
        rows = next.map { var n = LabelRow(values: like.values, copies: like.copies); n.values[f] = $0; return n }
        current = rows[0].id
    }
    /// A symbol for this row's text, unless the label has one.
    func symbol(_ row: LabelRow) -> String? {
        guard !design.elements.contains(where: { $0.field == nil && Symbols.all.contains($0.text ?? "") }) else { return nil }
        return Symbols.suggestion(for: text(row))
    }

    /// A text part holding a link in this row.
    func link(_ row: LabelRow) -> Int? {
        design.elements.firstIndex { e in
            guard e.type == .text, let f = e.field, let v = row.values[f] else { return false }
            return v.wholeMatch(of: #/(?:https?://|www\.)\S+/#) != nil
        }
    }
    func makeQR(_ i: Int) {
        guard let old = design.elements[i].field else { return }
        design.elements[i] = .qr("{{\(old)}}")
    }

    // MARK: Parts

    /// The parts that show on this row's label; a part whose value is blank is left out.
    func visibleParts(_ row: LabelRow) -> [Int] {
        guard let values = try? shownValues(row) else { return [] }
        return design.elements.indices.filter { (try? LabelSpec([design.elements[$0]]).filled(with: values)) != nil }
    }
    func removePart(_ i: Int) {
        guard design.elements.count > 1, design.elements.indices.contains(i) else { return }
        design.elements.remove(at: i); selected = nil
    }
    func movePart(_ from: Int, to: Int) {
        guard from != to, design.elements.indices.contains(from), design.elements.indices.contains(to) else { return }
        var parts = design.elements
        let moved = parts.remove(at: from)
        parts.insert(moved, at: to)
        design.elements = parts
        selected = to
    }
    func addPart(_ e: Element) { design.elements.append(e); selected = design.elements.count - 1 }
    func addPicture(_ u: URL) { var e = Element(type: .image); e.path = u.path; addPart(e) }

    func addColumn(_ name: String) {
        var e = Element(type: .text); e.text = "{{\(name)}}"; addPart(e)
    }

    // MARK: Import

    func remove(_ r: LabelRow) {
        guard let i = rows.firstIndex(where: { $0.id == r.id }) else { return }
        rows.remove(at: i)
        if rows.isEmpty { rows = [newRow()] }
        if current == r.id { current = rows[min(i, rows.count - 1)].id }
    }
    // MARK: Files

    private var fileName: String {
        let t = text(usedRows.first ?? row).components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? "Labels" : String(t.prefix(40))) + "." + LabelFile.ext
    }
    func save() {
        let p = NSSavePanel(); p.nameFieldStringValue = fileName
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try LabelFile.data(asRecent).write(to: u) } catch { message = error.localizedDescription }
    }
    /// A copy in a temporary folder, for the share menu.
    func fileToShare() -> URL? {
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("labellink-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent(fileName)
            try LabelFile.data(asRecent).write(to: u)
            return u
        } catch { message = error.localizedDescription; return nil }
    }

    /// The next cable is probably like this one.
    func addRow() { var r = newRow(); r.values[LabelSpec.cableKey] = row.values[LabelSpec.cableKey]; rows.append(r); current = r.id }

    /// Dropped or chosen files. A picture could be for the label or a list to read, so that is asked.
    func drop(_ urls: [URL]) -> Bool {
        message = nil
        guard let u = urls.first else { return false }
        if u.pathExtension.lowercased() == LabelFile.ext {
            do { open(try LabelFile.read(u)); current = rows.first?.id; return true } catch { message = error.localizedDescription; return false }
        }
        if let t = UTType(filenameExtension: u.pathExtension), t.conforms(to: .image) { picture = u; return true }
        do { fill(try Imported(file: u)); return true } catch { message = error.localizedDescription; return false }
    }
    func paste() {
        message = nil
        guard let s = NSPasteboard.general.string(forType: .string) else { message = "The clipboard has no text."; return }
        addPasted(s)
    }
    func addPasted(_ text: String) { do { fill(try Imported(text: text)) } catch { message = error.localizedDescription } }

    /// New labels from a request, or the ones here changed. Undo brings the old ones back.
    func ask(_ request: String) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isThinking else { return }
        guard let f = textField else { message = "Every part is the same on all labels."; return }
        let old = usedRows
        (isThinking, message) = (true, nil)
        Task {
            defer { isThinking = false }
            do {
                let l = try await Assistant.labels(for: request, current: old.compactMap { $0.values[f] })
                // Changed labels keep their other values; new ones start fresh.
                rows = l.enumerated().map { i, t in var r = old.count == l.count ? old[i] : newRow(); r.values[f] = t; return r }
                current = rows.first?.id
            } catch { message = error.localizedDescription }
        }
    }

    func readPicture() {
        guard let u = picture else { return }
        picture = nil
        Task {
            let result = await Task.detached { () -> Result<[String], Error> in
                Result {
                    guard let i = NSImage(contentsOf: u)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw LabelError("The picture can't be opened.") }
                    return try TextReader.lines(in: i)
                }
            }.value
            switch result {
            case .success(let l) where !l.isEmpty:
                isThinking = true
                let tidied = await Assistant.tidy(l)
                isThinking = false
                fill(.list(tidied))
            case .success: message = "No text found in the picture."
            case .failure(let e): message = e.localizedDescription
            }
        }
    }

    func fill(_ data: Imported) {
        let first: Int
        switch data {
        case .list(let l):
            guard let f = textField else { message = "Every part is the same on all labels."; return }
            let keep = usedRows
            first = keep.count
            rows = Array((keep + l.map { var r = newRow(); r.values[f] = $0; return r }).prefix(PrintJob.maxLabels))
        case .table(let t):
            // Columns with the names of this design's fields go straight in. Otherwise start with the first column.
            let names = Dictionary(fields.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            if !t.columns.contains(where: { names[$0.lowercased()] != nil }) { design = LabelSpec([.text("{{\(t.columns[0])}}")]) }
            columns = t.columns.filter { !["copies", LabelSpec.cableKey].contains($0.lowercased()) }.map { names[$0.lowercased()] ?? $0 }
            first = 0
            rows = t.rows.prefix(PrintJob.maxLabels).map { r in
                var n = newRow()
                for (k, v) in r { if k.lowercased() == "copies" { n.copies = min(max(Int(v) ?? 1, 1), PrintJob.maxLabels) } else { n.values[names[k.lowercased()] ?? k] = v } }
                return n
            }
            if t.rows.count > PrintJob.maxLabels { message = "Showing the first \(PrintJob.maxLabels) of \(t.rows.count)." }
        }
        selected = nil
        current = rows.indices.contains(first) ? rows[first].id : rows.first?.id
    }


    /// An empty row gets sample text, to show where the typing goes.
    func shown(_ row: LabelRow) throws -> LabelSpec {
        var l = try design.filled(with: sized(shownValues(row), row))
        l.copies = nil
        return l
    }
    private func shownValues(_ row: LabelRow) throws -> [String: String] {
        let empty = isEmpty(row)
        return Dictionary(fields.map { f in
            let v = row.values[f] ?? ""
            return (f, empty && v.isEmpty ? sample[f] ?? "Abc" : v)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Adds a part whose content is typed per label.
    func add(_ kind: Element.Kind) {
        var name = kind.title, n = 2
        while fields.contains(name) { name = "\(kind.title) \(n)"; n += 1 }
        var e = Element(type: kind)
        e.content = "{{\(name)}}"
        addPart(e)
    }

    /// Switches a part between its own column in the list and one value shared by every label.
    func setShared(_ i: Int, _ shared: Bool) {
        if shared, let f = design.elements[i].field {
            design.elements[i].content = rows.lazy.compactMap { $0.values[f] }.first { !$0.isEmpty } ?? ""
        } else if !shared {
            let old = design.elements[i].content ?? "", kind = design.elements[i].type
            var name = kind.title, n = 2
            while fields.contains(name) { name = "\(kind.title) \(n)"; n += 1 }
            design.elements[i].content = "{{\(name)}}"
            for r in rows.indices { rows[r].values[name] = old }
        }
    }

    func label(_ row: LabelRow) throws -> LabelSpec {
        var l = try design.filled(with: sized(Dictionary(fields.map { ($0, row.values[$0] ?? "") }, uniquingKeysWith: { a, _ in a }), row))
        l.copies = row.copies
        return l
    }

    var usedRows: [LabelRow] {
        fields.isEmpty ? Array(rows.prefix(1)) : rows.filter { !isEmpty($0) }
    }

    func job() throws -> PrintJob {
        let used = usedRows
        guard !used.isEmpty else { throw LabelError("Type at least one label first.") }
        var job = settings
        job.labels = try used.map(label)
        return job
    }
}

extension Element.Kind {
    var title: String {
        switch self {
        case .qr: "QR code"
        case .image: "Picture"
        case .stack: "Two lines"
        default: rawValue.capitalized
        }
    }
    var symbol: String {
        switch self {
        case .text: "textformat"
        case .qr: "qrcode"
        case .barcode: "barcode"
        case .image: "photo"
        case .line: "line.diagonal"
        case .stack: "text.alignleft"
        default: "square.grid.2x2"
        }
    }
}

extension Element {
    /// The text or code a person types, if this part has one.
    var content: String? {
        get { type == .text ? text : data }
        set { if type == .text { text = newValue } else { data = newValue } }
    }
    /// Its column, when the content is exactly one {{field}}.
    var field: String? {
        guard let c = content, c.hasPrefix("{{"), c.hasSuffix("}}") else { return nil }
        let n = c.dropFirst(2).dropLast(2)
        return n.isEmpty || n.contains(where: { "{}".contains($0) }) ? nil : n.trimmingCharacters(in: .whitespaces)
    }
}
