import AppKit
import Foundation

/// What callers send: finished labels, a list of plain texts, or a design filled from rows, CSV or a number sequence.
public struct JobRequest: Codable, Sendable {
    public struct Sequence: Codable, Sendable {
        public var start: String
        public var count: Int
        public var step: Int?
        public init(start: String, count: Int, step: Int? = nil) { self.start = start; self.count = count; self.step = step }
    }
    public var labels: [LabelSpec]?
    /// One text label per entry.
    public var texts: [String]?
    /// A set in short form, such as "Bin 1-20", "A1-C4" or "Mon-Fri".
    public var range: String?
    /// Path of an Excel, CSV or text file on this Mac.
    public var file: String?
    /// Name of a saved template or a ready-made design.
    public var template: String?
    /// A design with {{fields}}, instead of a saved template.
    public var design: LabelSpec?
    public var rows: [[String: String]]?
    public var csv: String?
    public var sequence: Sequence?
    /// Labels kept in the app, by name.
    public var kept: String?
    /// Copies of the whole set, multiplied with each label's own copies.
    public var copies: Int?
    /// For every label that doesn't say itself. A thickness alone means a flag.
    public var shape: LabelSpec.Shape?
    public var cableMm: Double?
    public var cut: CutMode?
    public var density: Int?
    public var tapeMm: Int?
    public var lead: Lead?
    public var hold: Bool?
    public var rawCut: [UInt8]?
    public init() {}

    public func resolve(templates: TemplateStore = TemplateStore(), library: LabelLibrary = LabelLibrary()) throws -> PrintJob { try build(templates, library).job }

    /// The labels as sets to keep and edit.
    public func sets(templates: TemplateStore = TemplateStore(), library: LabelLibrary = LabelLibrary()) throws -> [Recent] {
        let b = try build(templates, library)
        return b.set.map { [$0] } ?? Recent.sets(from: b.labels)
    }

