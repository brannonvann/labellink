import XCTest
@testable import LabelCore
@testable import LabelLinkApp

@MainActor final class DocumentTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func make() -> Document { Document(library: Library(LabelLibrary(directory: dir.appendingPathComponent("Labels")))) }
    private func type(_ d: Document, _ t: [String]) { d.rows = t.map { LabelRow(values: ["Text": $0]) }; d.flush() }
    private func texts(_ d: Document) -> [String] { d.usedRows.map { $0.values["Text"] ?? "" } }
    private func onDisk() -> [Kept] { LabelLibrary(directory: dir.appendingPathComponent("Labels")).load() }

    func testKeepsByItselfAndComesBack() async throws {
        let d = make()
        XCTAssertTrue(onDisk().isEmpty)
        d.rows[0].values["Text"] = "S"
        // Without any help: noticed and written a moment later.
        for _ in 0..<40 where onDisk().isEmpty { try await Task.sleep(for: .seconds(0.05)) }
        XCTAssertEqual(onDisk().map(\.title), ["S"])
        type(d, ["Salt", "Pepper"])
        let again = make(); again.openLast()
        XCTAssertEqual(texts(again), ["Salt", "Pepper"]); XCTAssertEqual(again.openID, d.openID)
        XCTAssertTrue(again.undos.isEmpty)
        again.flush()
        XCTAssertEqual(onDisk().count, 1); XCTAssertNil(onDisk()[0].versions, "opening changes nothing")
    }

    func testNewNeverReplacesWhatWasOpen() throws {
        let d = make()
        type(d, ["Salt", "Pepper"])
        let first = d.openID
        d.startNew()
        XCTAssertNotEqual(d.openID, first); XCTAssertEqual(texts(d), [])
        d.startNew(Starter.named("Food")!); d.flush()
        XCTAssertEqual(d.library.list.count, 1, "an empty set isn't kept")
        type(d, ["Soup"])
        XCTAssertEqual(d.library.list.count, 2)
        d.open(d.library[first]!)
        XCTAssertEqual(texts(d), ["Salt", "Pepper"])
        XCTAssertFalse(d.undos.isEmpty, "undo survives a look at other labels")
        // A table and a next set are sets of their own.
        d.fill(try Imported(text: "Item\tShelf\nBolts\tA1\nNuts\tA2")); d.flush()
        XCTAssertEqual(d.library.list.count, 3); XCTAssertEqual(d.library[first]?.content.title, "Salt, Pepper")
        XCTAssertEqual(d.library[d.openID]?.content.rows[0].values["Shelf"], "A1", "columns that aren't on the label are kept")
        d.startNew(); type(d, ["110", "111", "112"]); d.openNextSet(); d.flush()
        XCTAssertEqual(Set(d.library.list.map(\.title)).intersection(["110 … 112", "113 … 115"]).count, 2)
    }

    func testDesignsStartNewSets() {
        let d = make()
        type(d, ["Salt", "Pepper"])
        let first = d.openID, before = d.library[first]
        for s in Starter.all() { d.startNew(s); d.flush(); XCTAssertEqual(d.design, s.design); XCTAssertTrue(d.undos.isEmpty) }
        XCTAssertEqual(d.library.list, [before!], "looking at designs changes and keeps nothing")
        d.startNew(Starter.named("Tab")!)
        type(d, ["2026"])
        XCTAssertEqual(d.library.list.count, 2); XCTAssertEqual(d.library[d.openID]?.content.design.shape, .tab); XCTAssertEqual(d.library[first], before)
        // In the style panel, a design is for the open set and keeps its words.
        d.open(Starter.named("Cable")!); d.flush()
        XCTAssertEqual(texts(d), ["2026"]); XCTAssertEqual(d.library.list.count, 2)
    }

    func testGoingBackAfterClearing() {
        let d = make()
        type(d, ["Salt", "Pepper", "Basil"])
        type(d, [""])
        XCTAssertEqual(d.versions.first?.content.title, "Salt, Pepper, Basil")
        d.goBack(to: d.versions[0])
        XCTAssertEqual(texts(d), ["Salt", "Pepper", "Basil"])
        d.undo(); XCTAssertEqual(texts(d), [])
        d.redo(); XCTAssertEqual(texts(d), ["Salt", "Pepper", "Basil"])
    }

    func testPrintedLabelsStayWithinReach() {
        let d = make()
        type(d, ["Salt"]); d.remember()
        type(d, ["Pepper"]); d.remember()
        XCTAssertEqual(d.versions.map(\.content.title), ["Salt"]); XCTAssertEqual(d.versions[0].isPrinted, true)
    }

    func testDeleteAndUndo() {
        let d = make()
        type(d, ["Salt"]); let salt = d.library[d.openID]!
        d.startNew(); type(d, ["Pepper"])
        d.delete(d.library[d.openID]!)
        XCTAssertEqual(d.openID, salt.id); XCTAssertEqual(d.library.deleted.map(\.title), ["Pepper"])
        d.undelete(d.library.deleted[0])
        XCTAssertEqual(texts(d), ["Pepper"]); XCTAssertEqual(d.library.list.count, 2)
        for k in d.library.list { d.delete(k) }
        XCTAssertEqual(texts(d), []); XCTAssertEqual(d.library.deleted.count, 2); XCTAssertTrue(d.library.list.isEmpty)
        d.library.flush(); XCTAssertEqual(onDisk().count, 2)
    }

    /// A row drawn before the delete still puts the set back when it's clicked.
    func testOpeningAlwaysPutsBack() throws {
        let d = make(); type(d, ["Salt"])
        let old = d.library[d.openID]!
        d.delete(old); d.open(old)
        XCTAssertNil(d.library[old.id]?.deleted); XCTAssertEqual(d.openID, old.id)
    }

    func testTypingStartsAtTheFirstWords() {
        let d = make()
        for (name, field) in [("Breaker", "Number"), ("Bin", "Text"), ("Name tag", "Name"), ("Cable", "Text")] {
            d.startNew(Starter.named(name)!); XCTAssertEqual(d.firstField, field, name)
        }
    }

    func testNamePinAndDuplicate() {
        let d = make()
        type(d, ["Salt"]); let id = d.openID
        d.rename(d.library[id]!, " Spices "); d.library.update(id) { $0.isPinned = true }
        d.duplicate(d.library[id]!)
        XCTAssertNotEqual(d.openID, id); XCTAssertEqual(d.library[d.openID]?.title, "Spices 2")
        type(d, ["Pepper"])
        XCTAssertEqual(d.library[id]?.content.title, "Salt"); XCTAssertEqual(d.library.list.first?.id, id)
        d.rename(d.library[id]!, ""); XCTAssertEqual(d.library[id]?.title, "Salt")
    }

    func testFiles() throws {
        let d = make()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("Spices.labels")
        try LabelFile.data(Recent(design: LabelSpec([.text("{{Text}}")]), rows: [.init(values: ["Text": "Salt"], copies: 1)])).write(to: u)
        type(d, ["Mine"])
        XCTAssertTrue(d.drop([u]))
        let id = d.openID
        XCTAssertEqual(d.library[id]?.title, "Spices"); XCTAssertEqual(d.library.list.count, 2)
        type(d, ["Salt", "Pepper"])
        XCTAssertEqual(d.library[id]?.isFileOld, true); XCTAssertEqual(try LabelFile.read(u).rows.count, 1, "the file waits for Save")
        d.save()
        XCTAssertEqual(d.library[id]?.isFileOld, false); XCTAssertEqual(try LabelFile.read(u).rows.count, 2)
        // Opened again, it's the same set.
        d.startNew(); XCTAssertTrue(d.drop([u])); XCTAssertEqual(d.openID, id)
        // Changed elsewhere: the file's labels show, and the ones from here stay within reach.
        try LabelFile.data(Recent(design: LabelSpec([.text("{{Text}}")]), rows: [.init(values: ["Text": "Basil"], copies: 1)])).write(to: u)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: u.path)
        XCTAssertTrue(d.drop([u])); XCTAssertEqual(d.openID, id); XCTAssertEqual(texts(d), ["Basil"])
        XCTAssertTrue(d.versions.contains { $0.content.title == "Salt, Pepper" })
        // Deleted: nothing is lost here.
        try FileManager.default.removeItem(at: u)
        XCTAssertNil(d.library[id]?.file?.url); XCTAssertEqual(texts(d), ["Basil"])
    }

    func testLabelsFromOutsideShowUp() async throws {
        let d = make(); type(d, ["Mine"])
        try d.library.store.save(Kept(name: "From an AI", content: .init(design: LabelSpec([.text("{{Text}}")]), rows: [.init(values: ["Text": "A"], copies: 1)])))
        for _ in 0..<40 where d.library.list.count < 2 { try await Task.sleep(for: .seconds(0.05)) }
        XCTAssertEqual(d.library.list.count, 2); XCTAssertEqual(texts(d), ["Mine"])
    }

    func testManySetsAreQuick() {
        let l = LabelLibrary(directory: dir.appendingPathComponent("Labels"))
        for i in 0..<500 { try? l.save(Kept(content: .init(design: LabelSpec([.text("{{Text}}")]), rows: (0..<20).map { .init(values: ["Text": "Set \(i) label \($0)"], copies: 1) }))) }
        let t = Date(), d = make()
        XCTAssertEqual(d.library.list.count, 500); XCTAssertEqual(d.library.list.filter { $0.matches("set 499") }.count, 1)
        let took = Date().timeIntervalSince(t)
        print("500 sets: \(took) s")
        // Roomy, for slow test machines without optimisation.
        XCTAssertLessThan(took, 20)
    }
}
