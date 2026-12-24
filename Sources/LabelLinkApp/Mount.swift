import LabelCore
import SwiftUI

/// Under the tape of a cable label or tab: how it looks in place, and which cable it's for.
struct MountBar: View {
    @ObservedObject var doc: Document
    let shape: LabelSpec.Shape
    let label: RenderedLabel?

    var body: some View {
        HStack(spacing: 8) {
            if shape.isForCables {
                ForEach([LabelSpec.Shape.flag, .wrap], id: \.self) { s in
                    PictureButton(title: s == .flag ? "Flag" : "Wrap", help: s == .flag ? "Sticks out from the cable" : "Lies flat, for tight spots", isOn: shape == s, width: 44) {
                        withAnimation(.snappy) { doc.design.shape = s }
                    } picture: { ShapePicture(shape: s) }
                }
                Divider().frame(height: 40).padding(.horizontal, 2)
                ForEach(Document.cables, id: \.name) { c in
                    PictureButton(title: c.name, help: "About \(Int(c.mm)) mm thick", isOn: nearest == c.name, width: 58) {
                        withAnimation(.snappy) { doc.setCable(c.mm) }
                    } picture: { CableLine(thickness: c.mm * 1.7) }
                }
                Divider().frame(height: 40).padding(.horizontal, 2)
            }
            if let label { MountPicture(shape: shape, label: label, cableMm: doc.cable(doc.row)).opacity(doc.isEmpty(doc.row) ? 0.5 : 1) }
        }.padding(8).card().fixedSize()
    }
    private var nearest: String? {
        let mm = doc.cable(doc.row)
        return Document.cables.min { abs($0.mm - mm) < abs($1.mm - mm) }?.name
    }
}

private struct FoldLine: View {
    var body: some View { Rectangle().fill(.blue).frame(width: 2.5) }
}

struct CableLine: View {
    var thickness: Double, isUpright = false
    var body: some View {
        Rectangle().fill(LinearGradient(colors: [Color(white: 0.5), Color(white: 0.25), Color(white: 0.1)], startPoint: isUpright ? .leading : .top, endPoint: isUpright ? .trailing : .bottom))
            .frame(width: isUpright ? thickness : nil, height: isUpright ? nil : thickness)
    }
}

private struct ShapePicture: View {
    let shape: LabelSpec.Shape
    private func tape(_ width: Double) -> some View {
        Rectangle().fill(.white).overlay(Rectangle().stroke(.gray.opacity(0.7))).overlay { Text("A").font(.system(size: 9, weight: .bold)).foregroundStyle(.black) }.frame(width: width, height: 13)
    }
    var body: some View {
        if shape == .flag {
            HStack(spacing: 0) {
                CableLine(thickness: 6, isUpright: true).overlay { Rectangle().fill(.white).frame(height: 13) }
                tape(24)
            }
        } else { CableLine(thickness: 13).overlay { tape(18) } }
    }
}

/// The label in place, to scale: on its cable, or over the edge of a page.
struct MountPicture: View {
    let shape: LabelSpec.Shape
    let label: RenderedLabel
    let cableMm: Double
    /// Points per mm.
    private var k: Double { min(3.2, 48 / Double(label.tapeMm), 150 / max(1, Tape.mm(fromDots: label.bitmap.width) / 2)) }

    var body: some View {
        let tape = Double(label.tapeMm) * k
        Group {
            switch shape {
            case .flag:
                HStack(spacing: 0) {
                    CableLine(thickness: cableMm * k, isUpright: true).frame(height: 56)
                        .overlay { Rectangle().fill(.white).overlay(LinearGradient(colors: [.black.opacity(0.25), .clear, .black.opacity(0.1)], startPoint: .leading, endPoint: .trailing)).overlay { FoldLine() }.frame(height: tape) }
                    if let f = label.faces.last, let i = image((f.lowerBound - Tape.dots(fromMm: 1.5))..<label.bitmap.width) { tapeImage(i, tape) }
                }
            case .wrap:
                let across = max(cableMm * k, 24)
                CableLine(thickness: across).frame(width: 120)
                    .overlay {
                        ZStack {
                            Color.white
                            if let f = label.faces.first, let i = image(f) {
                                Image(decorative: i, scale: 1).resizable().scaledToFit().rotationEffect(.degrees(-90))
                                    .frame(width: across, height: across)
                            }
                            LinearGradient(colors: [.black.opacity(0.12), .clear, .black.opacity(0.25)], startPoint: .top, endPoint: .bottom)
                        }.frame(width: min(90, tape * across / (cableMm * k)), height: across).clipped()
                    }
            case .tab:
                if let f = label.faces.first, let i = image(0..<(f.upperBound + Tape.dots(fromMm: 1.5))) {
                    let stuck = Tape.mm(fromDots: f.lowerBound) * k
                    HStack(spacing: 0) {
                        Color(red: 0.93, green: 0.82, blue: 0.55).frame(width: 60 + stuck, height: 56)
                        tapeImage(i, tape).overlay(alignment: .trailing) { FoldLine() }.padding(.leading, -stuck)
                    }
                }
            }
        }.frame(height: 56).accessibilityHidden(true)
    }

    private func tapeImage(_ i: CGImage, _ tape: Double) -> some View {
        Image(decorative: i, scale: 1).resizable().frame(width: tape * Double(i.width) / Double(i.height), height: tape).overlay(Rectangle().stroke(.gray.opacity(0.6)))
    }
    /// Some columns of the label, over the full width of the tape.
    private func image(_ x: Range<Int>) -> CGImage? {
        guard let i = label.previewImage(scale: 2) else { return nil }
        return i.cropping(to: CGRect(x: x.lowerBound * 2, y: 0, width: x.count * 2, height: i.height))
    }
}
