import AppKit
import LabelCore
import SwiftUI
import UniformTypeIdentifiers

func focusKey(_ row: LabelRow, _ field: String) -> String { row.id.uuidString + "/" + field }

/// The window: one big label to work on, coming out of the printer, and the whole set as pieces of tape below.
struct MainView: View {
    @ObservedObject var service: PrintService
    @StateObject private var doc: Document
    @State private var templates = TemplateStore().names()
    @State private var savingName = ""
    @State private var showSave = false
    @State private var showSymbols = false
    @State private var showStyle: Bool
    @State private var isDropping = false
    @State private var trueSize = false
    @State private var request = ""
    private let hasAssistant = Assistant.isAvailable
    /// Counts prints, to play the tape coming out.
    @State private var prints = 0
    @Environment(\.colorScheme) private var scheme

    init(service: PrintService, doc: Document? = nil, showStyle: Bool = false) {
        self.service = service
        _doc = StateObject(wrappedValue: doc ?? Document())
        _showStyle = State(initialValue: showStyle)
    }

    private var running: JobRecord? { service.jobs.first { !$0.isFinished } }
    /// Whether the next print joins a held label. While printing, that depends on whether this one will be held.
    private var continuing: Bool { running != nil ? doc.finish == .hold : doc.finish != .strip && service.continues(doc.settings) }
    private var count: Int { doc.usedRows.reduce(0) { $0 + $1.copies } }

    var body: some View {
        HStack(spacing: 0) {
            Gallery(doc: doc, templates: $templates, tapeMm: service.tapeMm) { savingName = ""; showSave = true }
                .frame(width: 188).background(Color.primary.opacity(0.035))
            VStack(spacing: 0) {
                tools.padding(.top, 14).padding(.horizontal, 20)
                if !doc.columns.isEmpty { columnChips.padding(.top, 12) }
                Hero(doc: doc, service: service, continuing: continuing, trueSize: trueSize, prints: prints, showStyle: $showStyle)
                    .frame(minHeight: heroHeight, maxHeight: doc.rows.count > 1 ? heroHeight + 32 : .infinity)
                suggestions.frame(height: 44)
                SetView(doc: doc, tapeMm: service.tapeMm, continuing: continuing)
                    .frame(minHeight: 70, maxHeight: doc.rows.count > 1 ? .infinity : 90)
                bottom.padding(16)
            }
            if showStyle {
                StylePanel(doc: doc).frame(width: 300).background(Color.primary.opacity(0.035)).transition(.move(edge: .trailing))
            }
        }
        .background(backdrop)
        .ignoresSafeArea()
        .overlay(alignment: .top) { notice.padding(.top, 70) }
        .overlay { if isDropping { dropFrame } }
        .overlay { if doc.picture != nil { pictureChoice } }
        .overlay { if let s = service.stopped { StoppedView(stopped: s, service: service) { m in doc.message = m } } }
        .dropDestination(for: URL.self) { urls, _ in doc.drop(urls) } isTargeted: { isDropping = $0 }
        .animation(.snappy(duration: 0.25), value: showStyle)
        .task { doc.focus(); _ = try? await service.refresh() }
        .onChange(of: doc.snapshot) { old, _ in doc.changed(from: old) }
        .onChange(of: doc.design.fields) { _, _ in doc.focus() }
        .onChange(of: doc.current) { _, _ in doc.focus() }
        .alert("Save design", isPresented: $showSave) {
            TextField("Name", text: $savingName)
            Button("Save") { attempt { try TemplateStore().save(doc.design, as: savingName); templates = TemplateStore().names() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Room for the pictures under a cable label, and for the text of a wrap, which isn't typed on the tape.
    private var heroHeight: Double { doc.design.mount == nil ? 268 : doc.design.mount == .wrap ? 350 : 300 }

    private var backdrop: some View {
        let colors: [Color] = scheme == .dark
            ? [Color(red: 0.10, green: 0.11, blue: 0.17), Color(red: 0.07, green: 0.07, blue: 0.10)]
            : [Color(red: 0.90, green: 0.94, blue: 1.0), Color(red: 0.97, green: 0.96, blue: 0.99)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func attempt(_ f: () throws -> Void) { do { try f(); doc.message = nil } catch { doc.message = error.localizedDescription } }
    private func later(_ f: @escaping () async throws -> Void) {
        doc.message = nil
        Task { do { try await f() } catch { doc.message = error.localizedDescription } }
    }

    // MARK: Top

    private var tools: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach([Element.Kind.text, .qr, .barcode, .image], id: \.self) { k in
                    ToolButton(title: k.title, symbol: k.symbol) { add(k) }
                }
                ToolButton(title: "Symbol", symbol: "star") { showSymbols = true }
                    .popover(isPresented: $showSymbols, arrowEdge: .bottom) { symbols }
                Divider().frame(height: 30).padding(.horizontal, 4)
                importMenu
                ToolButton(title: "Style", symbol: "paintbrush", isOn: showStyle) { showStyle.toggle() }
            }.padding(5).card()
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                IconButton(title: "Undo", symbol: "arrow.uturn.backward", isEnabled: !doc.undos.isEmpty) { doc.undo() }
                IconButton(title: "Redo", symbol: "arrow.uturn.forward", isEnabled: !doc.redos.isEmpty) { doc.redo() }
                ShareButton(doc: doc)
                IconButton(title: "True size", symbol: "ruler", isOn: trueSize) { trueSize.toggle() }
            }.padding(5).card()
        }
    }

    private var importMenu: some View {
        Menu {
            Button("Paste") { doc.paste() }
            Button("Excel, CSV or text…") { choose([.commaSeparatedText, .tabSeparatedText, .plainText, UTType(filenameExtension: "xlsx") ?? .spreadsheet]) }
            Button("Photo of a list…") { choose([.image]); if doc.picture != nil { doc.readPicture() } }
        } label: { ToolLabel(title: "Import", symbol: "tray.and.arrow.down") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func choose(_ types: [UTType]) {
        let p = NSOpenPanel(); p.allowedContentTypes = types
        if p.runModal() == .OK, let u = p.url { _ = doc.drop([u]) }
    }

    private var symbols: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 4), count: 7), spacing: 4) {
            ForEach(Symbols.all, id: \.self) { s in
                Button { doc.addPart(.text(s)); showSymbols = false } label: {
                    Text(s).font(.system(size: 24)).frame(width: 40, height: 36).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(12)
    }

    private func add(_ k: Element.Kind) {
        guard k == .image else { return doc.add(k) }
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url { doc.addPicture(u) }
    }

    /// Columns of an imported table: click one, or drag it onto the label.
    private var columnChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(doc.columns, id: \.self) { c in
                    let isUsed = doc.fields.contains(c)
                    Button { if !isUsed { doc.addColumn(c) } } label: {
                        Label(c, systemImage: isUsed ? "checkmark" : "plus").font(.callout.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor.opacity(isUsed ? 0.25 : 0.1)))
                    }.buttonStyle(.plain).draggable(c)
                }
            }.padding(.horizontal, 20)
        }.fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Middle

