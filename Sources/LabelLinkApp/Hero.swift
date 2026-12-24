import AppKit
import LabelCore
import SwiftUI

/// The label being worked on, large, as it comes out of the printer. Text is typed right on the tape.
struct Hero: View {
    @ObservedObject var doc: Document
    @ObservedObject var service: PrintService
    let continuing: Bool
    let trueSize: Bool
    let prints: Int
    @Binding var showStyle: Bool
    @FocusState private var focused: String?
    /// 0: in place. 1: still inside the printer.
    @State private var inside = 0.0
    @State private var isDropping = false

    private var running: JobRecord? { service.jobs.first { !$0.isFinished } }
    private var row: LabelRow { doc.row }

    private var placement: Placement {
        if doc.finish == .strip { return .strip }
        return row.id == (doc.usedRows.first?.id ?? doc.rows[0].id) && !continuing ? .first(doc.lead) : .following
    }

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 16) {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    PrinterBody(doc: doc, service: service).zIndex(1)
                    ZStack(alignment: .leading) {
                        // The space beside the printer is where the tape appears.
                        Color.clear.frame(width: 1)
                        tape(g.size.width - 330, g.size.height)
                    }
                    ending
                }
                .dropDestination(for: String.self) { names, _ in
                    guard let c = names.first, doc.columns.contains(c), !doc.fields.contains(c) else { return false }
                    doc.addColumn(c); return true
                } isTargeted: { isDropping = $0 }
                extraFields
                if let m = doc.design.mount { MountBar(doc: doc, shape: m, label: current) }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity)
        }
        .onChange(of: focused) { _, f in if let f { doc.didFocus(f) } }
        .onChange(of: doc.focusRequest?.id) { _, _ in focused = doc.focusRequest?.key }
        .onChange(of: prints) { _, _ in
            inside = 1
            withAnimation(.easeOut(duration: 1.1)) { inside = 0 }
        }
    }

    private var current: RenderedLabel? {
        (try? doc.shown(row)).flatMap { try? RenderCache.render($0, service.tapeMm, placement).get() }
    }

    // MARK: Tape

    @ViewBuilder private func tape(_ room: Double, _ tall: Double) -> some View {
        switch Result(catching: { try doc.shown(row) }).flatMap({ RenderCache.render($0, service.tapeMm, placement) }) {
        case .success(let l):
            let size = Self.size(l, room, tall, trueSize)
            LabelCanvas(label: l, doc: doc, row: row, scale: size.width / Double(l.bitmap.width), showStyle: $showStyle)
                .frame(width: size.width, height: size.height)
                .overlay(Rectangle().stroke(Color.accentColor, lineWidth: isDropping ? 4 : 0))
                .background(Rectangle().fill(.white).shadow(color: .black.opacity(0.22), radius: 14, y: 8))
                .offset(x: -inside * size.width)
                .clipShape(Rectangle().inset(by: -30).offset(x: 30))
                .animation(.snappy(duration: 0.18), value: size.width)
        case .failure(let e):
            Label(e.localizedDescription, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(30)
        }
    }

    static func size(_ l: RenderedLabel, _ room: Double, _ tall: Double, _ trueSize: Bool) -> CGSize {
        let height = Tape.fullDots(l.tapeMm), width = Double(l.bitmap.width)
        let real = pointsPerMm * 25.4 / Tape.dpi
        let fit = min(min(150, max(70, tall - (l.faces.isEmpty ? 100 : 170))) / height, max(120, room) / width)
        let k = trueSize ? min(real, max(120, room) / width) : fit
        return CGSize(width: width * k, height: height * k)
    }
    private static var pointsPerMm: Double {
        guard let s = NSScreen.main, let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return 4 }
        let mm = CGDisplayScreenSize(id).width
        return mm > 0 ? s.frame.width / mm : 4
    }

    /// What happens at the end of this label, and how many of it.
    private var ending: some View {
        HStack(spacing: 14) {
            switch doc.finish {
            case .each: Image(systemName: "scissors").font(.system(size: 26)).rotationEffect(.degrees(-90)).foregroundStyle(.red).symbolEffect(.bounce, value: prints)
            case .strip: DashedLine().frame(height: 100)
            case .hold: EmptyView()
            }
            CopiesPill(copies: copies)
        }.padding(.leading, 14)
    }
    private var copies: Binding<Int> {
        Binding(get: { row.copies }, set: { n in if let i = doc.rows.firstIndex(where: { $0.id == row.id }) { doc.rows[i].copies = n } })
    }

    // MARK: Values that aren't typed on the tape

    /// Codes have nothing to type on, so their content sits just below the tape.
    private var extraFields: some View {
        let inline = Set(doc.design.elements.filter { doc.isTypedOnTape($0) }.compactMap(\.field))
        return HStack(spacing: 10) {
            ForEach(doc.fields.filter { !inline.contains($0) }, id: \.self) { f in
                HStack(spacing: 8) {
                    Image(systemName: symbol(f)).foregroundStyle(.secondary)
                    TextField(f, text: doc.value(f, row), axis: .vertical).textFieldStyle(.plain).font(.title3).lineLimit(1...4).frame(minWidth: 90, idealWidth: 170, maxWidth: 260)
                        .focused($focused, equals: focusKey(row, f))
                }.padding(.horizontal, 14).padding(.vertical, 8).card()
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
    private func symbol(_ field: String) -> String {
        doc.design.elements.first { LabelSpec([$0]).fields.contains(field) }.map { $0.type == .stack ? "textformat" : $0.type.symbol } ?? "textformat"
    }
}

struct CopiesPill: View {
    @Binding var copies: Int
    var body: some View {
        HStack(spacing: 2) {
            IconButton(title: "Fewer copies", symbol: "minus", isEnabled: copies > 1) { copies -= 1 }
            Text("×\(copies)").font(.title3.weight(.semibold)).monospacedDigit().frame(minWidth: 30)
            IconButton(title: "More copies", symbol: "plus", isEnabled: copies < PrintJob.maxLabels) { copies += 1 }
        }.card()
    }
}

/// The printer: its state, its tape, and its few own actions. A held label can be cut here.
struct PrinterBody: View {
    @ObservedObject var doc: Document
    @ObservedObject var service: PrintService

    private var running: JobRecord? { service.jobs.first { !$0.isFinished } }

    var body: some View {
        VStack(spacing: 8) {
            Menu { actions } label: { face }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            if let j = running {
                Button { _ = try? service.cancel(j.id) } label: { Label("Stop", systemImage: "stop.fill") }.controlSize(.large)
            } else if service.openJob != nil {
                Button { later { _ = try await service.release() } } label: { Label("Cut", systemImage: "scissors").font(.headline) }
                    .controlSize(.large).help("Cut the waiting label and let it out")
            }
        }.frame(width: 112)
    }

    private var face: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20).fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.16)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.12))
            HStack { Spacer(); Rectangle().fill(.black).frame(width: 7, height: 158) }
            VStack(spacing: 7) {
                if let j = running { progress(j) } else if let l = service.heldLabel, service.openJob != nil { held(l) } else { idle }
            }.foregroundStyle(.white).padding(.trailing, 6)
        }
        .frame(width: 112, height: 180).shadow(color: .black.opacity(0.3), radius: 12, y: 6).contentShape(Rectangle())
    }

    private var idle: some View {
        let s = service.status, isOn = service.connection != nil
        return VStack(spacing: 7) {
            HStack(spacing: 5) {
                if service.isConnecting { ProgressView().controlSize(.mini).colorScheme(.dark) } else {
                    Circle().fill(!isOn ? Color.gray : s?.error != nil ? .red : s?.tapeMm == nil ? .orange : .green).frame(width: 9, height: 9)
                }
                if let c = service.connection { Text(c.rawValue).font(.caption.weight(.semibold)) }
            }.frame(height: 14)
            Image(systemName: s?.isBatteryLow == true ? "battery.25percent" : "printer.fill").font(.system(size: 26))
                .foregroundStyle(s?.isBatteryLow == true ? Color.yellow : .white).opacity(isOn ? 1 : 0.4)
            Text(isOn ? s?.tapeMm.map { "\($0) mm" } ?? "No tape" : service.isConnecting ? " " : "Not found").font(.headline).monospacedDigit().opacity(isOn ? 1 : 0.6)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(isOn ? "Printer connected by \(service.connection?.rawValue ?? ""), \(s?.error ?? s?.tapeMm.map { "\($0) millimetre tape" } ?? "no tape")" : "Printer not found")
    }
    private func progress(_ j: JobRecord) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 6)
            Circle().trim(from: 0, to: Double(j.sent) / Double(max(j.total, 1))).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(j.sent)/\(j.total)").font(.headline).monospacedDigit()
        }.frame(width: 70, height: 70).animation(.easeInOut, value: j.sent)
    }
    /// A label waiting inside, with the time until it comes out by itself.
    private func held(_ l: RenderedLabel) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "pause.circle.fill").font(.system(size: 22)).foregroundStyle(.yellow)
            TapeImage(label: l, height: 26).frame(maxWidth: 84)
            if let u = service.releaseAt, u > Date() { Text(timerInterval: Date()...u, countsDown: true).font(.caption).monospacedDigit().opacity(0.7) }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Check printer") { later { _ = try await service.refresh() } }
        Divider()
        Button("Feed tape") { later { _ = try await service.feed(cut: false) } }
        Button("Feed and cut") { later { _ = try await service.feed(cut: true) } }
        Divider()
        Picker("Darkness", selection: $doc.density) { ForEach(-5...5, id: \.self) { Text($0 > 0 ? "+\($0)" : "\($0)").tag($0) } }
    }

    private func later(_ f: @escaping () async throws -> Void) {
        doc.message = nil
        Task { do { try await f() } catch { doc.message = error.localizedDescription } }
    }
}

