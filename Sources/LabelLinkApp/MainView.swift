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

    var fields: [String] { design.fields }

    /// The print settings without labels.
    var settings: PrintJob {
        var job = PrintJob(labels: [], cut: finish == .strip ? .strip : .each, density: density)
        job.lead = lead
        job.hold = finish == .hold
        return job
    }

    func isEmpty(_ row: LabelRow) -> Bool { !fields.isEmpty && fields.allSatisfy { (row.values[$0] ?? "").isEmpty } }

    /// An empty row gets sample text, to show where the typing goes.
    func shown(_ row: LabelRow) throws -> LabelSpec {
        guard isEmpty(row) else { return try label(row) }
        var sample = row
        for f in fields { sample.values[f] = "Abc" }
        return try label(sample)
    }

    /// Adds a part whose content is typed per label.
    func add(_ kind: Element.Kind) {
        var name = kind.title, n = 2
        while fields.contains(name) { name = "\(kind.title) \(n)"; n += 1 }
        var e = Element(type: kind)
        e.content = "{{\(name)}}"
        design.elements.append(e)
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
        var l = try design.filled(with: Dictionary(fields.map { ($0, row.values[$0] ?? "") }, uniquingKeysWith: { a, _ in a }))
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

    /// Each line becomes a label. A header row naming this design's fields makes it a table instead.
    func addPasted(_ text: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n").map(String.init)
        guard let first = lines.first else { return }
        let names = Set(fields.map { $0.lowercased() })
        let isTable = first.contains { "\t,;".contains($0) } || lines.count > 1 && names.contains(first.trimmingCharacters(in: .whitespaces).lowercased())
        if isTable, let table = try? CSV.parse(text), table[0].keys.contains(where: { names.contains($0.lowercased()) }) { return add(table: table) }
        guard let f = fields.first else { message = "Every part is the same on all labels."; return }
        rows = usedRows + lines.map { line in
            let cells = line.components(separatedBy: "\t")
            return LabelRow(values: Dictionary(zip(fields, cells), uniquingKeysWith: { a, _ in a }).merging([f: cells[0]]) { a, _ in a })
        }
    }

    func add(table: [[String: String]]) {
        let keep = fields.isEmpty ? [] : usedRows
        rows = keep + table.map { t in
            let low = Dictionary(t.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            return LabelRow(values: Dictionary(uniqueKeysWithValues: fields.map { ($0, low[$0.lowercased()] ?? "") }),
                            copies: low["copies"].flatMap(Int.init).map { min(max($0, 1), 200) } ?? 1)
        }
    }

    func importCSV() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let table = try CSV.parse(String(contentsOf: u, encoding: .utf8))
            let columns = Set(table[0].keys.map { $0.lowercased() })
            guard fields.contains(where: { columns.contains($0.lowercased()) }) else {
                throw LabelError("No column matches this design. It uses: \(fields.joined(separator: ", ")). The file has: \(table[0].keys.sorted().joined(separator: ", ")).")
            }
            add(table: table)
        } catch { message = error.localizedDescription }
    }
}

