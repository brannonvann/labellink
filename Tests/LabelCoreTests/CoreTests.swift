import CoreGraphics
import Foundation
import Vision
import XCTest
@testable import LabelCore

final class ProtocolTests: XCTestCase {
    func testKnownFrames() {
        XCTAssertEqual(LWProtocol.requestStatus, [0x1B, 0x7B, 5, 0x51, 0, 0, 0x51, 0x7D])
        XCTAssertEqual(LWProtocol.endJob, [0x1B, 0x7B, 3, 0x40, 0x40, 0x7D])
        XCTAssertEqual(LWProtocol.feed(cut: true), [0x1B, 0x7B, 4, 0x2B, 1, 0x2C, 0x7D])
        XCTAssertEqual(LWProtocol.frame("D", [5]), [0x1B, 0x7B, 4, 0x44, 5, 0x49, 0x7D])
        XCTAssertEqual(LWProtocol.frame("{", [0, 0, 0x53, 0x54]), [0x1B, 0x7B, 7, 0x7B, 0, 0, 0x53, 0x54, 0x22, 0x7D])
    }

    func testPageSendsRightEdgeFirst() {
        var b = Bitmap(width: 3, height: 9)
        b[2, 0] = true; b[0, 8] = true
        let p = LWProtocol.page(b)
        let head: [UInt8] = [0x1B, 0x2E, 0, 0, 0, 1, 9, 0]
        var expected: [UInt8] = LWProtocol.frame("L", [3, 0, 0, 0])
        expected += LWProtocol.frame("T", [0, 0])
        let columns: [[UInt8]] = [[0x80, 0], [0, 0], [0, 0x80]]
        for c in columns { expected += head; expected += c }
        expected.append(0x0C)
        XCTAssertEqual(p, expected)
    }

    func testCutterBytes() {
        func cut(_ m: CutMode, _ trim: Bool = false) -> [UInt8] { Array(LWProtocol.jobSetup(cut: m, density: 0, trimLead: trim)[20..<24]) }
        XCTAssertEqual(cut(.each), [0, 1, 1, 1]); XCTAssertEqual(cut(.end), [0, 0, 1, 1])
        XCTAssertEqual(cut(.each, true), [1, 1, 1, 1]); XCTAssertEqual(cut(.none), [0, 0, 0, 0])
    }

    func testDroppingBlankEnd() {
        var b = Bitmap(width: 10, height: 2); b[4, 1] = true
        XCTAssertEqual(b.droppingBlankEnd(atMost: 3, minimum: 1).width, 7)
        XCTAssertEqual(b.droppingBlankEnd(atMost: 9, minimum: 1).width, 5)
        XCTAssertEqual(b.droppingBlankEnd(atMost: 9, minimum: 8).width, 8)
    }

    func testStatusFromRealPrinter() throws {
        // Captured from an LW-600P over Bluetooth, idle with a 12 mm cartridge.
        let raw = Array("@BDC ST\r\nST:00;ER:00;WR:00;RV:00;TW:03;TR:00;CT:00;OP:00;EI:00;".utf8) + [0xFF]
        XCTAssertEqual(raw.count, 64)
        let s = try XCTUnwrap(PrinterStatus.parseLast(in: raw))
        XCTAssertEqual(s.tapeMm, 12); XCTAssertTrue(s.isReady); XCTAssertNil(s.error)
        XCTAssertNil(PrinterStatus.parseLast(in: Array(raw.dropLast())))
        let open = Array("@BDC ST\r\nST:02;ER:21;TW:00;".utf8) + [0xFF]
        let both = try XCTUnwrap(PrinterStatus.parseLast(in: raw + open))
        XCTAssertEqual(both.error, "cover open"); XCTAssertFalse(both.isReady); XCTAssertTrue(both.isBusy)
    }
}

final class RenderTests: XCTestCase {
    func render(_ e: [Element], tape: Int = 12, _ change: (inout LabelSpec) -> Void = { _ in }) throws -> RenderedLabel {
        var s = LabelSpec(e); change(&s); return try Renderer.render(s, tapeMm: tape)
    }