    private func build(_ templates: TemplateStore, _ library: LabelLibrary) throws -> (job: PrintJob, labels: [LabelSpec], set: Recent?) {
        var set: Recent?
        func fill(_ d: LabelSpec, _ rows: [[String: String]]) throws -> [LabelSpec] {
            set = Recent(design: d, rows: rows.map { .init(values: $0, copies: 1) })
            return try Batch.merge(d, rows: rows)
        }
        func open(_ r: Recent) throws -> [LabelSpec] {
            let rows = r.rows.isEmpty ? [Recent.Row(values: [:], copies: 1)] : r.rows
            set = Recent(design: r.design, rows: rows)
            return try zip(Batch.merge(r.design, rows: rows.map(\.values)), rows).map { var l = $0; l.copies = $1.copies; return l }
        }
        var out = labels ?? []
        var texts = texts, rows = rows, list: [String]?
        let hasDesign = template != nil || design != nil
        guard [labels != nil, texts != nil, rows != nil, csv != nil, sequence != nil, range != nil, file != nil, kept != nil].filter({ $0 }).count <= 1 else {
            throw LabelError("Give the labels in one way: labels, texts, rows, csv, sequence, range, file or kept.")
        }
        if let range {
            guard let l = Batch.range(in: range) else { throw LabelError("\"\(range)\" isn't a set. Use a form like Bin 1-20, A1-C4, Shelf A-F or Mon-Fri.") }
            list = l
        }
        if let file, file.lowercased().hasSuffix("." + LabelFile.ext) {
            guard !hasDesign else { throw LabelError("A .labels file has its own design. Leave out template and design.") }
            out = try open(LabelFile.read(URL(fileURLWithPath: (file as NSString).expandingTildeInPath)))
        } else if let file {
            switch try Imported(file: URL(fileURLWithPath: (file as NSString).expandingTildeInPath)) {
            case .list(let l): list = l
            case .table(let t):
                guard hasDesign else { throw LabelError("The file is a table. Add a design with fields named after its columns: \(t.columns.joined(separator: ", ")).") }
                rows = t.rows
            }
        }
        if let kept {
            guard !hasDesign else { throw LabelError("Kept labels have their own design. Leave out template and design.") }
            let c = try library.find(kept).content
            out = try open(Recent(design: c.design, rows: c.rows))
        }
        if !hasDesign, let list { texts = list }
        if let texts {
            guard labels == nil, template == nil, design == nil else { throw LabelError("Give texts, labels or a design, not several of them.") }
            out = texts.map { LabelSpec([.text($0)]) }
        }
        if template != nil || design != nil {
            guard labels == nil else { throw LabelError("Give either labels or a design, not both.") }
            var d = design, defaults: [String: String] = [:]
            if let template, d == nil {
                // A saved design wins over a ready-made one with the same name.
                if !templates.names().contains(template), let s = Starter.all().first(where: { $0.title.lowercased() == template.lowercased() }) {
                    (d, defaults) = (s.design, s.defaults)
                } else { d = try templates.load(template) }
            }
            guard let d else { throw LabelError("There is no design.") }
            // Each entry of a plain list goes in every field, so a code matches its text.
            if let l = list { rows = l.map { v in Dictionary(d.fields.map { ($0, defaults[$0] ?? v) }, uniquingKeysWith: { a, _ in a }) } }
            if let rows { out = try fill(d, rows.map { defaults.merging($0) { _, given in given } }) }
            else if let csv { out = try fill(d, CSV.parse(csv)) }
            else if let s = sequence { out = try fill(d, Batch.sequence(start: s.start, count: s.count, step: s.step ?? 1)) }
            else if d.fields.isEmpty { out = [d] }
            else { throw LabelError("This design needs values for: \(d.fields.joined(separator: ", ")).") }
        } else if rows != nil || csv != nil || sequence != nil {
            throw LabelError("rows, csv and sequence need a template or design to fill in.")
        }
        for l in out where !l.fields.isEmpty { throw LabelError("A label still has an unfilled field: {{\(l.fields[0])}}.") }
        for i in out.indices where shape != nil || cableMm != nil {
            if out[i].mount == nil { out[i].shape = shape ?? .flag }
            if let cableMm, out[i].cableMm == nil, out[i].flagWrapMm == nil { out[i].cableMm = cableMm }
        }
        if shape != nil || cableMm != nil, var s = set {
            if s.design.mount == nil { s.design.shape = shape ?? .flag }
            if let cableMm, s.design.cableMm == nil, s.design.flagWrapMm == nil { s.design.cableMm = cableMm }
            set = s
        }
        var job = PrintJob(labels: out, cut: cut, density: density, tapeMm: tapeMm)
        job.rawCut = rawCut; job.lead = lead; job.hold = hold
        if let copies {
            guard (1...PrintJob.maxLabels).contains(copies) else { throw LabelError("Copies must be between 1 and \(PrintJob.maxLabels).") }
            if out.count == 1 {
                // Keeps "3 copies of one label" as one entry.
                let own = out[0].copies ?? 1
                guard (1...PrintJob.maxLabels).contains(own) else { throw LabelError("Copies must be between 1 and \(PrintJob.maxLabels).") }
                job.labels[0].copies = own * copies
            } else { job.labels = Array(repeating: out, count: copies).flatMap { $0 } }
        }
        _ = try job.expanded()
        return (job, out, set)
    }

    /// True if any image is read from this Mac's disk.
    public static func readsFiles(_ job: PrintJob) -> Bool {
        func check(_ e: Element) -> Bool { e.path != nil || (e.elements ?? []).contains(where: check) }
        return job.labels.contains { $0.elements.contains(where: check) }
    }
}

public enum PreviewSheet {
    /// All labels under each other in one picture.
    public static func png(_ labels: [RenderedLabel], scale: Int = 3) -> Data? {
        let images = labels.compactMap { $0.previewImage(scale: scale) }
        guard !images.isEmpty else { return nil }
        let gap = 24, w = images.map(\.width).max()! + 2 * gap
        let h = images.reduce(gap) { $0 + $1.height + gap }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 0.72, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var y = h - gap
        for i in images { y -= i.height; ctx.draw(i, in: CGRect(x: gap, y: y, width: i.width, height: i.height)); y -= gap }
        return ctx.makeImage().flatMap(Bitmap.png)
    }
}