// MARK: - Typing on the tape

extension Document {
    /// Plain text parts are typed on the tape itself. Turned or reversed ones are typed below it.
    func isTypedOnTape(_ e: Element) -> Bool {
        e.type == .text && design.mount != .wrap && e.field != nil && (e.rotate ?? 0) % 360 == 0 && e.inverted != true
            && design.inverted != true && design.mirror != true && design.rotate180 != true
    }
    func value(_ field: String, _ row: LabelRow) -> Binding<String> {
        Binding(get: { self.rows.first { $0.id == row.id }?.values[field] ?? "" },
                set: { v in if let i = self.rows.firstIndex(where: { $0.id == row.id }), self.rows[i].values[field] ?? "" != v { self.rows[i].values[field] = v } })
    }
}

/// A picture of the label with live text fields over its text parts.
struct LabelCanvas: View {
    let label: RenderedLabel
    @ObservedObject var doc: Document
    let row: LabelRow
    /// Points per dot.
    let scale: Double
    @Binding var showStyle: Bool

    var body: some View {
        GeometryReader { g in
            let visible = doc.visibleParts(row)
            ZStack(alignment: .topLeading) {
                if let i = label.previewImage(scale: 2) {
                    Image(decorative: i, scale: 2).resizable().opacity(doc.isEmpty(row) ? 0.35 : 1).background(Color.white)
                }
                PartsOverlay(label: label, doc: doc, visible: visible, pick: pick)
                ForEach(typed(visible), id: \.field) { t in editor(t, g.size.height) }
                Crease(label: label)
            }
        }
        // Tape stays white in dark mode, and so do its caret and selection.
        .environment(\.colorScheme, .light)
    }