    /// Reads codes back the way a phone would, from the preview picture.
    func decode(_ l: RenderedLabel) throws -> [String] {
        let img = try XCTUnwrap(l.previewImage(scale: 4)), pad = 80
        let ctx = CGContext(data: nil, width: img.width + 2 * pad, height: img.height + 2 * pad, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.draw(img, in: CGRect(x: pad, y: pad, width: img.width, height: img.height))
        let r = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: ctx.makeImage()!).perform([r])
        return (r.results ?? []).compactMap(\.payloadStringValue)
    }

    func testTextFillsEveryTape() throws {
        for (mm, dots) in [(6, 36), (9, 54), (12, 72), (18, 108), (24, 128)] {
            let l = try render([.text("Hg")], tape: mm)
            XCTAssertEqual(l.bitmap.height, dots); XCTAssertFalse(l.bitmap.isBlank)
        }
        XCTAssertThrowsError(try render([.text("x")], tape: 36))
    }

    func testFixedLengthShrinksText() throws {
        let l = try render([.text("A fairly long label text")]) { $0.lengthMm = 40 }
        XCTAssertEqual(l.lengthMm, 40, accuracy: 0.2)
        XCTAssertThrowsError(try render([.qr("x"), .qr("y")]) { $0.lengthMm = 12 })
    }

    func testQuarterTurns() {
        var b = Bitmap(width: 3, height: 2); b[0, 0] = true
        XCTAssertTrue(b.rotated(quarterTurns: 1)[1, 0])
        XCTAssertTrue(b.rotated(quarterTurns: 2)[2, 1])
        XCTAssertTrue(b.rotated(quarterTurns: 3)[0, 2])
        XCTAssertEqual(b.rotated(quarterTurns: 1).rotated(quarterTurns: 3), b)
    }

    func testQRScans() throws {
        XCTAssertEqual(try decode(render([.qr("https://example.com/box/42")], tape: 24)), ["https://example.com/box/42"])
        XCTAssertEqual(try decode(render([.qr("BOX-42"), .text("Box 42")], tape: 12)), ["BOX-42"])
    }

    func testBarcodesScan() throws {
        let cases: [(Barcode.Symbology, String, String)] = [
            (.code128, "ASSET-0042", "ASSET-0042"), (.code39, "ABC-123", "ABC-123"), (.ean13, "4006381333931", "4006381333931"),
            (.ean8, "9638507", "96385074"), (.upca, "03600029145", "0036000291452"), (.itf, "12345678", "12345678"),
        ]
        for (kind, data, expected) in cases {
            XCTAssertEqual(try decode(render([.barcode(data, kind)], tape: 24)), [expected], "\(kind)")
        }
        XCTAssertThrowsError(try render([.barcode("4006381333932", .ean13)]))
    }

    func testFlagRepeatsContentUnmirrored() throws {
        var single = LabelSpec([.text("eth0")]); single.marginMm = 0
        let one = try Renderer.render(single, tapeMm: 12, placement: .strip)
        let flag = try render([.text("eth0")]) { $0.marginMm = 0; $0.flagWrapMm = 20 }
        let w = one.bitmap.width, wrap = Tape.dots(fromMm: 20)
        XCTAssertEqual(flag.bitmap.width, 2 * w + wrap)
        for x in 0..<w { for y in 0..<72 where flag.bitmap[x, y] != flag.bitmap[x + w + wrap, y] { return XCTFail("copies differ") } }
    }

    func testBordersStacksImagesAndSideways() throws {
        for b in LabelSpec.Border.allCases { XCTAssertFalse(try render([.text("Hi")]) { $0.border = b }.bitmap.isBlank) }
        var stack = Element(type: .stack); stack.elements = [.text("Top"), .text("Bottom")]
        var side = Element.text("SIDE"); side.rotate = 90
        var img = Element(type: .image)
        img.imageBase64 = Bitmap.png(try render([.text("logo")]).previewImage()!)!.base64EncodedString()
        XCTAssertFalse(try render([stack, side, img]).bitmap.isBlank)
        XCTAssertThrowsError(try render([.text("  ")]))
    }
}