    private var suggestions: some View {
        let row = doc.row
        return HStack(spacing: 10) {
            if hasAssistant { askField }
            if let r = doc.range(row) { chip("\(r.labels.count) labels", "square.stack.fill") { doc.expand(row) } }
            if let i = doc.link(row) { chip("QR code", "qrcode") { doc.makeQR(i) } }
            if let s = doc.symbol(row) { chip(s, "plus") { doc.addPart(.text(s)) } }
        }.animation(.snappy, value: doc.range(row)?.labels.count)
    }

    /// Labels from a request in plain words, where the Mac has Apple Intelligence.
    private var askField: some View {
        HStack(spacing: 8) {
            if doc.isThinking { ProgressView().controlSize(.small) } else {
                Image(systemName: "sparkles").foregroundStyle(LinearGradient(colors: [.purple, .blue], startPoint: .leading, endPoint: .trailing))
            }
            TextField("Labels for my spice rack", text: $request).textFieldStyle(.plain).font(.title3)
                .onSubmit { doc.ask(request); request = "" }.accessibilityLabel("Ask for labels")
        }.padding(.horizontal, 16).frame(width: 300, height: 38).background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(Capsule().stroke(LinearGradient(colors: [.purple.opacity(0.5), .blue.opacity(0.5)], startPoint: .leading, endPoint: .trailing)))
            .disabled(doc.isThinking)
    }

