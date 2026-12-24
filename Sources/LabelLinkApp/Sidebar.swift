import AppKit
import LabelCore
import SwiftUI

extension Notification.Name { static let findLabels = Notification.Name("labellinkFindLabels") }

/// Every set of labels ever made, as pictures. For a new set, the designs to start from.
struct Sidebar: View {
    @ObservedObject var doc: Document
    @ObservedObject var library: Library
    @Binding var templates: [String]
    let tapeMm: Int
    let saveDesign: () -> Void
    @State private var search = ""
    @State private var showDeleted = false
    @State private var renaming: UUID?
    @FocusState private var isSearching: Bool

    var body: some View {
        let all = library.list
        VStack(spacing: 8) {
            // The very first labels have nothing to go back to.
            if !all.isEmpty { if doc.isStarting { backButton } else { newButton } }
            if doc.isStarting || all.isEmpty { designs } else {
                if all.count > 6 || !search.isEmpty || isSearching { searchField }
                labels(all)
            }
        }
        .padding(.top, 44)
        .onReceive(NotificationCenter.default.publisher(for: .findLabels)) { _ in Task { isSearching = true } }
        .animation(.snappy(duration: 0.25), value: doc.isStarting)
    }

    private var newButton: some View {
        Button { search = ""; doc.startNew() } label: {
            Label("New", systemImage: "plus").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.16))).foregroundStyle(Color.accentColor).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 10)
    }
    private var backButton: some View {
        Button { doc.isStarting = false } label: {
            Label("My labels", systemImage: "chevron.left").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9).padding(.horizontal, 8).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.accentColor).padding(.horizontal, 10)
    }
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $search).textFieldStyle(.plain).focused($isSearching).onExitCommand { search = ""; isSearching = false }
            if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear") }
        }.padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(Color.primary.opacity(0.07))).padding(.horizontal, 10)
    }

    private var designs: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 4) {
                DesignTiles(doc: doc, templates: [], tapeMm: tapeMm)
                HStack {
                    header("Saved", "bookmark")
                    Spacer()
                    IconButton(title: "Save this design", symbol: "plus", action: saveDesign)
                }
                DesignTiles(doc: doc, templates: templates, tapeMm: tapeMm, showStarters: false) { n in try? TemplateStore().delete(n); templates = TemplateStore().names() }
            }.padding(.horizontal, 10).padding(.bottom, 16)
        }
    }

    private func labels(_ all: [Kept]) -> some View {
        let found = search.isEmpty ? all : all.filter { $0.matches(search) }
        let pinned = found.filter { $0.isPinned == true }
        let days = Self.byDay(found.filter { $0.isPinned != true })
        return ScrollViewReader { reader in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !pinned.isEmpty { header("Pinned", "pin.fill"); ForEach(pinned) { tile($0) } }
                    ForEach(days, id: \.0) { day, l in
                        header(day)
                        ForEach(l) { tile($0) }
                    }
                    if found.isEmpty { Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.top, 40).accessibilityLabel("Nothing found") }
                    if search.isEmpty, !library.deleted.isEmpty { deleted }
                }.padding(.horizontal, 10).padding(.bottom, 16)
            }.onChange(of: doc.openID) { _, id in withAnimation { reader.scrollTo(id) } }
        }
    }

    private func tile(_ k: Kept) -> some View {
        KeptTile(kept: k, tapeMm: tapeMm, isOpen: k.id == doc.openID, isRenaming: Binding(get: { renaming == k.id }, set: { renaming = $0 ? k.id : nil }),
                 open: { doc.open(k) }, rename: { doc.rename(k, $0) }, pin: { withAnimation(.snappy) { library.update(k.id) { $0.isPinned = $0.isPinned == true ? nil : true } } },
                 delete: { withAnimation(.snappy) { doc.delete(k) } }, saveFile: { doc.open(k); doc.save() })
            .contextMenu {
                Button("Rename") { renaming = k.id }
                Button(k.isPinned == true ? "Unpin" : "Pin") { library.update(k.id) { $0.isPinned = $0.isPinned == true ? nil : true } }
                Button("Duplicate") { doc.duplicate(k) }
                Divider()
                Button("Save As…") { doc.open(k); doc.saveAs() }
                if let u = k.file?.url { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                Divider()
                Button("Delete") { withAnimation(.snappy) { doc.delete(k) } }
            }.id(k.id)
    }

    @ViewBuilder private var deleted: some View {
        Button { withAnimation(.snappy) { showDeleted.toggle() } } label: {
            HStack { header("Deleted", "trash"); Spacer(); Image(systemName: showDeleted ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary).padding(.top, 12).padding(.trailing, 8) }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        if showDeleted {
            ForEach(library.deleted) { k in
                GalleryTile(title: k.title, design: k.content.design, values: k.firstValues, tapeMm: tapeMm) { withAnimation(.snappy) { doc.undelete(k) } }
                    .opacity(0.6).overlay(alignment: .trailing) { Image(systemName: "arrow.uturn.backward.circle.fill").font(.title3).foregroundStyle(Color.accentColor).padding(.trailing, 6).allowsHitTesting(false) }
                    .help("Put back").accessibilityHint("Put back")
            }
        }
    }

    private func header(_ title: String, _ symbol: String? = nil) -> some View {
        HStack(spacing: 4) { if let symbol { Image(systemName: symbol) }; Text(title) }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 12)
    }

    static func byDay(_ l: [Kept], now: Date = Date()) -> [(String, [Kept])] {
        var out: [(String, [Kept])] = []
        let c = Calendar.current, today = c.startOfDay(for: now)
        for k in l {
            let days = c.dateComponents([.day], from: c.startOfDay(for: k.lastUsed), to: today).day ?? 0
            let t = days <= 0 ? "Today" : days == 1 ? "Yesterday" : days < 7 ? "This week" : k.lastUsed.formatted(.dateTime.month(.wide).year())
            if out.last?.0 == t { out[out.count - 1].1.append(k) } else { out.append((t, [k])) }
        }
        return out
    }
}