final class PlanTests: XCTestCase {
    /// Blank columns at the left and right end.
    func ends(_ b: Bitmap) -> (Int, Int) {
        func blank(_ x: Int) -> Bool { !(0..<b.height).contains { b[x, $0] } }
        return ((0..<b.width).prefix { blank($0) }.count, (0..<b.width).reversed().prefix { blank($0) }.count)
    }
    func plan(_ texts: [String], cut: CutMode = .each, lead: Lead? = nil, continuing: Bool = false, _ f: (inout LabelSpec) -> Void = { _ in }) throws -> PrintPlan {
        var j = PrintJob(labels: texts.map { var s = LabelSpec([.text($0)]); f(&s); return s }, cut: cut)
        j.lead = lead
        return try PrintPlan(j, tapeMm: 12, continuing: continuing)
    }

    func testFirstLabelCountsTheLead() throws {
        let p = try plan(["Kitchen", "Kitchen"])
        let (l, r) = ends(p.pieces[0].bitmap)
        XCTAssertGreaterThanOrEqual(r, Tape.leadDots); XCTAssertLessThanOrEqual(abs(l - r), 6)
        XCTAssertEqual(p.pages[0].width, p.pieces[0].bitmap.width - Tape.leadDots)
        XCTAssertLessThan(p.pieces[1].bitmap.width, p.pieces[0].bitmap.width)
        XCTAssertEqual(try plan(["Kitchen"], continuing: true).pieces[0].bitmap, p.pieces[1].bitmap)
        XCTAssertLessThan(try plan(["Kitchen"], lead: .right).tapeUsedMm, try plan(["Kitchen"]).tapeUsedMm)
    }

    func testLeadStaysOnTheRightWhenTurned() throws {
        for change in [{ (s: inout LabelSpec) in s.rotate180 = true }, { s in s.mirror = true }, { s in s.rotate180 = true; s.mirror = true }] {
            let p = try plan(["Kitchen"], lead: .right, change)
            XCTAssertGreaterThanOrEqual(ends(p.pieces[0].bitmap).1, Tape.leadDots)
            XCTAssertEqual(p.pages[0].width, p.pieces[0].bitmap.width - Tape.leadDots)
        }
    }

    func testFixedLengthIncludesTheLead() throws {
        let p = try plan(["Hi", "Hi"]) { $0.lengthMm = 40 }
        XCTAssertEqual(p.pieces[0].lengthMm, 40, accuracy: 0.2); XCTAssertEqual(p.pieces[1].lengthMm, 40, accuracy: 0.2)
        XCTAssertEqual(try plan(["Hi"]) { $0.lengthMm = 12 }.pieces[0].warnings.count, 1)
    }

    func testStripPacksTinyLabels() throws {
        let p = try plan(["1", "2", "3"], cut: .strip)
        XCTAssertEqual(p.pages.count, 1); XCTAssertLessThan(p.pieces[0].lengthMm, 30)
        XCTAssertLessThan(p.tapeUsedMm, try plan(["1", "2", "3"]).tapeUsedMm)
        var j = PrintJob(labels: [LabelSpec([.text("x")])], cut: .strip); j.hold = true
        XCTAssertThrowsError(try PrintPlan(j, tapeMm: 12))
        let long = try plan((1...60).map { "Long label number \($0)" }, cut: .strip)
        XCTAssertGreaterThan(long.pages.count, 1); XCTAssertTrue(long.pieces.allSatisfy { $0.lengthMm <= 1000.1 })
    }
}

final class StarterTests: XCTestCase {
    func testStartersPrintOnTheTapesTheyFit() throws {
        for s in Starter.all() {
            XCTAssertEqual(Set(s.sample.keys), Set(s.design.fields), s.title)
            for tape in [12, 18, 24] { XCTAssertEqual(try Renderer.render(s.design.filled(with: s.sample), tapeMm: tape).warnings, [], "\(s.title) \(tape)") }
        }
    }

