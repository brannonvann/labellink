import XCTest
@testable import LabelCore

final class LibraryTests: XCTestCase {
    private var support: URL!
    private var library: LabelLibrary { LabelLibrary(directory: support.appendingPathComponent("Labels")) }
    override func setUp() { support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: support) }

    private func content(_ t: [String]) -> Kept.Content { .init(design: LabelSpec([.text("{{Text}}")]), rows: t.map { .init(values: ["Text": $0], copies: 1) }) }

    func testMovesInWhatEarlierVersionsKept() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let open = Recent(design: LabelSpec([.text("{{Text}}")]), rows: [.init(values: ["Text": "Open"], copies: 2)])
        let old = (0..<3).map { Recent(design: LabelSpec([.text("{{Text}}")]), rows: [.init(values: ["Text": "\($0)"], copies: 1)]) }
        let draft = try JSONEncoder().encode([open])
        try draft.write(to: support.appendingPathComponent("draft.json"))
        try JSONEncoder().encode(old + [open]).write(to: support.appendingPathComponent("recent.json"))
        let l = library.load()
        XCTAssertEqual(l.count, 4)
        XCTAssertEqual(l.max { $0.modified < $1.modified }?.content.rows, open.rows)
        XCTAssertEqual(l.filter { $0.printed != nil }.count, 3)
        XCTAssertEqual(library.load().count, 4, "only once")
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("draft.json")), draft, "the old file stays")
    }

    func testRoundTripIsPrivate() throws {
        var k = Kept(name: "Spices", content: content(["Salt", "Pepper"]))
        k.keepVersion(printed: true)
        try library.save(k)
        XCTAssertEqual(library.read(k.id), k)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: library.directory.appendingPathComponent(k.id.uuidString + ".json").path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try library.find("spices").id, k.id); XCTAssertEqual(try library.find("pepper").id, k.id); XCTAssertEqual(try library.find(k.shortID).id, k.id)
        XCTAssertThrowsError(try library.find("basil"))
        // A damaged file doesn't take the others with it.
        try Data("x".utf8).write(to: library.directory.appendingPathComponent(UUID().uuidString + ".json"))
        XCTAssertEqual(library.load().count, 1)
    }

    func testWiFiPasswordsStayOffTheDisk() throws {
        let wifi = Starter.all().first { $0.title == "Wi-Fi" }!.design
        var k = Kept(content: .init(design: wifi, rows: [.init(values: ["Network": "Home", "Password": "s3cret;x"], copies: 1)]))
        k.keepVersion()
        let fixed = Kept(content: .init(design: LabelSpec([.qr(#"WIFI:T:WPA;S:Home;P:s3cret\;x;;"#), .text("s3cret;x")]), rows: []))
        for k in [k, fixed] {
            try library.save(k)
            let text = try String(contentsOf: library.directory.appendingPathComponent(k.id.uuidString + ".json"), encoding: .utf8)
            XCTAssertFalse(text.contains("s3cret"), text); XCTAssertTrue(text.contains("Home"))
        }
    }

    func testTitlesAndVersions() {
        XCTAssertEqual(content(["110", "111", "112"]).title, "110 … 112")
        XCTAssertEqual(content(["Salt", "Pepper"]).title, "Salt, Pepper")
        XCTAssertEqual(Kept.Content(design: LabelSpec([.qr("{{Code}}"), .text("{{Name}}")]), rows: [.init(values: ["Code": "B-1", "Name": "Bolts"], copies: 1)]).title, "Bolts")
        var k = Kept(content: content(["A"]))
        k.keepVersion(); k.keepVersion(printed: true); k.keepVersion()
        XCTAssertEqual(k.versions?.count, 1); XCTAssertEqual(k.versions?[0].isPrinted, true)
        for i in 0..<50 { k.content = content(["\(i)"]); k.keepVersion() }
        XCTAssertEqual(k.versions?.count, Kept.maxVersions)
        k.content = content([]); k.keepVersion()
        XCTAssertEqual(k.versions?.last?.content.title, "49", "an empty set isn't a version")
    }

    func testFinishedLabelsBecomeSets() throws {
        func bin(_ c: String, _ t: String) -> LabelSpec { LabelSpec([.qr(c), .text(t)]) }
        let labels = [bin("1", "Bolts"), bin("2", "Nuts"), LabelSpec([.text("Alone")])]
        let s = Recent.sets(from: labels)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].rows.map(\.values), [["QR code": "1", "Text": "Bolts"], ["QR code": "2", "Text": "Nuts"]])
        XCTAssertEqual(try s.flatMap { try Batch.merge($0.design, rows: $0.rows.map(\.values)) }, labels)
        let same = Recent.sets(from: [bin("A1", "A1"), bin("A2", "A2")])
        XCTAssertEqual(same[0].design.fields.count, 1); XCTAssertEqual(same[0].rows.count, 2)
        var flag = LabelSpec([.text("TV")]); flag.shape = .flag; flag.cableMm = 4
        let f = Recent.sets(from: [flag])[0]
        XCTAssertEqual(try Batch.merge(f.design, rows: f.rows.map(\.values))[0].cableMm, 4)
    }

    func testFilesAreFoundAfterMoving() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let a = support.appendingPathComponent("a.labels"), b = support.appendingPathComponent("b.labels")
        try Data("x".utf8).write(to: a)
        let f = Kept.File(a)
        try FileManager.default.moveItem(at: a, to: b)
        XCTAssertEqual(f.url?.lastPathComponent, "b.labels")
        try FileManager.default.removeItem(at: b)
        XCTAssertNil(f.url)
    }

    func testPicturesAreCopied() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let p = support.appendingPathComponent("logo.png"); try Data("png".utf8).write(to: p)
        let c = try library.adopt(p)
        try FileManager.default.removeItem(at: p)
        XCTAssertEqual(try Data(contentsOf: c), Data("png".utf8)); XCTAssertEqual(try library.adopt(c), c)
    }
}