extension Kept {
    var firstValues: [String: String] { content.firstValues }
}
extension Kept.Content {
    /// For the picture; a set with nothing typed shows its sample.
    var firstValues: [String: String] {
        let v = rows.first?.values ?? [:]
        return Dictionary(design.fields.map { ($0, isBlank ? sample?[$0] ?? "Abc" : v[$0] ?? "") }, uniquingKeysWith: { a, _ in a }).merging(v) { a, _ in a }
    }
}

/// One set in the sidebar. The name of the open one can be changed by clicking it.
struct KeptTile: View {
    let kept: Kept
    let tapeMm: Int
    let isOpen: Bool
    @Binding var isRenaming: Bool
    let open: () -> Void, rename: (String) -> Void, pin: () -> Void, delete: () -> Void, saveFile: () -> Void
    @State private var isHovered = false
    @State private var name = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let l = try? kept.content.design.filled(with: kept.firstValues), case .success(let r) = RenderCache.render(l, tapeMm, .strip) {
                TapeImage(label: r, height: 32).opacity(kept.content.isBlank ? 0.45 : 1)
            } else { Image(systemName: "tag").foregroundStyle(.secondary).frame(height: 32) }
            HStack(spacing: 5) {
                if isRenaming {
                    TextField("Name", text: $name).textFieldStyle(.plain).focused($isTyping)
                        .onAppear { name = kept.title; Task { isTyping = true } }
                        .onSubmit { rename(name); isRenaming = false }
                        .onExitCommand { isRenaming = false }
                        .onChange(of: isTyping) { old, now in if old, !now, isRenaming { rename(name); isRenaming = false } }
                } else {
                    Text(kept.title.isEmpty ? "Labels" : kept.title).lineLimit(1).truncationMode(.tail).foregroundStyle(isOpen ? .primary : .secondary)
                        .onTapGesture { if isOpen { isRenaming = true } else { open() } }
                }
                Spacer(minLength: 0)
                if let f = kept.file {
                    // An arrow when the file is behind; clicking saves it.
                    Button(action: saveFile) { Image(systemName: kept.isFileOld ? "arrow.down.doc" : "doc.fill") }.buttonStyle(.plain).foregroundStyle(kept.isFileOld ? Color.accentColor : .secondary)
                        .help(f.path).accessibilityLabel(kept.isFileOld ? "Save to file" : "Saved to file")
                }
                if kept.content.rows.count > 1 { Text("\(kept.content.rows.count)").foregroundStyle(.secondary).monospacedDigit() }
            }.font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(isOpen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(isHovered ? 0.08 : 0)))
        .contentShape(Rectangle()).onTapGesture(perform: open)
        .overlay(alignment: .topTrailing) {
            if isHovered, !isRenaming {
                HStack(spacing: 2) {
                    small(kept.isPinned == true ? "Unpin" : "Pin", kept.isPinned == true ? "pin.slash.fill" : "pin.fill", pin)
                    small("Delete", "trash.fill", delete)
                }.padding(3).background(Capsule().fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 2)).padding(5)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(kept.title).accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton).accessibilityAction { open() }
    }
    private func small(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11)).frame(width: 22, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(title).accessibilityLabel(title)
    }
}

/// Designs as pictures of the tape. Clicking one keeps the words.
struct DesignTiles: View {
    @ObservedObject var doc: Document
    let templates: [String]
    let tapeMm: Int
    var showStarters = true
    var remove: ((String) -> Void)?
    private static let starters = Starter.all()

    var body: some View {
        if showStarters { ForEach(Self.starters) { s in GalleryTile(title: s.title, design: s.design, values: s.sample, tapeMm: tapeMm) { doc.open(s) } } }
        ForEach(templates, id: \.self) { n in
            if let d = try? TemplateStore().load(n) {
                GalleryTile(title: n, design: d, values: Dictionary(d.fields.map { ($0, "Abc") }, uniquingKeysWith: { a, _ in a }), tapeMm: tapeMm) { doc.open(template: d) }
                    .contextMenu { if let remove { Button("Move to Trash") { remove(n) } } }
            }
        }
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
                if let title { Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(isHovered ? 0.08 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { h in withAnimation(.snappy(duration: 0.15)) { isHovered = h } }
        .accessibilityLabel(title ?? values.values.sorted().joined(separator: ", "))
    }
}

/// How these labels were before, as pictures.
struct VersionsButton: View {
    @ObservedObject var doc: Document
    @ObservedObject var library: Library
    let tapeMm: Int
    @State private var isShown = false

    var body: some View {
        let l = doc.versions
        IconButton(title: "Earlier versions", symbol: "clock.arrow.circlepath", isEnabled: !l.isEmpty) { isShown = true }
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(l, id: \.date) { v in
                            HStack(spacing: 6) {
                                GalleryTile(title: caption(v), design: v.content.design, values: v.content.firstValues, tapeMm: tapeMm) { isShown = false; doc.goBack(to: v) }
                                if v.isPrinted == true { Image(systemName: "printer.fill").foregroundStyle(.secondary).help("Printed").accessibilityLabel("Printed") }
                            }
                        }
                    }.padding(12)
                }.frame(width: 280).frame(maxHeight: 420)
            }
    }
    private func caption(_ v: Kept.Version) -> String {
        let n = v.content.rows.count
        return v.date.formatted(.relative(presentation: .named)) + (n > 1 ? "  ·  \(n)" : "")
    }
}
