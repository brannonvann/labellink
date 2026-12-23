import Foundation

/// How a job falls on the tape. The preview and the printer both use it, so they can't disagree.
public struct PrintPlan: Sendable {
    /// The pieces that come out, before any cutting by hand.
    public var pieces: [RenderedLabel]
    public var pages: [Bitmap]
    /// Tape used, including blank that is cut off.
    public var tapeUsedMm: Double

    /// `continuing`: a label is being held in the printer, so there is no blank lead.
    public init(_ job: PrintJob, tapeMm: Int, continuing: Bool = false) throws {
        let labels = try job.expanded(), cut = job.cut ?? .each, lead = job.lead ?? .even
        if cut == .strip {
            if job.hold == true { throw LabelError("A strip to cut by hand can't be held in the printer.") }
            let parts = try Self.renderAll(labels) { l, _ in try Renderer.render(l, tapeMm: tapeMm, placement: .strip) }
            let limit = Tape.dots(fromMm: Renderer.maxLengthMm)
            var chunk: [RenderedLabel] = [], strips: [RenderedLabel] = []
            for p in parts {
                if !chunk.isEmpty, chunk.reduce(0, { $0 + $1.bitmap.width + 1 }) + p.bitmap.width + 1 > limit { strips.append(Self.strip(chunk)); chunk = [] }
                chunk.append(p)
            }
            strips.append(Self.strip(chunk))
            pages = strips.map(\.bitmap)
            pieces = strips
            tapeUsedMm = strips.reduce(Tape.leadMm) { $0 + $1.lengthMm }
            return
        }
        pieces = try Self.renderAll(labels) { l, i in
            try Renderer.render(l, tapeMm: tapeMm, placement: i == 0 && !continuing ? .first(lead) : .following)
        }
        pages = pieces.map(\.page)
        tapeUsedMm = pieces.reduce(0) { $0 + $1.lengthMm } + (lead == .cut && !continuing ? 11 : 0)
    }

    /// Reuses the last picture for copies.
    private static func renderAll(_ labels: [LabelSpec], _ render: (LabelSpec, Int) throws -> RenderedLabel) throws -> [RenderedLabel] {
        var out: [RenderedLabel] = []
        for (i, l) in labels.enumerated() {
            if i > 1, l == labels[i - 1] { out.append(out[i - 1]); continue }
            do { out.append(try render(l, i)) } catch let e as LabelError {
                throw labels.count > 1 ? LabelError("Label \(i + 1): \(e.message)") : e
            }
        }
        return out
    }

    /// Labels side by side, each followed by a dashed line.
    private static func strip(_ parts: [RenderedLabel]) -> RenderedLabel {
        let h = parts[0].bitmap.height
        var out = Bitmap(width: parts.reduce(0) { $0 + $1.bitmap.width + 1 }, height: h), x = 0
        for p in parts {
            out.draw(p.bitmap, x: x, y: 0)
            x += p.bitmap.width + 1
            for y in 0..<h where y % 6 < 3 { out[x - 1, y] = true }
        }
        return RenderedLabel(bitmap: out, tapeMm: parts[0].tapeMm, warnings: parts.flatMap(\.warnings))
    }
}