    func testWiFiCodesAreEscaped() throws {
        let d = Starter.all().first { $0.title == "Wi-Fi" }!.design
        XCTAssertEqual(try d.filled(with: ["Network": "a;b", "Password": #"x:"\"#]).elements[0].data, #"WIFI:T:WPA;S:a\;b;P:x\:\"\\;;"#)
        XCTAssertEqual(try d.filled(with: ["Network": "Cafe", "Password": ""]).elements[0].data, "WIFI:T:nopass;S:Cafe;P:;;")
    }

    func testSymbolsAreSolid() throws {
        for s in Symbols.all {
            XCTAssertFalse(try Renderer.usesEmoji(s), s)
            XCTAssertFalse(try Renderer.render(LabelSpec([.text(s)]), tapeMm: 12).bitmap.isBlank, s)
        }
    }

    func testSeries() throws {
        XCTAssertEqual(try Batch.series(from: "Box 09", count: 3), ["Box 09", "Box 10", "Box 11"])
        XCTAssertThrowsError(try Batch.series(from: "Box", count: 3))
    }

    func testRangesAreRecognised() {
        XCTAssertEqual(Batch.range(in: "Bin 1-20")?.count, 20)
        XCTAssertEqual(Batch.range(in: "Bin 08 to 10"), ["Bin 08", "Bin 09", "Bin 10"])
        XCTAssertEqual(Batch.range(in: "A1–3"), ["A1", "A2", "A3"])
        XCTAssertEqual(Batch.range(in: "110-115")?.last, "115")
        XCTAssertEqual(Batch.range(in: "001-020")?.first, "001")
        XCTAssertEqual(Batch.range(in: "A1-C4")?.count, 12); XCTAssertEqual(Batch.range(in: "Rack A1-B2"), ["Rack A1", "Rack A2", "Rack B1", "Rack B2"])
        XCTAssertEqual(Batch.range(in: "Shelf A-C"), ["Shelf A", "Shelf B", "Shelf C"])
        XCTAssertEqual(Batch.range(in: "Mon-Fri"), ["Mon", "Tue", "Wed", "Thu", "Fri"]); XCTAssertEqual(Batch.range(in: "january to december")?.count, 12)
        XCTAssertEqual(Batch.range(in: "Salt\nPepper\n\nThyme\nDill"), ["Salt", "Pepper", "Thyme", "Dill"])
        XCTAssertEqual(Batch.next(after: ["110", "111", "112"]), ["113", "114", "115"]); XCTAssertEqual(Batch.next(after: ["Box 08", "Box 09"]), ["Box 10", "Box 11"])
        XCTAssertNil(Batch.next(after: ["A", "B"])); XCTAssertNil(Batch.next(after: ["1", "3"])); XCTAssertNil(Batch.next(after: ["7"]))
        for t in ["Kitchen", "T-shirt", "Salt-Pepper", "C4-A1", "A1", "X-ray", "One\nTwo", "Wi-Fi", "555-1234", "12-23-2026", "Bin 20-1", "Size 5", "1.5-2"] { XCTAssertNil(Batch.range(in: t), t) }
    }

    func testRecentsKeepNewestAndSkipWiFi() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/recent.json"), store = RecentStore(url: u)
        defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        for i in 0..<15 { try store.add(Recent(design: LabelSpec([.text("\(i)")]), rows: [])) }
        try store.add(Recent(design: LabelSpec([.text("10")]), rows: []))
        try store.add(Recent(design: LabelSpec([.qr("WIFI:T:WPA;S:x;P:secret;;")]), rows: []))
        XCTAssertEqual(store.load().count, RecentStore.limit); XCTAssertEqual(store.load().first?.design.elements[0].text, "10")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int, 0o600)
    }

    func testPartsCoverTheirInk() throws {
        for change in [{ (_: inout LabelSpec) in }, { s in s.rotate180 = true }, { s in s.mirror = true }, { s in s.lengthMm = 30 }, { s in s.border = .line; s.flagWrapMm = 10 }] {
            var s = LabelSpec([.text("Left"), .qr("x"), .text("R")]); change(&s)
            let r = try Renderer.render(s, tapeMm: 12, placement: .first(.even))
            XCTAssertEqual(r.parts.count, s.flagWrapMm == nil ? 3 : 6)
            for p in r.parts { XCTAssertTrue((p.x..<p.x + p.width).contains { x in (12..<60).contains { r.bitmap[x, $0] } }) }
            if s.border == nil {
                // Nothing is drawn outside the parts.
                for x in 0..<r.bitmap.width where !r.parts.contains(where: { ($0.x..<$0.x + $0.width).contains(x) }) {
                    XCTAssertFalse((0..<72).contains { r.bitmap[x, $0] })
                }
            }
        }
    }
}

final class USBStatusTests: XCTestCase {
    func testCodesAreTheSameAsOverBluetooth() {
        let s = PrinterStatus(usb: [8, 5, 0, 3, 0, 0, 0, 0]); XCTAssertEqual(s?.tapeMm, 12); XCTAssertEqual(s?.isReady, true)
        XCTAssertEqual(PrinterStatus(usb: [8, 0, 0x22, 3])?.isBatteryLow, true); XCTAssertNil(PrinterStatus(usb: [8]))
    }
}

final class ShapeTests: XCTestCase {
    private func label(_ shape: LabelSpec.Shape, _ mm: Double? = nil, _ text: String = "TV") -> LabelSpec { var s = LabelSpec([.text(text)]); s.shape = shape; s.cableMm = mm; return s }