    private struct Typed { var field: String, element: Element, part: RenderedLabel.Part }

    private func typed(_ visible: [Int]) -> [Typed] {
        var seen: Set<String> = []
        return label.parts.compactMap { p in
            guard visible.indices.contains(p.index) else { return nil }
            let e = doc.design.elements[visible[p.index]]
            guard doc.isTypedOnTape(e), p.textSize != nil, let f = e.field, seen.insert(f).inserted else { return nil }
            return Typed(field: f, element: e, part: p)
        }
    }

    private func editor(_ t: Typed, _ height: Double) -> some View {
        let size: Double = (t.part.textSize ?? 20) * scale
        let font: NSFont = (try? Renderer.font(t.element, size: size)).map { $0 as NSFont } ?? .systemFont(ofSize: size)
        let value = doc.value(t.field, row)
        let lines = Double(value.wrappedValue.components(separatedBy: "\n").count)
        // The slack is for the caret and for letters that lean out.
        let width: Double = Double(t.part.width) * scale + size * 0.3
        return TapeText(doc: doc, key: focusKey(row, t.field), text: value, ghost: doc.isEmpty(row) ? doc.sample[t.field] ?? "Abc" : "",
                        font: font, isUnderlined: t.element.underline == true, alignment: t.element.align == .left ? .left : t.element.align == .right ? .right : .center)
            .frame(width: width, height: TapeText.lineHeight(font) * lines)
            .frame(height: height * 0.8)
            .background(Color.white)
            .position(x: (Double(t.part.x) + Double(t.part.width) / 2) * scale, y: height / 2)
    }

