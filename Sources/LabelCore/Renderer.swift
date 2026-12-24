import AppKit
import CoreText
import Foundation
import ImageIO

public struct RenderedLabel: Sendable {
    /// The whole piece of tape, blank ends included.
    public var bitmap: Bitmap
    public var tapeMm: Int
    public var warnings: [String]
    /// Columns at the right end that are already past the print head, so they aren't sent.
    public var leadDots = 0
    /// Where each part sits, by its index in the label. A cable flag has every part twice.
    public var parts: [Part] = []
    /// The columns of each copy of the content on a flag, wrap or tab.
    public var faces: [Range<Int>] = []
    /// Where a flag or tab folds.
    public var fold: Int?
    public struct Part: Hashable, Sendable {
        public var index: Int, x: Int, width: Int
        /// Font size in dots, for plain text parts.
        public var textSize: Double?
    }
    /// What goes to the printer.
    public var page: Bitmap { bitmap.droppingBlankEnd(atMost: leadDots, minimum: 1) }
    /// The new place in the row for a part dragged `by` dots, counting from the first part.
    public func place(_ p: Part, movedBy by: Double) -> Int? {
        // Of a cable flag, only the half the part is in.
        let count = (parts.map(\.index).max() ?? 0) + 1
        guard let at = parts.firstIndex(of: p), count > 1 else { return nil }
        let half = parts[(at / count * count)..<(at / count * count + count)]
        func middle(_ q: Part) -> Double { Double(q.x) + Double(q.width) / 2 }
        let before = half.filter { $0 != p && middle($0) < middle(p) + by }.count
        // Turned labels run the other way.
        return half.first!.x > half.last!.x ? count - 1 - before : before
    }
    public var lengthMm: Double { Tape.mm(fromDots: bitmap.width) }

    /// Preview that includes the tape edge the print head can't reach.
    public func previewImage(scale: Int = 4) -> CGImage? {
        let full = Tape.dots(fromMm: Double(tapeMm))
        return bitmap.cgImage(scale: scale, paddingTop: max(0, (full - bitmap.height) / 2))
    }
    public func previewPNG(scale: Int = 4) -> Data? { previewImage(scale: scale).flatMap(Bitmap.png) }
}

/// Where a label falls in a job, which decides its blank ends and shortest length.
public enum Placement: Hashable, Sendable {
    /// Starts a job, so the blank lead is at its right end.
    case first(Lead)
    /// Follows another label directly.
    case following
    /// Part of a strip that is cut by hand.
    case strip
}

public enum Renderer {
    public static let maxLengthMm = 1000.0
    /// The printer pads anything shorter to this length itself, so labels are laid out that long to begin with.
    public static let minLengthMm = 20.0
    public static let defaultFont = "Helvetica Neue"