    func testFlagFitsTheCableAndItsHalvesMeet() throws {
        for mm in [4.0, 6, 10] {
            let r = try Renderer.render(label(.flag, mm), tapeMm: 12, placement: .first(.right))
            XCTAssertEqual(r.faces.count, 2)
            let gap = Tape.mm(fromDots: r.faces[1].lowerBound - r.faces[0].upperBound)
            XCTAssertEqual(gap, .pi * mm + 3, accuracy: 0.2)
            // Folded in the middle, the two halves are the same length.
            XCTAssertEqual(r.faces[0].lowerBound, r.bitmap.width - r.faces[1].upperBound, accuracy: 1)
        }
    }
    func testWrapGoesAllTheWayRound() throws {
        for mm in [3.0, 6, 12, 30] {
            for p in [Placement.first(.even), .following, .strip] {
                let r = try Renderer.render(label(.wrap, mm, "Lamp"), tapeMm: 12, placement: p)
                XCTAssertGreaterThanOrEqual(r.lengthMm, .pi * mm + 4.8)
                XCTAssertGreaterThanOrEqual(r.faces.count, 2)
                XCTAssertLessThanOrEqual(r.faces.last!.upperBound, r.bitmap.width - r.leadDots)
            }
        }
        XCTAssertThrowsError(try Renderer.render(label(.wrap, 6, String(repeating: "Living room ", count: 8)), tapeMm: 6))
    }
    func testTabHasEndsToStick() throws {
        let r = try Renderer.render(label(.tab), tapeMm: 12)
        XCTAssertGreaterThan(Tape.mm(fromDots: r.faces[0].lowerBound), 8)
        XCTAssertEqual(r.faces[0].lowerBound, r.bitmap.width - r.faces[1].upperBound, accuracy: 1)
    }
    func testEachRowCanHaveItsOwnCable() throws {
        var q = JobRequest(); q.template = "Cable"; q.rows = [["Text": "TV", "cable_mm": "4"], ["Text": "Lamp", "cable_mm": "10"], ["Text": "Fan"]]; q.cableMm = 8
        XCTAssertEqual(try q.resolve().labels.map(\.cableMm), [4, 10, 8])
        q.rows = [["Text": "TV", "cable_mm": "thick"]]; XCTAssertThrowsError(try q.resolve())
        var t = JobRequest(); t.texts = ["TV"]; t.cableMm = 6
        XCTAssertEqual(try t.resolve().labels[0].shape, .flag)
        // Older designs keep their exact gap.
        var old = LabelSpec([.text("TV")]); old.flagWrapMm = 20
        let r = try Renderer.render(old, tapeMm: 12)
        XCTAssertEqual(Tape.mm(fromDots: r.faces[1].lowerBound - r.faces[0].upperBound), 20, accuracy: 0.2)
    }
}

final class LabelFileTests: XCTestCase {
    func testRoundTripAndPictures() throws {
        let dir = FileManager.default.temporaryDirectory
        let png = dir.appendingPathComponent(UUID().uuidString + ".png"), f = dir.appendingPathComponent(UUID().uuidString + ".labels")
        defer { try? FileManager.default.removeItem(at: png); try? FileManager.default.removeItem(at: f) }
        try XCTUnwrap(Bitmap.png(XCTUnwrap(Renderer.render(LabelSpec([.text("x")]), tapeMm: 12).previewImage(scale: 1)))).write(to: png)
        var pic = Element(type: .image); pic.path = png.path
        let r = Recent(design: LabelSpec([pic, .text("{{Text}}")]), rows: [.init(values: ["Text": "One"], copies: 2), .init(values: ["Text": "Two"], copies: 1)])
        try LabelFile.data(r).write(to: f)
        let back = try LabelFile.read(f)
        XCTAssertEqual(back.rows, r.rows); XCTAssertNil(back.design.elements[0].path); XCTAssertNotNil(back.design.elements[0].imageBase64)
        var q = JobRequest(); q.file = f.path
        XCTAssertEqual(try q.resolve().expanded().count, 3)
        // A file can't point at pictures on the reader's Mac.
        try JSONEncoder().encode(LabelFile.Contents(version: 1, design: r.design, rows: r.rows)).write(to: f)
        XCTAssertThrowsError(try LabelFile.read(f))
        try Data("hello".utf8).write(to: f); XCTAssertThrowsError(try LabelFile.read(f))
    }
}

final class ImportTests: XCTestCase {
    func testRequestsWithRangesFilesAndStarters() throws {
        var r = JobRequest(); r.range = "A1-B2"
        XCTAssertEqual(try r.resolve().labels.compactMap { $0.elements[0].text }, ["A1", "A2", "B1", "B2"])
        r.template = "numbered"
        let l = try r.resolve().labels[3]
        XCTAssertEqual(l.elements[0].data, "B2"); XCTAssertEqual(l.elements[1].text, "B2")
        r.rows = [["Text": "x"]]; XCTAssertThrowsError(try r.resolve())
        r = JobRequest(); r.range = "Kitchen"; XCTAssertThrowsError(try r.resolve())
        // The date is filled in, and can be replaced.
        r = JobRequest(); r.template = "Food"; r.rows = [["Text": "Soup"]]; XCTAssertNoThrow(try r.resolve())
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: u) }
        try Data("Item,Shelf\nBolts,A1\nNuts,A2".utf8).write(to: u)
        r = JobRequest(); r.file = u.path; XCTAssertThrowsError(try r.resolve())
        r.design = LabelSpec([.text("{{Item}} {{Shelf}}")]); XCTAssertEqual(try r.resolve().labels.map { $0.elements[0].text }, ["Bolts A1", "Nuts A2"])
    }

    func testTextIsAListOrATable() throws {
        XCTAssertEqual(try Imported(text: "Salt\nPepper\n\nThyme"), .list(["Salt", "Pepper", "Thyme"]))
        XCTAssertEqual(try Imported(text: "Salt, fine\nPepper"), .list(["Salt, fine", "Pepper"]))
        guard case .table(let t) = try Imported(text: "Name\tShelf\nSalt\tA1\nThyme\tB2") else { return XCTFail("not a table") }
        XCTAssertEqual(t.columns, ["Name", "Shelf"]); XCTAssertEqual(t.rows[1], ["Name": "Thyme", "Shelf": "B2"])
        XCTAssertThrowsError(try Imported(text: " \n"))
    }

    func testExcel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (path, xml) in [
            "xl/sharedStrings.xml": "<sst xmlns='x'><si><t>Item</t></si><si><r><t>Bo</t></r><r><t>lts</t></r></si><si><t>Best before</t></si></sst>",
            "xl/styles.xml": "<styleSheet xmlns='x'><cellXfs><xf numFmtId='0'/><xf numFmtId='14'/></cellXfs></styleSheet>",
            "xl/worksheets/sheet1.xml": "<worksheet xmlns='x'><sheetData><row><c r='A1' t='s'><v>0</v></c><c r='C1' t='s'><v>2</v></c></row><row><c r='A2' t='s'><v>1</v></c><c r='B2'><v>42</v></c><c r='C2' s='1'><v>46379</v></c></row></sheetData></worksheet>",
        ] {
            let u = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: u)
        }
        let p = Process(); p.currentDirectoryURL = dir; p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.arguments = ["-qr", "t.xlsx", "xl"]
        try p.run(); p.waitUntilExit()
        guard case .table(let t) = try Imported(file: dir.appendingPathComponent("t.xlsx")) else { return XCTFail("not a table") }
        XCTAssertEqual(t.columns, ["Item", "Column 2", "Best before"])
        XCTAssertEqual(t.rows[0]["Item"], "Bolts"); XCTAssertEqual(t.rows[0]["Column 2"], "42")
        XCTAssertTrue(t.rows[0]["Best before"]!.contains("2026"), t.rows[0]["Best before"]!)
    }

    func testPhotoOfAList() throws {
        var s = LabelSpec([.text("- Cinnamon\n- Paprika\n- Oregano")]); s.marginMm = 5
        let image = try Renderer.render(s, tapeMm: 24).previewImage(scale: 4)!
        XCTAssertEqual(try TextReader.lines(in: image), ["Cinnamon", "Paprika", "Oregano"])
    }

    func testSymbolSuggestions() {
        XCTAssertEqual(Symbols.suggestion(for: "Freezer meals"), "❄\u{FE0E}"); XCTAssertNil(Symbols.suggestion(for: "Taxes 2026"))
    }
}

