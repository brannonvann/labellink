import AppKit
import Combine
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

    func focus(_ field: String? = nil) { if let f = field ?? firstField { focusRequest = (focusKey(row, f), UUID()) } }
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
    /// How things were at the last look.
    private var seen: Snapshot
    private var seenContent: Kept.Content?

    func undo() { check(); if let s = undos.popLast() { redos.append(seen); restore(s) } }
    func redo() { check(); if let s = redos.popLast() { undos.append(seen); restore(s) } }
    private func restore(_ s: Snapshot) {
        lastChange = .distantPast
        (design, rows, columns, selected) = (s.design, s.rows, s.columns, nil)
        seen = s
        keep()
    }

    // MARK: Keeping

    let library: Library
    /// The set in the window. It's in the library once there is something in it.
    @Published private(set) var openID = UUID()
    /// Just saved to a file, or just deleted, for a moment on screen.
    @Published var savedFile: String?
    @Published var justDeleted: Kept?
    /// The design a new set started with. A set with only that isn't worth keeping.
    private var freshDesign: LabelSpec? = LabelSpec([.text("{{Text}}")])
    private var watch: AnyCancellable?
    private var libraryWatch: AnyCancellable?
    /// When a version was last put aside, so going back is possible without filling the list.
    private var versionDates: [UUID: Date] = [:]
    private struct Session { var snapshot: Snapshot; var undos: [Snapshot]; var redos: [Snapshot]; var current: UUID?; var content: Kept.Content }
    /// Undo keeps working after a look at other labels.
    private var sessions: [UUID: Session] = [:]
    private static let lastOpenKey = "openLabels"

    init(library: Library? = nil) {
        self.library = library ?? .shared
        seen = Snapshot(design: LabelSpec([.text("{{Text}}")]), rows: [], columns: [])
        seen = snapshot
        seenContent = content
        // After every change, wherever it came from.
        watch = objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.check() }
        libraryWatch = self.library.$problem.removeDuplicates().sink { [weak self] p in if let p { self?.message = p } }
    }

    /// What is worth keeping of the window.
    var content: Kept.Content {
        let used = rows.filter { r in r.values.contains { $0.key != LabelSpec.cableKey && !$0.value.isEmpty && $0.value != defaults[$0.key] } }
        var c = Kept.Content(design: design, rows: (used.isEmpty && fields.isEmpty ? Array(rows.prefix(1)) : used).map { .init(values: $0.values, copies: $0.copies) })
        c.columns = columns.isEmpty ? nil : columns
        c.sample = sample.isEmpty ? nil : sample
        c.defaults = defaults.isEmpty ? nil : defaults
        c.finish = finish.rawValue
        c.density = density == 0 ? nil : density
        return c
    }

    /// Notices changes. Quick typing counts as one step to undo.
    private func check() {
        let now = snapshot
        if now != seen {
            let isTyping = seen.design == now.design && seen.rows.map(\.id) == now.rows.map(\.id)
            if !isTyping || Date().timeIntervalSince(lastChange) > 1 { undos.append(seen); if undos.count > 200 { undos.removeFirst() } }
            lastChange = Date(); redos = []; seen = now
        }
        keep()
    }
    private func keep() {
        let now = content
        guard now != seenContent else { return }
        seenContent = now
        let old = library[openID]
        guard old != nil || (fields.isEmpty || now.isBlank ? design != freshDesign : true) else { return }
        var k = old ?? Kept(id: openID, content: now)
        if let old {
            let isBigLoss = now.rows.count + 1 < old.content.rows.count
            if isBigLoss || Date().timeIntervalSince(versionDates[openID] ?? old.created) > 600 { k.keepVersion(date: old.modified); versionDates[openID] = Date() }
        }
        k.content = now; k.modified = Date()
        library.put(k)
        UserDefaults.standard.set(openID.uuidString, forKey: Self.lastOpenKey)
    }

    /// Puts the set in the window away. It stays in the sidebar, unless there is nothing in it.
    private func leave() {
        check()
        if let k = library[openID], k.content.isBlank, (k.versions ?? []).isEmpty, k.name == nil, design == freshDesign { library.forget(openID); sessions[openID] = nil } else if library[openID] != nil {
            sessions[openID] = Session(snapshot: snapshot, undos: undos, redos: redos, current: current, content: content)
        }
        library.flush()
        (message, picture, savedFile, columns, undos, redos, selected) = (nil, nil, nil, [], [], [], nil)
    }
    private func arrive(_ id: UUID) {
        openID = id
        (seen, seenContent, lastChange) = (snapshot, content, .distantPast)
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastOpenKey)
    }

    /// A new set, with this design. The one in the window stays in the sidebar.
    private func start(_ d: LabelSpec, _ r: [LabelRow] = []) {
        leave()
        design = d; freshDesign = d
        rows = r.isEmpty ? [newRow()] : r
        current = rows[0].id
        arrive(UUID())
        // Labels that came along are kept right away.
        if !r.isEmpty { seenContent = nil; keep() }
    }
    /// A new set. Nothing typed yet means there's no set to leave.
    func startNew(_ s: Starter? = nil) {
        check()
        let s = s ?? Starter.all()[0]
        if library[openID] != nil || !usedRows.isEmpty && !fields.isEmpty { (sample, defaults, density) = ([:], [:], 0); start(s.design) }
        open(s)
        // Choosing a design isn't a change to undo.
        (seen, seenContent, undos, redos) = (snapshot, content, [], [])
        current = rows[0].id
        focus()
    }

    func open(_ k: Kept) {
        guard k.id != openID else { return }
        leave()
        // Whatever is open isn't deleted, even if the row clicked was drawn before the delete.
        if library[k.id]?.deleted != nil { library.update(k.id) { $0.deleted = nil } }
        load(k.content)
        if let s = sessions[k.id], s.content == k.content {
            // Not written to disk in between, so passwords and undo are still here.
            (design, rows, columns, undos, redos, current) = (s.snapshot.design, s.snapshot.rows, s.snapshot.columns, s.undos, s.redos, s.current)
        }
        arrive(k.id)
        focus()
    }
    private func load(_ c: Kept.Content) {
        (design, sample, defaults, columns, selected) = (c.design, c.sample ?? [:], c.defaults ?? [:], c.columns ?? [], nil)
        rows = c.rows.isEmpty ? [newRow()] : c.rows.map { LabelRow(values: $0.values, copies: $0.copies) }
        finish = c.finish.flatMap(Finish.init) ?? .each
        density = c.density ?? 0
        freshDesign = nil
        current = rows[0].id
    }
    /// Back to where the app was closed.
    func openLast() {
        let last = UserDefaults.standard.string(forKey: Self.lastOpenKey).flatMap(UUID.init).flatMap { library[$0] }
        if let k = last.flatMap({ $0.deleted == nil ? $0 : nil }) ?? library.list.max(by: { $0.lastUsed < $1.lastUsed }) { open(k) }
    }
    func flush() { check(); library.flush() }

    func delete(_ k: Kept) {
        if k.id == openID {
            check()
            let next = library.list.first { $0.id != k.id }
            library.update(k.id) { $0.deleted = Date() }
            if let next { open(next) } else { startNew() }
        } else { library.update(k.id) { $0.deleted = Date() } }
        justDeleted = k
        Task { await pause(8); if justDeleted?.id == k.id { justDeleted = nil } }
    }
    func undelete(_ k: Kept) {
        justDeleted = nil
        library.update(k.id) { $0.deleted = nil }
        if let k = library[k.id] { open(k) }
    }
    func duplicate(_ k: Kept) {
        check()
        guard let k = library[k.id] else { return }
        var n = Kept(name: k.name.map { $0 + " 2" }, content: k.content)
        n.isPinned = nil
        library.put(n)
        open(n)
    }
    func deleteOpen() { check(); if let k = library[openID] { delete(k) } }
    func duplicateOpen() { check(); if let k = library[openID] { duplicate(k) } }
    func rename(_ k: Kept, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        library.update(k.id) { $0.name = n.isEmpty || n == $0.content.title ? nil : String(n.prefix(100)) }
    }

    /// Puts the labels back to how they were. Undo works too.
    func goBack(to v: Kept.Version) {
        check()
        library.update(openID) { $0.keepVersion(date: $0.modified) }
        versionDates[openID] = Date()
        let (d, f) = (density, finish)
        load(v.content)
        (density, finish) = (d, f)
        check()
    }
    var versions: [Kept.Version] {
        let now = library[openID]?.content
        return (library[openID]?.versions ?? []).filter { v in now.map { !$0.hasSameLabels(as: v.content) } ?? true }.reversed()
    }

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

    /// Where typing starts: the first words on the tape.
    var firstField: String? {
        design.elements.first { $0.type == .text || $0.type == .stack }.flatMap { LabelSpec([$0]).fields.first } ?? textField
    }

    func newRow() -> LabelRow { LabelRow(values: defaults) }

    // MARK: Opening designs

    /// Keeps what was typed when the new design has a place for it.
    func open(_ s: Starter) {
        check()
        if library[openID] == nil { freshDesign = s.design }
        (design, sample, selected, message, columns) = (s.design, s.sample, nil, nil, [])
        rows = rows.filter { !isEmpty($0) }
        defaults = s.defaults
        for i in rows.indices { rows[i].values.merge(defaults) { old, new in old.isEmpty ? new : old } }
        if rows.isEmpty { rows = [newRow()] }
    }
    func open(template d: LabelSpec) { open(Starter(title: "", design: d, sample: [:])) }

    /// Printed labels are kept as they were, whatever changes later.
    func remember() {
        check()
        var k = library[openID] ?? Kept(id: openID, content: content)
        k.keepVersion(printed: true)
        k.printed = Date()
        library.put(k)
        library.flush()
        UserDefaults.standard.set(openID.uuidString, forKey: Self.lastOpenKey)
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
        // The set before it stays as it is.
        start(design, next.map { var n = LabelRow(values: like.values, copies: like.copies); n.values[f] = $0; return n })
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
    func addPicture(_ u: URL) { var e = Element(type: .image); e.path = ((try? library.store.adopt(u)) ?? u).path; addPart(e) }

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
        let t = (library[openID]?.name ?? content.title).components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? "Labels" : String(t.prefix(40)).trimmingCharacters(in: .whitespaces)) + "." + LabelFile.ext
    }
    private var asFile: Recent { let c = content; return Recent(design: c.design, rows: c.rows) }

    /// To the same file as before, or a place to choose the first time.
    func save() {
        check()
        guard let f = library[openID]?.file, let u = f.url else { return saveAs() }
        do {
            // Changed by someone else since: their labels stay within reach.
            if let d = Kept.File.date(u), abs(d.timeIntervalSince(f.fileDate)) > 1, let theirs = try? LabelFile.read(u) {
                library.update(openID) { k in
                    let mine = k.content
                    k.content = .init(theirs); k.keepVersion(date: d); k.content = mine
                }
            }
            try write(to: u)
        } catch { message = error.localizedDescription }
    }
    func saveAs() {
        check()
        let p = NSSavePanel()
        p.nameFieldStringValue = fileName
        if let t = UTType(filenameExtension: LabelFile.ext) { p.allowedContentTypes = [t] }
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            try write(to: u)
            library.update(openID) { $0.name = u.deletingPathExtension().lastPathComponent }
        } catch { message = error.localizedDescription }
    }
    private func write(to u: URL) throws {
        try LabelFile.data(asFile).write(to: u, options: .atomic)
        var k = library[openID] ?? Kept(id: openID, content: content)
        k.file = Kept.File(u)
        library.put(k)
        savedFile = u.lastPathComponent
        Task { await pause(3); if savedFile == u.lastPathComponent { savedFile = nil } }
    }
    /// A file from anywhere. One that was opened before goes on where it was.
    func open(file u: URL) throws {
        let date = Kept.File.date(u) ?? .distantPast, path = u.standardizedFileURL.path
        if let k = library.all.values.first(where: { $0.file?.url?.standardizedFileURL.path == path }), let f = k.file {
            if abs(date.timeIntervalSince(f.fileDate)) <= 1 { return open(k) }
            let r = try LabelFile.read(u)
            if k.id == openID { check() }
            open(k)
            library.update(k.id) { $0.keepVersion(date: $0.modified) }
            versionDates[k.id] = Date()
            load(.init(r))
            check()
            library.update(k.id) { $0.file = Kept.File(u) }
            return
        }
        let r = try LabelFile.read(u)
        var k = Kept(name: u.deletingPathExtension().lastPathComponent, content: .init(r))
        k.file = Kept.File(u)
        library.put(k)
        open(k)
    }
    /// A copy in a temporary folder, for the share menu.
    func fileToShare() -> URL? {
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("labellink-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent(fileName)
            try LabelFile.data(asFile).write(to: u)
            return u
        } catch { message = error.localizedDescription; return nil }
    }

    /// The next cable is probably like this one.
    func addRow() { var r = newRow(); r.values[LabelSpec.cableKey] = row.values[LabelSpec.cableKey]; rows.append(r); current = r.id }

    /// Dropped or chosen files. A picture could be for the label or a list to read, so that is asked.
    func drop(_ urls: [URL]) -> Bool {
        message = nil
        guard let u = urls.first else { return false }
        let files = urls.filter { $0.pathExtension.lowercased() == LabelFile.ext }
        if !files.isEmpty {
            var problem: String?
            for f in files { do { try open(file: f) } catch { problem = error.localizedDescription } }
            message = problem
            return problem == nil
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
        let old = usedRows, id = openID
        (isThinking, message) = (true, nil)
        Task {
            defer { isThinking = false }
            do {
                let l = try await Assistant.labels(for: request, current: old.compactMap { $0.values[f] })
                guard id == openID else { return } // Looking at other labels by now.
                check()
                if !old.isEmpty { library.update(id) { $0.keepVersion(date: $0.modified) } }
                // Changed labels keep their other values; new ones start fresh.
                rows = l.enumerated().map { i, t in var r = old.count == l.count ? old[i] : newRow(); r.values[f] = t; return r }
                current = rows.first?.id
            } catch { message = error.localizedDescription }
        }
    }

    func readPicture() {
        guard let u = picture else { return }
        picture = nil
        let id = openID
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
                guard id == openID else { return }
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
            let isOther = !t.columns.contains(where: { names[$0.lowercased()] != nil })
            // A table is a set of its own; labels that were here stay in the sidebar.
            if !usedRows.isEmpty { start(design) }
            if isOther { design = LabelSpec([.text("{{\(t.columns[0])}}")]) }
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
