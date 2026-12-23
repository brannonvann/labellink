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
    /// Name of a saved template.
    public var template: String?
    /// A design with {{fields}}, instead of a saved template.
    public var design: LabelSpec?
    public var rows: [[String: String]]?
    public var csv: String?
    public var sequence: Sequence?
    /// Copies of the whole set, multiplied with each label's own copies.
    public var copies: Int?
    public var cut: CutMode?
    public var density: Int?
    public var tapeMm: Int?
    public var trimLead: Bool?
    public var hold: Bool?
    public var rawCut: [UInt8]?
    public init() {}

    public func resolve(templates: TemplateStore = TemplateStore()) throws -> PrintJob {
        var out = labels ?? []
        if let texts {
            guard labels == nil, template == nil, design == nil else { throw LabelError("Give texts, labels or a design, not several of them.") }
            out = texts.map { LabelSpec([.text($0)]) }
        }
        if template != nil || design != nil {
            guard labels == nil else { throw LabelError("Give either labels or a design, not both.") }
            let d = try design ?? templates.load(template!)
            guard [rows != nil, csv != nil, sequence != nil].filter({ $0 }).count <= 1 else { throw LabelError("Give one of rows, csv or sequence.") }
            if let rows { out = try Batch.merge(d, rows: rows) }
            else if let csv { out = try Batch.merge(d, rows: CSV.parse(csv)) }
            else if let s = sequence { out = try Batch.merge(d, rows: Batch.sequence(start: s.start, count: s.count, step: s.step ?? 1)) }
            else if d.fields.isEmpty { out = [d] }
            else { throw LabelError("This design needs values for: \(d.fields.joined(separator: ", ")).") }
        } else if rows != nil || csv != nil || sequence != nil {
            throw LabelError("rows, csv and sequence need a template or design to fill in.")
        }
        for l in out where !l.fields.isEmpty { throw LabelError("A label still has an unfilled field: {{\(l.fields[0])}}.") }
        var job = PrintJob(labels: out, cut: cut, density: density, tapeMm: tapeMm)
        job.rawCut = rawCut; job.trimLead = trimLead; job.hold = hold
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
        return job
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