    private func chip(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.title3.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 7)
                .background(Capsule().fill(LinearGradient(colors: [.purple, .blue], startPoint: .leading, endPoint: .trailing)))
        }.buttonStyle(.plain).transition(.scale.combined(with: .opacity))
    }

    // MARK: Bottom

    private var bottom: some View {
        let plan = count == 0 ? nil : try? PrintPlan(doc.job(), tapeMm: service.tapeMm, continuing: continuing)
        return HStack(spacing: 10) {
            ForEach(Document.Finish.allCases, id: \.self) { f in
                PictureButton(title: f.title, help: f.help, isOn: doc.finish == f) { withAnimation(.snappy) { doc.finish = f } } picture: { FinishPicture(finish: f) }
            }
            Spacer()
            if service.openJob == nil, let j = service.jobs.first, j.state == .done {
                Label("\(j.total)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).help("Printed")
            }
            if let p = plan { Label("\(Int(p.tapeUsedMm.rounded())) mm", systemImage: "ruler").fixedSize().foregroundStyle(.secondary).help("Tape used") }
            Button(action: startPrint) { Label(count > 1 ? "Print \(count)" : "Print", systemImage: "printer.fill").fixedSize() }
                .keyboardShortcut("p").buttonStyle(BigButton()).disabled(count == 0 || running != nil)
        }.padding(12).card()
    }

    private func startPrint() {
        attempt { _ = try service.submit(doc.job(), waits: true); doc.remember(); prints += 1 }
    }

    // MARK: Over everything

    private var problem: String? { doc.message ?? service.problem ?? service.jobs.first.flatMap { $0.state == .failed ? $0.message : nil } }

    @ViewBuilder private var notice: some View {
        if service.isWaitingForPrinter, let j = running {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Label("Switch the printer on", systemImage: "power")
                Button("Cancel") { _ = try? service.cancel(j.id) }
            }.font(.headline).padding(.horizontal, 18).padding(.vertical, 10).background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        } else if let e = problem, service.stopped == nil {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(e).lineLimit(3)
                if e.hasPrefix(BluetoothAccess.deniedMessage) {
                    Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!) }
                }
                IconButton(title: "Try again", symbol: "arrow.clockwise") { service.forgetStopped(); later { _ = try await service.refresh() } }
            }.padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 5).background(Capsule().fill(Color(nsColor: .windowBackgroundColor))).overlay(Capsule().stroke(.orange.opacity(0.6)))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 4).frame(maxWidth: 620)
        }
    }

    private var dropFrame: some View {
        RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, dash: [12, 8])).padding(8)
            .overlay { Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 60)).foregroundStyle(Color.accentColor) }
            .background(Color.accentColor.opacity(0.12)).allowsHitTesting(false)
    }

    /// A dropped picture can go on the label, or be a list to read.
    private var pictureChoice: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { doc.picture = nil }
            VStack(spacing: 18) {
                if let u = doc.picture, let i = NSImage(contentsOf: u) { Image(nsImage: i).resizable().scaledToFit().frame(maxWidth: 360, maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: 10)) }
                HStack(spacing: 14) {
                    choice("Picture", "photo") { if let u = doc.picture { doc.addPicture(u) }; doc.picture = nil }
                    choice("Read text", "text.viewfinder") { doc.readPicture() }
                }
            }.padding(24).background(RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .windowBackgroundColor))).shadow(radius: 30)
        }
    }
    private func choice(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) { Image(systemName: symbol).font(.system(size: 30)); Text(title).font(.headline) }
                .frame(width: 150, height: 90).background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.14))).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// After a print stops: click the first label that's missing, and the rest prints.
struct StoppedView: View {
    let stopped: PrintService.Stopped
    @ObservedObject var service: PrintService
    let fail: (String) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 16) {
                Label(stopped.reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).lineLimit(2)
                Text("Which label is next?").font(.title2.weight(.semibold))
                ScrollView {
                    Flow(spacing: 12) {
                        ForEach(stopped.pieces.indices, id: \.self) { i in piece(i) }
                    }.padding(8)
                }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
                Button("Not now") { service.forgetStopped() }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 620).background(RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .windowBackgroundColor))).shadow(radius: 30)
        }
    }
    /// The last one sent is where printers usually stop, so that one is marked.
    private func piece(_ i: Int) -> some View {
        Button { do { try service.resume(from: i) } catch { fail(error.localizedDescription) } } label: {
            TapeImage(label: stopped.pieces[i], height: 40).opacity(i < stopped.sent - 1 ? 0.5 : 1).padding(5)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: i == max(0, stopped.sent - 1) ? 3 : 0))
        }.buttonStyle(.plain).accessibilityLabel("Print from label \(i + 1)")
    }
}

