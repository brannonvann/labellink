import AppKit
import LabelCore

/// The labels in the sidebar. Changes are in memory at once and on disk a moment later.
@MainActor final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var all: [UUID: Kept] = [:]
    /// Something couldn't be written. It's tried again with the next change.
    @Published private(set) var problem: String?
    let store: LabelLibrary
    private var unsaved: Set<UUID> = []
    private var writing: Task<Void, Never>?
    private var watch: DispatchSourceFileSystemObject?

    init(_ store: LabelLibrary = LabelLibrary()) {
        self.store = store
        for k in store.load() { all[k.id] = k }
        for k in all.values { if let d = k.deleted, d.timeIntervalSinceNow < -LabelLibrary.trashDays * 86400 { forget(k.id) } }
        // AI tools add labels from outside the app.
        let fd = Darwin.open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        w.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.addNew() } }
        w.setCancelHandler { close(fd) }
        w.resume()
        watch = w
    }

    private func addNew() { for id in store.ids() where all[id] == nil { if let k = store.read(id) { all[id] = k } } }

    subscript(_ id: UUID) -> Kept? { all[id] }
    /// Pinned ones first, then the ones used last.
    var list: [Kept] { all.values.filter { $0.deleted == nil }.sorted { ($0.isPinned == true ? 1 : 0, $0.lastUsed) > ($1.isPinned == true ? 1 : 0, $1.lastUsed) } }
    var deleted: [Kept] { all.values.filter { $0.deleted != nil }.sorted { $0.deleted! > $1.deleted! } }

    func put(_ k: Kept) {
        all[k.id] = k
        unsaved.insert(k.id)
        writing?.cancel()
        writing = Task { await pause(0.4); if !Task.isCancelled { flush() } }
    }
    func update(_ id: UUID, _ f: (inout Kept) -> Void) { if var k = all[id] { f(&k); put(k) } }
    func flush() {
        for id in unsaved {
            guard let k = all[id] else { unsaved.remove(id); continue }
            do { try store.save(k); unsaved.remove(id); if problem != nil { problem = nil } } catch { problem = "Your labels couldn't be saved. \(error.localizedDescription)" }
        }
    }
    /// For good. Only for sets with nothing in them, and long after deleting.
    func forget(_ id: UUID) { all[id] = nil; unsaved.remove(id); try? store.remove(id) }

    /// Labels printed by an AI tool, a shortcut or the command line. The same labels again only move up.
    func addPrinted(_ sets: [Recent]) {
        for s in sets where !s.isWiFi {
            var c = Kept.Content(s)
            c.design = store.adoptingPictures(c.design)
            if var k = list.first(where: { $0.content.hasSameLabels(as: c) }) { k.printed = Date(); put(k); continue }
            var k = Kept(content: c)
            k.printed = k.modified
            k.keepVersion(printed: true)
            put(k)
        }
    }
}