    /// Clicking a part goes to its text, or to its style if it has none of its own on this label.
    private func pick(_ i: Int) {
        doc.selected = i
        if let f = LabelSpec([doc.design.elements[i]]).fields.first { doc.focus(f) } else { showStyle = true }
    }
}

/// Makes the parts in a picture of a label clickable and movable. One gesture covers the whole
/// label and works out the part from the position, so neighbouring parts can't take each other's clicks.
struct PartsOverlay: View {
    let label: RenderedLabel
    @ObservedObject var doc: Document
    let visible: [Int]
    let pick: (Int) -> Void
    @State private var dragged: RenderedLabel.Part?
    @State private var offset = 0.0
    @State private var hovered: Int?

    var body: some View {
        GeometryReader { g in
            let k: Double = g.size.width / Double(label.bitmap.width)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(shown, id: \.self) { p in outline(p, k, g.size.height) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in hover(phase, k) }
            .gesture(DragGesture(minimumDistance: 0).onChanged { moved($0, k) }.onEnded { ended($0, k) })
            .contextMenu {
                if let h = hovered ?? doc.selected { Button("Remove") { doc.removePart(h) }.disabled(doc.design.elements.count == 1) }
            }
        }
    }

    private var shown: [RenderedLabel.Part] { label.parts.filter { visible.indices.contains($0.index) } }

    private func outline(_ p: RenderedLabel.Part, _ k: Double, _ height: Double) -> some View {
        let i = visible[p.index]
        let isMarked = dragged == p || (doc.selected == i && doc.design.elements.count > 1)
        let opacity: Double = isMarked ? 1 : hovered == i ? 0.45 : 0
        let width: Double = Double(p.width) * k + 6
        let x: Double = Double(p.x) * k - 3 + (dragged == p ? offset : 0)
        return RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor.opacity(opacity), lineWidth: 2)
            .frame(width: width, height: height - 6).offset(x: x, y: 3)
    }

    private func hover(_ phase: HoverPhase, _ k: Double) {
        if case .active(let at) = phase { hovered = part(at.x / k).map { visible[$0.index] } } else { hovered = nil }
    }
    private func moved(_ v: DragGesture.Value, _ k: Double) {
        guard abs(v.translation.width) > 5 || dragged != nil else { return }
        dragged = part(v.startLocation.x / k)
        offset = v.translation.width
    }
    private func ended(_ v: DragGesture.Value, _ k: Double) {
        defer { dragged = nil; offset = 0 }
        guard let p = part(v.startLocation.x / k) else { return }
        if dragged == nil { return pick(visible[p.index]) }
        if let to = label.place(p, movedBy: v.translation.width / k), visible.indices.contains(to) { doc.movePart(visible[p.index], to: visible[to]) }
    }

    /// The part at a position in dots, or the nearest one.
    private func part(_ x: Double) -> RenderedLabel.Part? {
        func distance(_ p: RenderedLabel.Part) -> Double { max(Double(p.x) - x, x - Double(p.x + p.width), 0) }
        return shown.min { distance($0) < distance($1) }
    }
}
