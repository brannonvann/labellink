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
    @Published var design = LabelSpec([.text("{{text}}")])
    @Published var rows = [LabelRow()]
    @Published var cut: CutMode = .each
    @Published var density = 0
    @Published var hold = false
    @Published var message: String?

    var fields: [String] { design.fields }

    func label(_ row: LabelRow) throws -> LabelSpec {
        var l = try design.filled(with: Dictionary(fields.map { ($0, row.values[$0] ?? "") }, uniquingKeysWith: { a, _ in a }))
        l.copies = row.copies
        return l
    }

    var usedRows: [LabelRow] {
        fields.isEmpty ? Array(rows.prefix(1)) : rows.filter { r in fields.contains { !(r.values[$0] ?? "").isEmpty } }
    }

    func job() throws -> PrintJob {
        let used = usedRows
        guard !used.isEmpty else { throw LabelError("Type at least one label first.") }
        var job = PrintJob(labels: try used.map(label), cut: cut, density: density)
        job.hold = hold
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
        guard let f = fields.first else { message = "This design has no {{field}} to fill."; return }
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
        message = "Added \(table.count) labels."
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

struct MainView: View {
    @ObservedObject var service: PrintService
    @StateObject private var doc: Document
    @State private var templates = TemplateStore().names()
    @State private var savingName = ""
    @State private var showSave = false

    init(service: PrintService, doc: Document? = nil) {
        self.service = service
        _doc = StateObject(wrappedValue: doc ?? Document())
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(10)
            Divider()
            HSplitView {
                rowList.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                DesignPanel(design: $doc.design).frame(minWidth: 290, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
            }
            Divider()
            footer.padding(10)
        }
        .task { _ = try? await service.refresh() }
        .alert("Save template", isPresented: $showSave) {
            TextField("Name", text: $savingName)
            Button("Save") { attempt { try TemplateStore().save(doc.design, as: savingName); templates = TemplateStore().names() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A template with the same name is replaced.") }
    }

    private func attempt(_ f: () throws -> Void) { do { try f(); doc.message = nil } catch { doc.message = error.localizedDescription } }

    private var toolbar: some View {
        HStack {
            Menu("Templates") {
                ForEach(templates, id: \.self) { n in Button(n) { attempt { doc.design = try TemplateStore().load(n) } } }
                if !templates.isEmpty { Divider() }
                Button("Save design as template…") { savingName = ""; showSave = true }
            }.fixedSize()
            Button("Paste list") {
                if let s = NSPasteboard.general.string(forType: .string) { doc.addPasted(s) } else { doc.message = "There is no text on the clipboard." }
            }.help("Every line on the clipboard becomes a label")
            Button("Import CSV…") { doc.importCSV() }
            Button("Clear list") { doc.rows = [LabelRow()] }
            Spacer()
            statusView
        }
    }

    @ViewBuilder private var statusView: some View {
        let s = service.status
        HStack(spacing: 6) {
            if service.isConnecting { ProgressView().controlSize(.small); Text("Connecting…") } else {
                Circle().fill(service.problem != nil || s?.error != nil ? .red : s == nil ? .gray : .green).frame(width: 8, height: 8)
                Text(service.problem ?? s.map { "\($0.error ?? $0.state.capitalized) · \($0.tapeMm.map { "\($0) mm tape" } ?? "no tape")" } ?? "Not checked")
                    .lineLimit(2)
            }
            Button { Task { _ = try? await service.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .help("Check the printer").accessibilityLabel("Check the printer")
            Menu("Tape") {
                Button("Feed and cut") { feed(true) }
                Button("Feed without cutting") { feed(false) }
            }.fixedSize()
        }
    }

    private func feed(_ cut: Bool) { Task { do { _ = try await service.feed(cut: cut) } catch { doc.message = error.localizedDescription } } }

    private var rowList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach($doc.rows) { $row in
                    RowView(row: $row, doc: doc, tapeMm: service.tapeMm) { doc.rows.removeAll { $0.id == row.id }; if doc.rows.isEmpty { doc.rows = [LabelRow()] } }
                    Divider()
                }
                if !doc.fields.isEmpty {
                    Button { doc.rows.append(LabelRow()) } label: { Label("Add label", systemImage: "plus") }.keyboardShortcut("n")
                }
            }.padding(12)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Picker("Cut", selection: $doc.cut) {
                Text("After each label").tag(CutMode.each)
                Text("Once at the end").tag(CutMode.end)
                Text("Don't cut").tag(CutMode.none)
            }.fixedSize()
            Stepper("Darkness \(doc.density > 0 ? "+" : "")\(doc.density)", value: $doc.density, in: -5...5).fixedSize()
            Toggle("Hold last label", isOn: $doc.hold)
                .help("Saves tape: the last label waits in the printer until your next print pushes it out, for up to 10 minutes")
            if service.openJob != nil && !service.jobs.contains(where: { !$0.isFinished }) {
                Button("Eject held label") { Task { do { _ = try await service.release() } catch { doc.message = error.localizedDescription } } }
            }
            if let m = doc.message { Text(m).foregroundStyle(.secondary).lineLimit(2) }
            Spacer()
            if let j = service.jobs.first {
                switch j.state {
                case .queued, .printing:
                    ProgressView(value: Double(j.sent), total: Double(j.total)).frame(width: 90)
                    Text("\(j.sent) of \(j.total) sent")
                    Button("Stop") { _ = try? service.cancel(j.id) }
                case .failed: Text(j.message ?? "Failed").foregroundStyle(.red).lineLimit(3)
                case .cancelled: Text("Stopped after \(j.sent) of \(j.total)")
                case .done: Text("Printed \(j.total)").foregroundStyle(.secondary)
                }
            }
            let count = doc.usedRows.reduce(0) { $0 + $1.copies }
            Button(count == 1 ? "Print 1 label" : "Print \(count) labels") { attempt { _ = try service.submit(doc.job()) } }
                .keyboardShortcut("p").buttonStyle(.borderedProminent)
                .disabled(count == 0 || service.jobs.contains { !$0.isFinished })
        }
    }
}

struct RowView: View {
    @Binding var row: LabelRow
    @ObservedObject var doc: Document
    let tapeMm: Int
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ForEach(doc.fields, id: \.self) { f in
                    TextField(f, text: Binding(get: { row.values[f] ?? "" }, set: { row.values[f] = $0 }), axis: .vertical)
                        .multilineBox()
                        .help("Option-Return starts a second line")
                }
                Stepper("×\(row.copies)", value: $row.copies, in: 1...200).fixedSize().help("Copies")
                Button(action: remove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel("Remove label")
            }
            preview
        }
    }

    @ViewBuilder private var preview: some View {
        if !doc.fields.isEmpty && doc.fields.allSatisfy({ (row.values[$0] ?? "").isEmpty }) { EmptyView() } else {
            switch Result(catching: { try Renderer.render(doc.label(row), tapeMm: tapeMm) }) {
            case .success(let r):
                HStack(alignment: .center, spacing: 10) {
                    if let i = r.previewImage(scale: 2) {
                        let shown = CGFloat(min(90, Double(i.height) * 0.6)), width = shown * CGFloat(i.width) / CGFloat(i.height)
                        // Long labels are squeezed to the window; the shape stays right.
                        Image(decorative: i, scale: 2).resizable().aspectRatio(CGFloat(i.width) / CGFloat(i.height), contentMode: .fit)
                            .frame(idealWidth: width, maxWidth: width, idealHeight: shown)
                            .fixedSize(horizontal: false, vertical: true)
                            .overlay(Rectangle().stroke(.secondary.opacity(0.5), lineWidth: 1))
                    }
                    Text("\(Int(r.lengthMm.rounded())) mm").font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                ForEach(r.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            case .failure(let e): Text(e.localizedDescription).font(.caption).foregroundStyle(.red)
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
    }
}

/// Turns an optional value into a binding with a default.
private func or<T>(_ b: Binding<T?>, _ d: T) -> Binding<T> { Binding(get: { b.wrappedValue ?? d }, set: { b.wrappedValue = $0 }) }

struct DesignPanel: View {
    @Binding var design: LabelSpec

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Design").font(.headline)
                Text("Write {{name}} anywhere to get a column with that name in the list.").font(.caption).foregroundStyle(.secondary)
                ForEach(design.elements.indices, id: \.self) { i in
                    GroupBox {
                        ElementEditor(element: Binding(
                            get: { i < design.elements.count ? design.elements[i] : .text("") },
                            set: { if i < design.elements.count { design.elements[i] = $0 } }))
                    } label: {
                        HStack {
                            Text(design.elements[i].type.title)
                            Spacer()
                            Button { design.elements.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0).accessibilityLabel("Move earlier")
                            Button { design.elements.remove(at: i) } label: { Image(systemName: "trash") }.disabled(design.elements.count == 1).accessibilityLabel("Remove part")
                        }.buttonStyle(.borderless)
                    }
                }
                Menu("Add part") {
                    Button("Text") { add(.text("{{text\(design.elements.count + 1)}}")) }
                    Button("QR code") { add(.qr("{{code}}")) }
                    Button("Barcode") { add(.barcode("{{code}}")) }
                    Button("Image…") { addImage() }
                    Button("Line") { add(Element(type: .line)) }
                }.fixedSize()
                Divider()
                Text("Label").font(.headline)
                Picker("Border", selection: or($design.border, .none)) { ForEach(LabelSpec.Border.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                optionalLength("Fixed length", $design.lengthMm, 50, 10...1000)
                optionalLength("Cable flag, wrap", $design.flagWrapMm, 20, 5...100)
                number("End margin", or($design.marginMm, 2), 0...50)
                number("Space between parts", or($design.gapMm, 2), 0...50)
                Picker("Position", selection: or($design.align, .center)) { ForEach(Element.Align.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                Toggle("White on black", isOn: or($design.inverted, false))
                Toggle("Mirror (transfer tape)", isOn: or($design.mirror, false))
                Toggle("Upside down", isOn: or($design.rotate180, false))
            }.padding(12)
        }
    }

    private func add(_ e: Element) { design.elements.append(e) }
    private func addImage() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
        guard p.runModal() == .OK, let u = p.url else { return }
        var e = Element(type: .image); e.path = u.path; add(e)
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

extension Element.Kind {
    var title: String {
        switch self {
        case .qr: "QR code"
        case .row, .stack: rawValue.capitalized + " (edit as a template file)"
        default: rawValue.capitalized
        }
    }
}

struct ElementEditor: View {
    @Binding var element: Element
    private static let fonts = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch element.type {
            case .text:
                TextField("Text", text: or($element.text, ""), axis: .vertical).multilineBox()
                Picker("Font", selection: or($element.font, Renderer.defaultFont)) { ForEach(Self.fonts, id: \.self) { Text($0).tag($0) } }
                HStack {
                    Toggle("Bold", isOn: or($element.bold, false)); Toggle("Italic", isOn: or($element.italic, false)); Toggle("Underline", isOn: or($element.underline, false))
                }
                HStack {
                    Toggle("Line height", isOn: Binding(get: { element.sizeMm != nil }, set: { element.sizeMm = $0 ? 4 : nil }))
                    if element.sizeMm != nil { Stepper("\(element.sizeMm ?? 4, specifier: "%.1f") mm", value: or($element.sizeMm, 4), in: 1...18, step: 0.5) }
                }
                Picker("Lines", selection: or($element.align, .center)) { ForEach(Element.Align.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.pickerStyle(.segmented)
                Toggle("Sideways", isOn: Binding(get: { (element.rotate ?? 0) % 180 != 0 }, set: { element.rotate = $0 ? 90 : nil }))
            case .qr:
                TextField("Content", text: or($element.data, ""), axis: .vertical).multilineBox()
                Picker("Damage tolerance", selection: or($element.correction, "M")) { ForEach(["L", "M", "Q", "H"], id: \.self) { Text($0).tag($0) } }
            case .barcode:
                TextField("Content", text: or($element.data, "")).textFieldStyle(.roundedBorder)
                Picker("Type", selection: or($element.symbology, .code128)) { ForEach(Barcode.Symbology.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Toggle("Show value", isOn: or($element.showText, true))
                Stepper("Bar width \(element.moduleDots ?? 2)", value: or($element.moduleDots, 2), in: 1...6)
            case .image:
                Text((element.path as NSString?)?.lastPathComponent ?? "Embedded image").lineLimit(1)
                Toggle("Photo (grey as dots)", isOn: or($element.dither, false))
            case .space, .line, .row, .stack: EmptyView()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