final class DragTests: XCTestCase {
    func testDraggingAPartMovesIt() throws {
        for turned in [false, true] {
            var s = LabelSpec([.text("One"), .text("Two"), .text("Three")]); s.rotate180 = turned
            let r = try Renderer.render(s, tapeMm: 12), far = turned ? -1000.0 : 1000
            XCTAssertEqual(r.place(r.parts[0], movedBy: 0), 0); XCTAssertEqual(r.place(r.parts[0], movedBy: far), 2)
            XCTAssertEqual(r.place(r.parts[2], movedBy: -far), 0); XCTAssertEqual(r.place(r.parts[1], movedBy: 0), 1)
        }
    }
}

final class BatchTests: XCTestCase {
    func testCSV() throws {
        let rows = try CSV.parse("name,note\r\n\"Bolt, M4\",\"say \"\"hi\"\"\"\r\n\r\nNut,\r\n")
        XCTAssertEqual(rows, [["name": "Bolt, M4", "note": "say \"hi\""], ["name": "Nut", "note": ""]])
        XCTAssertEqual(try CSV.parse("a\tb\n1\t2"), [["a": "1", "b": "2"]])
        XCTAssertThrowsError(try CSV.parse("a,b"))
    }

    func testMergeSkipsBlankAndRejectsUnknown() throws {
        let t = LabelSpec([.qr("{{code}}"), .text("{{ Name }}")])
        XCTAssertEqual(t.fields, ["code", "Name"])
        let out = try Batch.merge(t, rows: [["name": "A", "code": "1"], ["name": "B", "code": ""]])
        XCTAssertEqual(out[0].elements.count, 2); XCTAssertEqual(out[1].elements, [.text("B")])
        XCTAssertThrowsError(try Batch.merge(t, rows: [["name": "A"]]))
    }