extension Element.Kind {
    var title: String {
        switch self {
        case .qr: "QR code"
        case .image: "Picture"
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

struct MainView: View {
    @ObservedObject var service: PrintService
    @StateObject private var doc: Document
    @State private var templates = TemplateStore().names()
    @State private var savingName = ""
    @State private var showSave = false
    @State private var showStyle: Bool
    @FocusState private var focus: String?

    init(service: PrintService, doc: Document? = nil, showStyle: Bool = false) {
        self.service = service
        _doc = StateObject(wrappedValue: doc ?? Document())
        _showStyle = State(initialValue: showStyle)
    }

    private var running: JobRecord? { service.jobs.first { !$0.isFinished } }
    /// Whether the next print joins a held label. While printing, that depends on whether this one will be held.
    private var continuing: Bool { running != nil ? doc.finish == .hold : doc.finish != .strip && service.continues(doc.settings) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            HStack(spacing: 0) {
                rowList.frame(maxWidth: .infinity, maxHeight: .infinity)
                if showStyle {
                    Divider()
                    StylePanel(doc: doc).frame(width: 320)
                }
            }
            if let e = doc.message ?? service.problem ?? failure { banner(e) }
            if let j = running { Divider(); PrinterTray(label: nil, job: j, until: nil) { _ = try? service.cancel(j.id) } }
            else if service.openJob != nil { Divider(); PrinterTray(label: service.heldLabel, job: nil, until: service.releaseAt, action: eject) }
            Divider()
            footer.padding(14)
        }
        .task { focus = doc.rows.first?.id.uuidString; _ = try? await service.refresh() }
        .alert("Save design", isPresented: $showSave) {
            TextField("Name", text: $savingName)
            Button("Save") { attempt { try TemplateStore().save(doc.design, as: savingName); templates = TemplateStore().names() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func attempt(_ f: () throws -> Void) { do { try f(); doc.message = nil } catch { doc.message = error.localizedDescription } }
    private func later(_ f: @escaping () async throws -> Void) {
        doc.message = nil
        Task { do { try await f() } catch { doc.message = error.localizedDescription } }
    }
    private func eject() { later { _ = try await service.release() } }

    private var failure: String? { service.jobs.first.flatMap { $0.state == .failed ? $0.message : nil } }

    private func banner(_ text: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).lineLimit(3)
            Spacer()
            Button("Try again") { later { _ = try await service.refresh() } }
        }.padding(.horizontal, 14).padding(.vertical, 8).background(.orange.opacity(0.12))
    }

    // MARK: Top

    private var toolbar: some View {
        HStack(spacing: 8) {
            ForEach([Element.Kind.text, .qr, .barcode, .image], id: \.self) { k in
                Button { add(k) } label: { Label(k.title, systemImage: k.symbol) }.help("Add \(k.title.lowercased())")
            }
            Spacer()
            Menu {
                ForEach(templates, id: \.self) { n in Button(n) { attempt { doc.design = try TemplateStore().load(n) } } }
                if !templates.isEmpty { Divider() }
                Button("Save design…") { savingName = ""; showSave = true }
            } label: { Label("Saved", systemImage: "bookmark") }.fixedSize()
            Toggle(isOn: $showStyle) { Label("Style", systemImage: "slider.horizontal.3") }.toggleStyle(.button)
            printerMenu
        }.labelStyle(.titleAndIcon)
    }

    private func add(_ k: Element.Kind) {
        if k == .image {
            let p = NSOpenPanel(); p.allowedContentTypes = [.image]
            guard p.runModal() == .OK, let u = p.url else { return }
            var e = Element(type: .image); e.path = u.path; doc.design.elements.append(e)
        } else { doc.add(k) }
        showStyle = true
    }

    private var printerMenu: some View {
        let s = service.status
        return HStack(spacing: 5) {
            if service.isConnecting { ProgressView().controlSize(.small) } else {
                Circle().fill(service.problem != nil || s?.error != nil ? .red : s == nil ? .gray : .green).frame(width: 9, height: 9)
            }
            Menu {
                Button("Check printer") { later { _ = try await service.refresh() } }
                Divider()
                Button("Feed tape") { later { _ = try await service.feed(cut: false) } }
                Button("Feed and cut") { later { _ = try await service.feed(cut: true) } }
                Divider()
                Picker("Darkness", selection: $doc.density) { ForEach(-5...5, id: \.self) { Text($0 > 0 ? "+\($0)" : "\($0)").tag($0) } }
            } label: { Label(s?.tapeMm.map { "\($0) mm" } ?? "Printer", systemImage: "printer") }.fixedSize()
        }
    }

    // MARK: Labels

    private var rowList: some View {
        let first = doc.usedRows.first?.id ?? doc.rows.first?.id
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach($doc.rows) { $row in
                    RowView(row: $row, doc: doc, tapeMm: service.tapeMm, isFirst: row.id == first, continuing: continuing, focus: $focus) {
                        doc.rows.removeAll { $0.id == row.id }
                        if doc.rows.isEmpty { doc.rows = [LabelRow()] }
                    }
                }
                if !doc.fields.isEmpty {
                    HStack {
                        Button { let r = LabelRow(); doc.rows.append(r); focus = r.id.uuidString } label: { Label("Add label", systemImage: "plus") }
                            .keyboardShortcut("n")
                        Menu("List") {
                            Button("Paste list") {
                                doc.message = nil
                                if let s = NSPasteboard.general.string(forType: .string) { doc.addPasted(s) } else { doc.message = "The clipboard has no text." }
                            }
                            Button("Open CSV…") { doc.message = nil; doc.importCSV() }
                            Divider()
                            Button("Remove all") { doc.rows = [LabelRow()] }
                        }.fixedSize()
                    }.controlSize(.large)
                }
            }.padding(18)
        }.background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
    }

    // MARK: Bottom

    private var footer: some View {
        let count = doc.usedRows.reduce(0) { $0 + $1.copies }
        let plan = count == 0 ? nil : try? PrintPlan(doc.job(), tapeMm: service.tapeMm, continuing: continuing)
        return HStack(spacing: 10) {
            ForEach(Document.Finish.allCases, id: \.self) { f in
                PictureButton(title: f.title, help: f.help, isOn: doc.finish == f) { doc.finish = f } picture: { FinishPicture(finish: f) }
            }
            Spacer()
            if service.openJob == nil, let j = service.jobs.first, j.state == .done {
                Label("\(j.total)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).help("Printed")
            }
            if let p = plan { Label("\(Int(p.tapeUsedMm.rounded())) mm", systemImage: "ruler").foregroundStyle(.secondary).help("Tape used") }
            Button { attempt { _ = try service.submit(doc.job()) } } label: {
                Label(count > 1 ? "Print \(count)" : "Print", systemImage: "printer.fill")
            }
            .keyboardShortcut("p").buttonStyle(BigButton())
            .disabled(count == 0 || running != nil)
        }
    }
}

extension Document.Finish {
    var title: String { switch self { case .each: "Cut"; case .strip: "Strip"; case .hold: "Hold" } }
    var help: String {
        switch self {
        case .each: "The printer cuts every label"
        case .strip: "One strip to cut with scissors. Labels can be shorter than 20 mm"
        case .hold: "The last label stays in the printer until the next print"
        }
    }
}

/// Always coloured, so it's the obvious thing to press.
struct BigButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.title2.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 24).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 10).fill(enabled ? Color.blue : Color.gray.opacity(0.5)).brightness(c.isPressed ? -0.1 : 0))
    }
}