    public static func render(_ spec: LabelSpec, tapeMm: Int, placement: Placement = .following) throws -> RenderedLabel {
        guard let height = Tape.printableDots(tapeMm) else {
            throw LabelError("\(tapeMm) mm tape isn't supported. Use \(Tape.widths.map(String.init).joined(separator: ", ")) mm.")
        }
        guard !spec.elements.isEmpty else { throw LabelError("The label is empty.") }
        for (name, v) in [("margin_mm", spec.marginMm), ("gap_mm", spec.gapMm), ("length_mm", spec.lengthMm),
                          ("min_length_mm", spec.minLengthMm), ("flag_wrap_mm", spec.flagWrapMm)] {
            if let v, !(0...maxLengthMm).contains(v) { throw LabelError("\(name) must be between 0 and \(Int(maxLengthMm)).") }
        }
        if let c = spec.cableMm, !(1...60).contains(c) { throw LabelError("cable_mm must be between 1 and 60.") }
        if spec.mount == .wrap { return try wrap(spec, tapeMm: tapeMm, height: height, placement: placement) }
        let shortest = placement == .strip ? 3 : minLengthMm
        let fixed = spec.lengthMm.map { max($0, shortest) }

        let border = spec.border ?? .none
        let inset = [.none: 0, .line: 5, .thick: 8, .rounded: 6, .double: 9][border]!
        let mount = spec.mount
        // The ends of a tab are what sticks to the page.
        let margin = Tape.dots(fromMm: spec.marginMm ?? (mount == .tab ? 9 : 2))
        var left = margin, right = margin, leadDots = 0
        if case .first(let lead) = placement, lead != .cut {
            leadDots = Tape.leadDots
            right = max(margin, leadDots)
            // Both halves of a folded label have to meet, so its ends are always even.
            if lead == .even || mount != nil { left = right }
        }
        let gap = Tape.dots(fromMm: spec.gapMm ?? 2)
        // With a border, content also needs side room inside the frame.
        let sideInset = border == .none ? 0 : inset + 6
        let innerHeight = height - 2 * inset
        guard innerHeight >= 12 else { throw LabelError("That border leaves no room on \(tapeMm) mm tape.") }

        let sections = mount == nil ? 1 : 2
        let wrap = Tape.dots(fromMm: spec.foldMm)
        var ctx = Context()

        func build(_ shrink: Double) throws -> Measured {
            ctx.shrink = shrink; ctx.warnings = []
            return try measuredRow(spec.elements, height: innerHeight, gap: gap, &ctx)
        }

        var measured = try build(1)
        var content = measured.bitmap
        var sectionWidth = content.width + 2 * sideInset
        if let lengthMm = fixed {
            func available() -> Int { (Tape.dots(fromMm: lengthMm) - left - right - (sections - 1) * wrap) / sections }
            // Rather than shrink the text, give up the even ends.
            if available() < sectionWidth, mount == nil { left = margin }
            sectionWidth = available()
            let room = sectionWidth - 2 * sideInset
            if content.width > room {
                // Shrink text (nothing else can shrink) to the largest size that fits.
                var lo = 0.0, hi = 1.0, best: Measured?
                for _ in 0..<12 {
                    let mid = (lo + hi) / 2
                    let b = try build(max(mid, 0.02))
                    if b.bitmap.width <= room { best = b; lo = mid } else { hi = mid }
                }
                guard let best else {
                    throw LabelError("The content needs more than \(fmt(lengthMm)) mm. Make the label longer or remove something.")
                }
                measured = best
                content = best.bitmap
                if lo < 0.35 { ctx.warnings.append("Text was shrunk to \(Int(lo * 100))% to fit \(fmt(lengthMm)) mm.") }
            }
        } else {
            let minimum = Tape.dots(fromMm: max(shortest, spec.minLengthMm ?? 0))
            let total = sections * sectionWidth + (sections - 1) * wrap + left + right
            if total < minimum { sectionWidth += (minimum - total + sections - 1) / sections }
        }
        if content.isBlank { throw LabelError("Nothing would be printed: the label content is blank.") }

        var section = Bitmap(width: sectionWidth, height: height)
        let room = sectionWidth - 2 * sideInset - content.width
        let dx: Int
        switch spec.align ?? .center { case .left: dx = 0; case .center: dx = room / 2; case .right: dx = room }
        section.draw(content, x: sideInset + dx, y: inset)
        drawBorder(border, on: &section)
        if spec.inverted == true { section = section.inverted() }

        if let l = spec.lengthMm, l < shortest {
            ctx.warnings.append("The printer can't cut labels shorter than \(Int(shortest)) mm, so this one is \(Int(shortest)) mm. A strip you cut by hand can be shorter.")
        }
        let total = sections * sectionWidth + (sections - 1) * wrap + left + right
        guard Tape.mm(fromDots: total) <= maxLengthMm + 0.1 else {
            throw LabelError("The label would be \(Int(Tape.mm(fromDots: total))) mm long; the limit is \(Int(maxLengthMm)) mm.")
        }
        // Turning or mirroring moves the ends, and the lead must finish on the right.
        let start = (spec.rotate180 == true) != (spec.mirror == true) ? right : left
        var out = Bitmap(width: total, height: height)
        for i in 0..<sections { out.draw(section, x: start + i * (sectionWidth + wrap), y: 0) }
        var faces: [Range<Int>] = []
        if sections == 2 { for x in [start, start + sectionWidth + wrap] { faces.append(x..<(x + sectionWidth)) } }
        // Where it folds: an unbroken line. Lines to cut are dashed.
        var fold = sections == 2 && wrap >= 7 ? start + sectionWidth + wrap / 2 : nil
        if let x = fold { for y in 0..<height { out[x, y] = true; out[x + 1, y] = true } }
        var parts: [RenderedLabel.Part] = []
        for i in 0..<sections {
            var x = start + i * (sectionWidth + wrap) + sideInset + dx
            for (n, (w, size)) in zip(measured.widths, measured.textSizes).enumerated() { parts.append(.init(index: n, x: x, width: w, textSize: size)); x += w + gap }
        }
        if (spec.rotate180 == true) != (spec.mirror == true) {
            for i in parts.indices { parts[i].x = total - parts[i].x - parts[i].width }
            fold = fold.map { total - 1 - $0 }
            faces = faces.map { (total - $0.upperBound)..<(total - $0.lowerBound) }
        }
        if spec.rotate180 == true { out = out.rotated(quarterTurns: 2) }
        if spec.mirror == true { out = out.mirrored() }
        var label = RenderedLabel(bitmap: out, tapeMm: tapeMm, warnings: ctx.warnings, leadDots: leadDots, parts: parts, faces: faces)
        label.fold = fold
        return label
    }