    func testRequestShapes() throws {
        var r = JobRequest(); r.design = LabelSpec([.text("Box {{n}}")]); r.sequence = .init(start: "009", count: 3)
        XCTAssertEqual(try r.resolve().labels.map { $0.elements[0].text }, ["Box 009", "Box 010", "Box 011"])
        r.copies = 100; XCTAssertThrowsError(try r.resolve())
        var t = JobRequest(); t.texts = ["a", "b"]; t.copies = 2
        XCTAssertEqual(try t.resolve().expanded().count, 4)
        XCTAssertThrowsError(try JobRequest().resolve())
        let json = #"{"labels":[{"elements":[{"type":"text","text":"Hi","size_mm":4}],"length_mm":30}],"cut":"end"}"#
        let j = try LabelJSON.decode(JobRequest.self, from: Data(json.utf8)).resolve()
        XCTAssertEqual(j.labels[0].elements[0].sizeMm, 4); XCTAssertEqual(j.labels[0].lengthMm, 30); XCTAssertEqual(j.cut, .end)
    }

    func testImageBase64KeyRoundTrips() throws {
        let j = try LabelJSON.decode(Element.self, from: Data(#"{"type":"image","image_base64":"abc"}"#.utf8))
        XCTAssertEqual(j.imageBase64, "abc")
        XCTAssertEqual(try LabelJSON.decode(Element.self, from: LabelJSON.encoder().encode(j)), j)
    }

    func testTemplateNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let s = TemplateStore(directory: dir)
        try s.save(LabelSpec([.text("{{x}}")]), as: "Bins")
        XCTAssertEqual(s.names(), ["Bins"]); XCTAssertEqual(try s.load("Bins").fields, ["x"])
        for bad in ["../x", "", ".hidden", "a/b"] { XCTAssertThrowsError(try s.save(LabelSpec([]), as: bad)) }
    }
}