struct PictureButton<P: View>: View {
    let title: String, help: String, isOn: Bool
    var width = 84.0
    let action: () -> Void
    @ViewBuilder let picture: () -> P

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                picture().frame(width: width, height: 24)
                Text(title).font(.callout.weight(isOn ? .semibold : .regular))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(isOn ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isOn ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(title).accessibilityHint(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A little piece of tape for the picture buttons.
private struct Piece: View {
    var letter = "A", width = 26.0, lead = 0.0
    var body: some View {
        Text(letter).font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
            .padding(.trailing, lead).frame(width: width, height: 18)
            .background(Color.white).overlay(Rectangle().stroke(.gray.opacity(0.7), lineWidth: 1))
    }
}

private struct Snip: View {
    var size = 11.0
    var body: some View { Image(systemName: "scissors").font(.system(size: size)).rotationEffect(.degrees(-90)).foregroundStyle(.red) }
}

private struct DashedLine: View {
    var body: some View {
        GeometryReader { g in
            Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 0, y: g.size.height)) }.stroke(.black, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        }.frame(width: 1.5)
    }
}

struct FinishPicture: View {
    let finish: Document.Finish
    var body: some View {
        switch finish {
        case .each: HStack(spacing: 2) { Piece(); Snip(); Piece(letter: "B"); Snip() }
        case .strip:
            HStack(spacing: 0) { Piece(width: 22); DashedLine().frame(height: 18); Piece(letter: "B", width: 22); DashedLine().frame(height: 18); Piece(letter: "C", width: 22) }
        case .hold:
            HStack(spacing: 0) {
                Image(systemName: "printer.fill").font(.system(size: 20)).zIndex(1)
                Piece(letter: "A", width: 34).padding(.leading, -5)
            }
        }
    }
}

struct LeadPicture: View {
    let lead: Lead
    var body: some View {
        switch lead {
        case .even: Piece(width: 60)
        case .right: Piece(width: 46, lead: 20)
        case .cut: HStack(spacing: 2) { Piece(width: 30); Snip(); Piece(letter: "", width: 18).opacity(0.6) }
        }
    }
}

/// The printer with what's in it: progress while printing, or the label it's holding.
struct PrinterTray: View {
    let label: RenderedLabel?
    let job: JobRecord?
    let until: Date?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.25)).frame(width: 58, height: 74)
                    .overlay(Image(systemName: "tag.fill").foregroundStyle(.white.opacity(0.8)).font(.title2))
                    .overlay(alignment: .trailing) { Rectangle().fill(.black).frame(width: 4, height: 58) }
                    .zIndex(1)
                if let l = label {
                    // The end nearest the printer is still inside it.
                    TapeImage(label: l, height: 50).padding(.leading, -50 * Double(Tape.leadDots) / Tape.fullDots(l.tapeMm))
                }
            }
            if let j = job {
                ProgressView(value: Double(j.sent), total: Double(max(j.total, 1))).frame(maxWidth: 260)
                Text("\(j.sent) / \(j.total)").monospacedDigit()
                Button(action: action) { Label("Stop", systemImage: "stop.fill") }.controlSize(.large)
            } else {
                Button(action: action) { Label("Cut", systemImage: "scissors").font(.title3.weight(.semibold)).padding(.horizontal, 8) }
                    .controlSize(.large).help("Cut the label and let it out")
                if let u = until, u > Date() {
                    Label { Text(timerInterval: Date()...u, countsDown: true).monospacedDigit() } icon: { Image(systemName: "timer") }
                        .foregroundStyle(.secondary).help("Then it's cut by itself")
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 10).background(Color.accentColor.opacity(0.08))
    }
}