/// The share menu, with the labels as a file.
struct ShareButton: View {
    @ObservedObject var doc: Document
    @State private var anchor = AnchorView()
    var body: some View {
        IconButton(title: "Share", symbol: "square.and.arrow.up", isEnabled: !doc.usedRows.isEmpty) {
            if let u = doc.fileToShare() { NSSharingServicePicker(items: [u]).show(relativeTo: anchor.view.bounds, of: anchor.view, preferredEdge: .minY) }
        }.background(anchor)
    }
}
struct AnchorView: NSViewRepresentable {
    let view = NSView()
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ v: NSView, context: Context) {}
}

// MARK: - Controls

extension View {
    func card() -> some View {
        background(RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .controlBackgroundColor).opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.07)))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
    }
}

struct ToolLabel: View {
    let title: String, symbol: String
    var isOn = false
    @State private var isHovered = false
    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(height: 20)
            Text(title).font(.caption2)
        }
        .foregroundStyle(isOn ? Color.accentColor : .primary)
        .frame(width: 56, height: 42)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(isHovered ? 0.08 : 0)))
        .contentShape(Rectangle()).onHover { isHovered = $0 }
    }
}

struct ToolButton: View {
    let title: String, symbol: String
    var isOn = false
    let action: () -> Void
    var body: some View { Button(action: action) { ToolLabel(title: title, symbol: symbol, isOn: isOn) }.buttonStyle(.plain) }
}

struct IconButton: View {
    let title: String, symbol: String
    var isOn = false, isEnabled = true
    let action: () -> Void
    @State private var isHovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(isOn ? Color.accentColor : .primary)
                .frame(width: 36, height: 42).background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(isHovered ? 0.08 : 0))).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { isHovered = $0 }.opacity(isEnabled ? 1 : 0.3).disabled(!isEnabled).help(title).accessibilityLabel(title)
    }
}

// MARK: - The designs

/// Designs to start from, as pictures of the tape.
struct Gallery: View {
    @ObservedObject var doc: Document
    @Binding var templates: [String]
    let tapeMm: Int
    let save: () -> Void
    private let starters = Starter.all()

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(starters) { s in GalleryTile(title: s.title, design: s.design, values: s.sample, tapeMm: tapeMm) { doc.open(s) } }
                if !doc.recents.isEmpty {
                    header("clock", "Recent")
                    ForEach(doc.recents, id: \.self) { r in
                        GalleryTile(title: r.rows.count > 1 ? "\(r.rows.count)" : nil, design: r.design, values: r.rows.first?.values ?? [:], tapeMm: tapeMm) { doc.open(r) }
                            .contextMenu { Button("Remove") { try? RecentStore().remove(r); doc.recents = RecentStore().load() } }
                    }
                }
                HStack {
                    header("bookmark", "Saved")
                    Spacer()
                    IconButton(title: "Save this design", symbol: "plus", action: save)
                }
                ForEach(templates, id: \.self) { n in
                    if let d = try? TemplateStore().load(n) {
                        GalleryTile(title: n, design: d, values: Dictionary(d.fields.map { ($0, "Abc") }, uniquingKeysWith: { a, _ in a }), tapeMm: tapeMm) { doc.open(template: d) }
                            .contextMenu { Button("Move to Trash") { try? TemplateStore().delete(n); templates = TemplateStore().names() } }
                    }
                }
            }.padding(.horizontal, 10).padding(.top, 44).padding(.bottom, 16)
        }
    }

    private func header(_ symbol: String, _ title: String) -> some View {
        Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 12)
    }
}

struct GalleryTile: View {
    let title: String?
    let design: LabelSpec
    let values: [String: String]
    let tapeMm: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                if let l = try? design.filled(with: values), case .success(let r) = RenderCache.render(l, tapeMm, .strip) { TapeImage(label: r, height: 32).scaleEffect(isHovered ? 1.05 : 1, anchor: .leading) }
                if let title { Text(title).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(isHovered ? 0.08 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { h in withAnimation(.snappy(duration: 0.15)) { isHovered = h } }
        .accessibilityLabel(title ?? values.values.sorted().joined(separator: ", "))
    }
}

// MARK: - The set

/// Every label in the set as a piece of tape. Click one to work on it.
struct SetView: View {
    @ObservedObject var doc: Document
    let tapeMm: Int
    let continuing: Bool