    /// Reads along the cable, and repeats round it so some of it always shows. The blank end goes on top and holds it shut.
    private static func wrap(_ spec: LabelSpec, tapeMm: Int, height: Int, placement: Placement) throws -> RenderedLabel {
        guard spec.border ?? .none == .none else { throw LabelError("A wrap can't have a border.") }
        let round = Tape.dots(fromMm: .pi * (spec.cableMm ?? LabelSpec.defaultCableMm)), gap = Tape.dots(fromMm: spec.gapMm ?? 1.5)
        var ctx = Context(), content: Bitmap?
        // The largest that fits across the tape, and shows at least twice on the way round.
        var lo = 10, hi = max(10, min(height, round / 2 - gap))
        while lo <= hi {
            let h = (lo + hi) / 2
            ctx.warnings = []
            let b = try measuredRow(spec.elements, height: h, gap: gap, &ctx).bitmap
            if b.width <= height { content = b; lo = h + 1 } else { hi = h - 1 }
        }
        guard let content else { throw LabelError("That's too long to go along \(tapeMm) mm tape. Use fewer words or two lines.") }
        if content.isBlank { throw LabelError("Nothing would be printed: the label content is blank.") }
        let turned = content.rotated(quarterTurns: 1), pitch = turned.width + gap
        var end = Tape.dots(fromMm: spec.marginMm ?? 5), leadDots = 0
        if case .first(let lead) = placement, lead != .cut { leadDots = Tape.leadDots; end = max(end, leadDots) }
        let left = Tape.dots(fromMm: 1), times = max(2, Int((Double(round) / Double(pitch)).rounded(.up)))
        let shortest = Tape.dots(fromMm: placement == .strip ? 3 : minLengthMm)
        let total = max(left + times * pitch - gap + end, round + Tape.dots(fromMm: 5), shortest, Tape.dots(fromMm: spec.lengthMm ?? 0), Tape.dots(fromMm: spec.minLengthMm ?? 0))
        guard Tape.mm(fromDots: total) <= maxLengthMm + 0.1 else { throw LabelError("The label would be longer than \(Int(maxLengthMm)) mm.") }
        var out = Bitmap(width: total, height: height)
        let isTurned = (spec.rotate180 == true) != (spec.mirror == true)
        // Turned round, the blank end still comes out last.
        let start = isTurned ? total - left - (times * pitch - gap) : left
        for i in 0..<times { out.draw(turned, x: start + i * pitch, y: (height - turned.height) / 2) }
        if spec.inverted == true { out = out.inverted() }
        if spec.rotate180 == true { out = out.rotated(quarterTurns: 2) }
        if spec.mirror == true { out = out.mirrored() }
        if content.height < Tape.dots(fromMm: 1.6) { ctx.warnings.append("The text is very small. Fewer words print larger.") }
        let faces: [Range<Int>] = (0..<times).map { let x = left + $0 * pitch; return x..<(x + turned.width) }
        return RenderedLabel(bitmap: out, tapeMm: tapeMm, warnings: ctx.warnings, leadDots: leadDots, parts: faces.map { .init(index: 0, x: $0.lowerBound, width: $0.count) }, faces: faces)
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    struct Context { var shrink = 1.0; var warnings: [String] = []; var textSize: Double? }
    private typealias Measured = (bitmap: Bitmap, widths: [Int], textSizes: [Double?])

    // MARK: Layout

    private static func row(_ elements: [Element], height: Int, gap: Int, _ ctx: inout Context) throws -> Bitmap {
        try measuredRow(elements, height: height, gap: gap, &ctx).bitmap
    }

    private static func measuredRow(_ elements: [Element], height: Int, gap: Int, _ ctx: inout Context) throws -> Measured {
        var sizes: [Double?] = []
        let parts = try elements.map { e in
            ctx.textSize = nil
            let b = try element(e, height: height, gap: gap, &ctx)
            sizes.append(e.type == .text && (e.rotate ?? 0) == 0 ? ctx.textSize : nil)
            return b
        }
        var out = Bitmap(width: parts.reduce(0) { $0 + $1.width } + gap * max(0, parts.count - 1), height: height)
        var x = 0
        for p in parts {
            out.draw(p, x: x, y: (height - p.height) / 2)
            x += p.width + gap
        }
        return (out, parts.map(\.width), sizes)
    }

    private static func stack(_ e: Element, height: Int, gap: Int, _ ctx: inout Context) throws -> Bitmap {
        let children = e.elements ?? []
        guard !children.isEmpty else { throw LabelError("A stack needs elements.") }
        let vgap = min(gap / 3, 4)
        let available = height - vgap * (children.count - 1)
        let weights = children.map { max(0.05, $0.weight ?? 1) }
        let sum = weights.reduce(0, +)
        var parts: [(Bitmap, Int)] = []
        for (c, w) in zip(children, weights) {
            let h = Int(Double(available) * w / sum)
            guard h >= 6 else { throw LabelError("There are too many stacked elements for this tape.") }
            parts.append((try element(c, height: h, gap: gap, &ctx), h))
        }
        let width = parts.map(\.0.width).max() ?? 0
        var out = Bitmap(width: width, height: height)
        var y = 0
        for (p, h) in parts {
            let dx: Int
            switch e.align ?? .center { case .left: dx = 0; case .center: dx = (width - p.width) / 2; case .right: dx = width - p.width }
            out.draw(p, x: dx, y: y + (h - p.height) / 2)
            y += h + vgap
        }
        return out
    }

    private static func element(_ e: Element, height: Int, gap: Int, _ ctx: inout Context) throws -> Bitmap {
        let degrees = e.rotate ?? 0
        guard degrees % 90 == 0 else { throw LabelError("rotate must be 0, 90, 180 or 270.") }
        let turns = (degrees / 90 % 4 + 4) % 4
        if turns % 2 == 1 {
            guard e.type == .text || e.type == .image else { throw LabelError("Only text and images can be turned sideways.") }
            // Sideways text runs across the tape, so the tape height limits its line length.
            let b = e.type == .text ? try sidewaysText(e, across: height, &ctx) : try image(e, height: height, sideways: true)
            return b.rotated(quarterTurns: turns)
        }
        let b: Bitmap
        switch e.type {
        case .text: b = try text(e, height: height, &ctx)
        case .qr: b = try qr(e, height: height, &ctx)
        case .barcode: b = try barcode(e, height: height, &ctx)
        case .image: b = try image(e, height: height, sideways: false)
        case .space:
            guard let mm = e.mm, (0...maxLengthMm).contains(mm) else { throw LabelError("A space needs mm between 0 and 1000.") }
            b = Bitmap(width: Tape.dots(fromMm: mm), height: height)
        case .line:
            var l = Bitmap(width: 2, height: height); l.fill(x: 0, y: 0, width: 2, height: height); b = l
        case .row: b = try row(e.elements ?? [], height: height, gap: gap, &ctx)
        case .stack: b = try stack(e, height: height, gap: gap, &ctx)
        }
        return turns == 2 ? b.rotated(quarterTurns: 2) : b
    }

    // MARK: Text

    public static func font(_ e: Element, size: CGFloat) throws -> CTFont {
        let name = e.font ?? defaultFont
        guard let base = NSFont(name: name, size: size)
                ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) else {
            throw LabelError("The font \"\(name)\" isn't installed.")
        }
        var f = base
        if e.bold == true { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        if e.italic == true { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
        return f as CTFont
    }

    private static func lines(_ e: Element, size: CGFloat) throws -> (lines: [CTLine], font: CTFont, width: CGFloat) {
        let f = try font(e, size: size)
        let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.black]
        let ls = (e.text ?? "").replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: attrs)) }
        return (ls, f, ls.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0)
    }

    static func usesEmoji(_ text: String) throws -> Bool {
        try lines(.text(text), size: 40).lines.contains { l in
            (CTLineGetGlyphRuns(l) as! [CTRun]).contains {
                (CTFontCopyPostScriptName((CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as! CTFont) as String).contains("Emoji")
            }
        }
    }

    private static func textBitmap(_ e: Element, size: CGFloat) throws -> Bitmap {
        let (ls, f, width) = try lines(e, size: size)
        let ascent = CTFontGetAscent(f), lineHeight = ascent + CTFontGetDescent(f)
        let pad = e.inverted == true ? max(3, Int(size / 6)) : 1 // room for overhanging glyphs
        let w = Int(width.rounded(.up)) + 2 * pad, h = Int((lineHeight * CGFloat(ls.count)).rounded(.up))
        func draw(emoji: Bool) -> [UInt8] {
            Bitmap.grayscale(width: w, height: h) { ctx in
                for (i, l) in ls.enumerated() {
                    let lw = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
                    let x: CGFloat
                    switch e.align ?? .center { case .left: x = 0; case .center: x = (width - lw) / 2; case .right: x = width - lw }
                    if e.underline == true && !emoji {
                        let t = max(1.5, CTFontGetUnderlineThickness(f)), base = CGFloat(h) - ascent - CGFloat(i) * lineHeight
                        ctx.fill(CGRect(x: CGFloat(pad) + x, y: base + CTFontGetUnderlinePosition(f) - t / 2, width: lw, height: t))
                    }
                    for run in CTLineGetGlyphRuns(l) as! [CTRun] {
                        let attrs = CTRunGetAttributes(run) as NSDictionary
                        let name = attrs[kCTFontAttributeName].map { CTFontCopyPostScriptName($0 as! CTFont) as String } ?? ""
                        guard name.contains("Emoji") == emoji else { continue }
                        ctx.textPosition = CGPoint(x: CGFloat(pad) + x, y: CGFloat(h) - ascent - CGFloat(i) * lineHeight)
                        CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                    }
                }
            }
        }
        // Emoji are grey, so they are dithered; ordinary text is cut hard for crisp edges.
        var b = thresholded(draw(emoji: false), width: w, height: h)
        if (e.text ?? "").unicodeScalars.contains(where: { $0.properties.isEmoji && $0.value > 0xFF }) {
            b.draw(dithered(draw(emoji: true), width: w, height: h), x: 0, y: 0)
        }
        return e.inverted == true ? b.inverted() : b
    }

    private static func text(_ e: Element, height: Int, _ ctx: inout Context) throws -> Bitmap {
        guard let t = e.text, !t.isEmpty else { throw LabelError("A text element has no text.") }
        let count = t.components(separatedBy: "\n").count
        let probe = try font(e, size: 100)
        let perPoint = (CTFontGetAscent(probe) + CTFontGetDescent(probe)) / 100 * CGFloat(count)
        var size = CGFloat(height) / perPoint * 0.995
        if let mm = e.sizeMm {
            guard mm > 0 else { throw LabelError("size_mm must be above 0.") }
            let wanted = CGFloat(mm * Tape.dpi / 25.4) * CGFloat(count) / perPoint
            if wanted > size * 1.02 { ctx.warnings.append("Text at \(fmt(mm)) mm is taller than the tape allows; it was reduced.") }
            size = min(size, wanted)
        }
        size *= ctx.shrink
        if Tape.mm(fromDots: Int(size)) < 1.4 { ctx.warnings.append("Some text is under 1.4 mm high and may not be readable.") }
        ctx.textSize = Double(max(2, size))
        return try textBitmap(e, size: max(2, size))
    }

    private static func sidewaysText(_ e: Element, across: Int, _ ctx: inout Context) throws -> Bitmap {
        guard let t = e.text, !t.isEmpty else { throw LabelError("A text element has no text.") }
        let ref = try lines(e, size: 100).width
        var size = CGFloat(across - 2) / max(ref, 1) * 100
        size = min(size, CGFloat(Tape.dots(fromMm: e.sizeMm ?? 8))) * ctx.shrink
        if Tape.mm(fromDots: Int(size)) < 1.4 { ctx.warnings.append("Some text is under 1.4 mm high and may not be readable.") }
        return try textBitmap(e, size: max(2, size))
    }

    // MARK: Codes

    private static func qr(_ e: Element, height: Int, _ ctx: inout Context) throws -> Bitmap {
        let m = try Barcode.qr(e.data ?? "", correction: e.correction)
        return try matrixScaled(m, height: height, name: "QR code", &ctx)
    }

    private static func matrixScaled(_ m: Bitmap, height: Int, name: String, _ ctx: inout Context) throws -> Bitmap {
        let k = height / m.height
        guard k >= 1 else { throw LabelError("This \(name) has too much data for the tape. Shorten it or use wider tape.") }
        if k < 2 { ctx.warnings.append("The \(name) has very small dots and may not scan. Shorten its data or use wider tape.") }
        return m.scaled(by: k)
    }

    private static func barcode(_ e: Element, height: Int, _ ctx: inout Context) throws -> Bitmap {
        let (m, value) = try Barcode.matrix(e.data ?? "", e.symbology ?? .code128)
        if m.height > 1 { return try matrixScaled(m, height: height, name: "barcode", &ctx) }
        let k = e.moduleDots ?? 2
        guard (1...8).contains(k) else { throw LabelError("module_dots must be between 1 and 8.") }
        if k < 2 { ctx.warnings.append("Bars one dot wide may not scan.") }
        let textHeight = e.showText == false ? 0 : min(height / 3, 20)
        let quiet = 10 * k
        var out = Bitmap(width: m.width * k + 2 * quiet, height: height)
        for x in 0..<m.width where m[x, 0] { out.fill(x: quiet + x * k, y: 0, width: k, height: height - textHeight) }
        if textHeight > 0 {
            var t = Element.text(value); t.font = "Menlo"
            var c = Context()
            let b = try text(t, height: textHeight - 1, &c)
            if b.width <= out.width { out.draw(b, x: (out.width - b.width) / 2, y: height - b.height) }
        }
        return out
    }

    // MARK: Images

    private static func image(_ e: Element, height: Int, sideways: Bool) throws -> Bitmap {
        let source: CGImageSource?
        if let b64 = e.imageBase64 {
            let body = b64.hasPrefix("data:") ? String(b64.split(separator: ",", maxSplits: 1).last ?? "") : b64
            source = Data(base64Encoded: body, options: .ignoreUnknownCharacters).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        } else if let path = e.path {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LabelError("There is no image at \(path).") }
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else { throw LabelError("An image needs path or image_base64.") }
        guard let source, let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw LabelError("That image can't be read.") }
        let w: Int, h: Int
        if sideways {
            w = height; h = max(1, Int((Double(cg.height) * Double(height) / Double(cg.width)).rounded()))
        } else {
            h = height; w = max(1, Int((Double(cg.width) * Double(height) / Double(cg.height)).rounded()))
        }
        guard Tape.mm(fromDots: max(w, h)) <= maxLengthMm else { throw LabelError("That image is too long for a label.") }
        let gray = Bitmap.grayscale(width: w, height: h) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let b = e.dither == true ? dithered(gray, width: w, height: h) : thresholded(gray, width: w, height: h)
        return e.inverted == true ? b.inverted() : b
    }

    private static func thresholded(_ g: [UInt8], width: Int, height: Int) -> Bitmap {
        var out = Bitmap(width: width, height: height)
        for y in 0..<height { for x in 0..<width where g[y * width + x] < 140 { out[x, y] = true } }
        return out
    }

    /// Floyd–Steinberg.
    private static func dithered(_ g: [UInt8], width: Int, height: Int) -> Bitmap {
        var v = g.map { Double($0) }
        var out = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x, old = v[i], new = old < 128 ? 0.0 : 255.0, err = old - new
                if new == 0 { out[x, y] = true }
                if x + 1 < width { v[i + 1] += err * 7 / 16 }
                if y + 1 < height {
                    if x > 0 { v[i + width - 1] += err * 3 / 16 }
                    v[i + width] += err * 5 / 16
                    if x + 1 < width { v[i + width + 1] += err / 16 }
                }
            }
        }
        return out
    }

    // MARK: Border

    private static func drawBorder(_ border: LabelSpec.Border, on b: inout Bitmap) {
        func frame(_ inset: Int, _ t: Int) {
            let w = b.width - 2 * inset, h = b.height - 2 * inset
            b.fill(x: inset, y: inset, width: w, height: t)
            b.fill(x: inset, y: inset + h - t, width: w, height: t)
            b.fill(x: inset, y: inset, width: t, height: h)
            b.fill(x: inset + w - t, y: inset, width: t, height: h)
        }
        switch border {
        case .none: break
        case .line: frame(0, 2)
        case .thick: frame(0, 4)
        case .double: frame(0, 2); frame(4, 2)
        case .rounded:
            let r = CGFloat(min(b.height, b.width)) / 5
            let f = Bitmap.drawing(width: b.width, height: b.height) { ctx in
                ctx.setLineWidth(2)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 1, y: 1, width: b.width - 2, height: b.height - 2),
                                   cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.strokePath()
            }
            b.draw(f, x: 0, y: 0)
        }
    }
}