extension Tape {
    static func fullDots(_ tapeMm: Int) -> Double { Double(dots(fromMm: Double(tapeMm))) }
}

struct TapeImage: View {
    let label: RenderedLabel
    var height = 64.0

    var body: some View {
        if let i = label.previewImage(scale: 2) {
            let ratio = CGFloat(i.width) / CGFloat(i.height)
            // Long labels are squeezed to the window; the shape stays right.
            Image(decorative: i, scale: 2).resizable().aspectRatio(ratio, contentMode: .fit)
                .frame(idealWidth: height * ratio, maxWidth: height * ratio, idealHeight: height)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(Rectangle().stroke(.gray.opacity(0.6), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        }
    }
}

/// Typing in one row shouldn't lay out every other label again.
@MainActor enum RenderCache {
    private struct Key: Hashable { var spec: LabelSpec; var tape: Int; var placement: Placement }
    private static var store: [Key: Result<RenderedLabel, Error>] = [:]

    static func render(_ spec: LabelSpec, _ tape: Int, _ placement: Placement) -> Result<RenderedLabel, Error> {
        let k = Key(spec: spec, tape: tape, placement: placement)
        if let r = store[k] { return r }
        let r = Result { try Renderer.render(spec, tapeMm: tape, placement: placement) }
        if store.count > 400 { store = [:] }
        store[k] = r
        return r
    }
}

struct RowView: View {
    @Binding var row: LabelRow
    @ObservedObject var doc: Document
    let tapeMm: Int, isFirst: Bool, continuing: Bool
    var focus: FocusState<String?>.Binding
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                ForEach(Array(doc.fields.enumerated()), id: \.element) { i, f in
                    TextField(f, text: Binding(get: { row.values[f] ?? "" }, set: { row.values[f] = $0 }), axis: .vertical)
                        .multilineBox().font(.title3)
                        .focused(focus, equals: i == 0 ? row.id.uuidString : row.id.uuidString + f)
                }
                Stepper("× \(row.copies)", value: $row.copies, in: 1...200).fixedSize().help("Copies")
                Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.borderless)
                    .help("Remove label").accessibilityLabel("Remove label").opacity(doc.rows.count > 1 ? 1 : 0).disabled(doc.rows.count == 1)
            }.frame(maxWidth: 640)
            preview
        }
    }

    /// The first copy can have a longer blank end than the rest, so both are shown.
    private var placements: [Placement] {
        if doc.finish == .strip { return [.strip] }
        return isFirst && !continuing ? [.first(doc.lead)] + (row.copies > 1 && doc.lead != .cut ? [.following] : []) : [.following]
    }

    @ViewBuilder private var preview: some View {
        let results = placements.map { p in Result { try doc.shown(row) }.flatMap { RenderCache.render($0, tapeMm, p) } }
        HStack(spacing: doc.finish == .strip ? 1 : 6) {
            ForEach(results.indices, id: \.self) { i in
                switch results[i] {
                case .success(let l):
                    TapeImage(label: l).opacity(doc.isEmpty(row) ? 0.35 : 1)
                    if doc.finish == .strip { DashedLine().frame(height: 64) } else if doc.finish == .each || i + 1 < results.count { Snip(size: 15) }
                    if !l.warnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(l.warnings.joined(separator: " ")).accessibilityLabel(l.warnings.joined(separator: " "))
                    }
                case .failure(let e): if i == 0 { Label(e.localizedDescription, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            if isFirst, !continuing, doc.finish != .strip, doc.lead == .cut {
                Rectangle().fill(.white).frame(width: 64 * 11 / Double(tapeMm), height: 64).overlay(Rectangle().stroke(.gray.opacity(0.6))).opacity(0.5)
            }
        }
    }
}

extension View {
    /// The rounded text field style stays one line high on macOS, so fields that take several lines get their own frame.
    func multilineBox() -> some View {
        textFieldStyle(.plain).lineLimit(1...8).padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
            // Return makes a second line, as in any text box.
            .onKeyPress(.return) { NSApp.sendAction(#selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil) ? .handled : .ignored }
    }
}

/// Turns an optional value into a binding with a default.
private func or<T>(_ b: Binding<T?>, _ d: T) -> Binding<T> { Binding(get: { b.wrappedValue ?? d }, set: { b.wrappedValue = $0 }) }

struct StylePanel: View {
    @ObservedObject var doc: Document

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(doc.design.elements.indices, id: \.self) { i in
                    let e = doc.design.elements[i]
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            if e.field != nil || e.content != nil {
                                Picker("Content", selection: Binding(get: { e.field == nil }, set: { doc.setShared(i, $0) })) {
                                    Text("Each its own").tag(false); Text("All the same").tag(true)
                                }.pickerStyle(.segmented).labelsHidden()
                            }
                            ElementEditor(element: Binding(
                                get: { i < doc.design.elements.count ? doc.design.elements[i] : .text("") },
                                set: { if i < doc.design.elements.count { doc.design.elements[i] = $0 } }))
                        }.padding(4)
                    } label: {
                        HStack {
                            Label(e.type.title, systemImage: e.type.symbol).font(.headline)
                            Spacer()
                            if doc.design.elements.count > 1 {
                                Button { doc.design.elements.swapAt(i, i - 1) } label: { Image(systemName: "arrow.left") }.disabled(i == 0).help("Move left").accessibilityLabel("Move left")
                                Button { doc.design.elements.remove(at: i) } label: { Image(systemName: "trash") }.help("Remove").accessibilityLabel("Remove")
                            }
                        }.buttonStyle(.borderless)
                    }
                }
                Picker("Border", selection: or($doc.design.border, .none)) { ForEach(LabelSpec.Border.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                if doc.finish != .strip {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Blank ends")
                        HStack(spacing: 6) {
                            ForEach([(Lead.even, "Even"), (.right, "Right"), (.cut, "Cut off")], id: \.0) { l, t in
                                PictureButton(title: t, help: t, isOn: doc.lead == l, width: 72) { doc.lead = l } picture: { LeadPicture(lead: l) }
                            }
                        }
                    }
                }
                optionalLength("Length", $doc.design.lengthMm, 50, (doc.finish == .strip ? 3 : 20)...1000)
                DisclosureGroup("More") {
                    VStack(alignment: .leading, spacing: 10) {
                        optionalLength("Cable flag", $doc.design.flagWrapMm, 20, 5...100)
                        number("Margin", or($doc.design.marginMm, 2), 0...50)
                        number("Gap", or($doc.design.gapMm, 2), 0...50)
                        Picker("Position", selection: or($doc.design.align, .center)) { ForEach(Element.Align.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                        Toggle("White on black", isOn: or($doc.design.inverted, false))
                        Toggle("Mirror", isOn: or($doc.design.mirror, false))
                        Toggle("Upside down", isOn: or($doc.design.rotate180, false))
                    }.padding(.top, 8)
                }
            }.padding(14)
        }
    }

    private func number(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        HStack { Text(t); Spacer(); TextField(t, value: v, format: .number).labelsHidden().frame(width: 56).multilineTextAlignment(.trailing)
            Stepper(t, value: v, in: r).labelsHidden(); Text("mm") }
    }
    private func optionalLength(_ t: String, _ v: Binding<Double?>, _ d: Double, _ r: ClosedRange<Double>) -> some View {
        HStack {
            Toggle(t, isOn: Binding(get: { v.wrappedValue != nil }, set: { v.wrappedValue = $0 ? d : nil }))
            Spacer()
            if v.wrappedValue != nil { TextField(t, value: or(v, d), format: .number).labelsHidden().frame(width: 56); Stepper(t, value: or(v, d), in: r).labelsHidden(); Text("mm") }
        }
    }
}

struct ElementEditor: View {
    @Binding var element: Element
    private static let fonts = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Content with its own column is typed in the list.
            if element.content != nil, element.field == nil {
                TextField(element.type.title, text: or($element.content, ""), axis: .vertical).multilineBox()
            }
            switch element.type {
            case .text:
                Picker("Font", selection: or($element.font, Renderer.defaultFont)) { ForEach(Self.fonts, id: \.self) { Text($0).tag($0) } }.labelsHidden()
                HStack(spacing: 4) {
                    icon("Bold", "bold", or($element.bold, false)); icon("Italic", "italic", or($element.italic, false)); icon("Underline", "underline", or($element.underline, false))
                    icon("Sideways", "rotate.right", Binding(get: { (element.rotate ?? 0) % 180 != 0 }, set: { element.rotate = $0 ? 90 : nil }))
                    Spacer()
                    Picker("Lines", selection: or($element.align, .center)) {
                        ForEach(Element.Align.allCases, id: \.self) { Image(systemName: "text.align\($0.rawValue)").accessibilityLabel($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                HStack {
                    Picker("Size", selection: Binding(get: { element.sizeMm != nil }, set: { element.sizeMm = $0 ? 4 : nil })) { Text("Fill").tag(false); Text("Size").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if element.sizeMm != nil { Stepper("\(element.sizeMm ?? 4, specifier: "%.1f") mm", value: or($element.sizeMm, 4), in: 1...18, step: 0.5) }
                }
            case .barcode:
                Picker("Type", selection: or($element.symbology, .code128)) { ForEach(Barcode.Symbology.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Toggle("Show value", isOn: or($element.showText, true))
                Stepper("Bar width \(element.moduleDots ?? 2)", value: or($element.moduleDots, 2), in: 1...6)
            case .image:
                Text((element.path as NSString?)?.lastPathComponent ?? "Picture").lineLimit(1)
                Toggle("Photo", isOn: or($element.dither, false))
            case .qr, .space, .line, .row, .stack: EmptyView()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ title: String, _ symbol: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { Image(systemName: symbol) }.toggleStyle(.button).help(title).accessibilityLabel(title)
    }
}