    var body: some View {
        let first = doc.usedRows.first?.id ?? doc.rows[0].id
        ScrollViewReader { reader in
            ScrollView {
                Flow(spacing: 14) {
                    // A single label is already on the big tape.
                    ForEach(doc.rows.count > 1 ? doc.rows : []) { r in
                        SetPiece(doc: doc, row: r, label: picture(r, r.id == first), isCurrent: r.id == doc.row.id).id(r.id)
                    }
                    if !doc.fields.isEmpty { addTile }
                    if let n = doc.nextSet { nextTile(n) }
                }.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: .infinity)
            }.onChange(of: doc.current) { _, c in if let c { withAnimation { reader.scrollTo(c) } } }
        }
    }

    private func picture(_ r: LabelRow, _ isFirst: Bool) -> Result<RenderedLabel, Error> {
        let place: Placement = doc.finish == .strip ? .strip : isFirst && !continuing ? .first(doc.lead) : .following
        return Result { try doc.shown(r) }.flatMap { RenderCache.render($0, tapeMm, place) }
    }

    private var addTile: some View {
        Button { withAnimation(.snappy) { doc.addRow() } } label: {
            Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 64, height: 40)
                .background(RoundedRectangle(cornerRadius: 4).stroke(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut("n").help("Add label").accessibilityLabel("Add label")
    }

    private func nextTile(_ n: [String]) -> some View {
        Button { withAnimation(.snappy) { doc.openNextSet() } } label: {
            HStack(spacing: 6) { Text("\(n[0]) … \(n[n.count - 1])"); Image(systemName: "arrow.right") }.font(.callout.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 40).background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.14))).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.accentColor).help("Next set")
    }
}

struct SetPiece: View {
    @ObservedObject var doc: Document
    let row: LabelRow
    let label: Result<RenderedLabel, Error>
    let isCurrent: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            piece
            if doc.finish == .strip { DashedLine().frame(height: 40) } else if doc.finish == .each { Snip(size: 11).opacity(0.7) }
        }
        .contentShape(Rectangle())
        .onTapGesture { doc.current = row.id }
        .onHover { isHovered = $0 }
        .overlay(alignment: .topLeading) { if isHovered && doc.rows.count > 1 { removeButton } }
        .accessibilityElement().accessibilityLabel(doc.text(row)).accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { doc.current = row.id }.accessibilityAction(named: "Remove label") { doc.remove(row) }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    @ViewBuilder private var piece: some View {
        switch label {
        case .success(let l):
            TapeImage(label: l, height: 40).opacity(doc.isEmpty(row) ? 0.45 : 1)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 3).padding(-4).opacity(isCurrent && doc.rows.count > 1 ? 1 : 0))
                .overlay(alignment: .bottomTrailing) { if row.copies > 1 { badge } }
        case .failure(let e):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 60, height: 40).help(e.localizedDescription)
        }
    }

    private var badge: some View {
        Text("×\(row.copies)").font(.caption2.weight(.bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor)).offset(x: 6, y: 6)
    }
    private var removeButton: some View {
        Button { withAnimation(.snappy) { doc.remove(row) } } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 17)).symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
        }.buttonStyle(.plain).offset(x: -8, y: -8).help("Remove label").accessibilityLabel("Remove label")
    }
}

/// Left to right, then on to the next line, each line centred.
struct Flow: Layout {
    var spacing: Double

    private func lines(_ width: Double, _ subviews: Subviews) -> [(range: Range<Int>, width: Double, height: Double)] {
        var out: [(Range<Int>, Double, Double)] = [], start = 0, x = 0.0, h = 0.0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if i > start, x + spacing + s.width > width { out.append((start..<i, x, h)); start = i; x = 0; h = 0 }
            x += (i > start ? spacing : 0) + s.width
            h = max(h, s.height)
        }
        if start < subviews.count { out.append((start..<subviews.count, x, h)) }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600, l = lines(width, subviews)
        return CGSize(width: width, height: l.reduce(0) { $0 + $1.height } + spacing * Double(max(0, l.count - 1)))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for l in lines(b.width, subviews) {
            var x = b.minX + max(0, (b.width - l.width) / 2)
            for i in l.range {
                let s = subviews[i].sizeThatFits(ProposedViewSize(width: b.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: y + (l.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += l.height + spacing
        }
    }
}
