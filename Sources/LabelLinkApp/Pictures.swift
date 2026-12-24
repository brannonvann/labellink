import LabelCore
import SwiftUI

extension Document.Finish {
    var title: String { switch self { case .each: "Cut"; case .strip: "Strip"; case .hold: "Hold" } }
    var help: String {
        switch self {
        case .each: "The printer cuts every label"
        case .strip: "One strip to cut with scissors. Labels can be shorter than 20 mm"
        case .hold: "The last label stays in the printer until the next print"
        }
    }
}

/// Always coloured, so it's the obvious thing to press.
struct BigButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.title2.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 24).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 10).fill(enabled ? Color.blue : Color.gray.opacity(0.5)).brightness(c.isPressed ? -0.1 : 0))
    }
}

struct PictureButton<P: View>: View {
    let title: String, help: String, isOn: Bool
    var width = 84.0
    let action: () -> Void
    @ViewBuilder let picture: () -> P

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                picture().frame(width: width, height: 24)
                Text(title).font(.callout.weight(isOn ? .semibold : .regular))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(isOn ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isOn ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(title).accessibilityHint(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A little piece of tape for the picture buttons.
struct Piece: View {
    var letter = "A", width = 26.0, lead = 0.0
    var body: some View {
        Text(letter).font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
            .padding(.trailing, lead).frame(width: width, height: 18)
            .background(Color.white).overlay(Rectangle().stroke(.gray.opacity(0.7), lineWidth: 1))
    }
}

struct Snip: View {
    var size = 11.0
    var body: some View { Image(systemName: "scissors").font(.system(size: size)).rotationEffect(.degrees(-90)).foregroundStyle(.red) }
}

struct DashedLine: View {
    var body: some View {
        GeometryReader { g in
            Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 0, y: g.size.height)) }.stroke(.black, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        }.frame(width: 1.5)
    }
}

struct FinishPicture: View {
    let finish: Document.Finish
    var body: some View {
        switch finish {
        case .each: HStack(spacing: 2) { Piece(); Snip(); Piece(letter: "B"); Snip() }
        case .strip:
            HStack(spacing: 0) { Piece(width: 22); DashedLine().frame(height: 18); Piece(letter: "B", width: 22); DashedLine().frame(height: 18); Piece(letter: "C", width: 22) }
        case .hold:
            HStack(spacing: 0) {
                Image(systemName: "printer.fill").font(.system(size: 20)).zIndex(1)
                Piece(letter: "A", width: 34).padding(.leading, -5)
            }
        }
    }
}

struct LeadPicture: View {
    let lead: Lead
    var body: some View {
        switch lead {
        case .even: Piece(width: 60)
        case .right: Piece(width: 46, lead: 20)
        case .cut: HStack(spacing: 2) { Piece(width: 30); Snip(); Piece(letter: "", width: 18).opacity(0.6) }
        }
    }
}

extension Tape {
    static func fullDots(_ tapeMm: Int) -> Double { Double(dots(fromMm: Double(tapeMm))) }
}

/// The tape bending at its fold: a shadow that isn't printed.
struct Crease: View {
    let label: RenderedLabel
    var body: some View {
        if let f = label.fold {
            GeometryReader { g in
                let x = g.size.width * (Double(f) + 1) / Double(label.bitmap.width), w = max(6, g.size.height * 0.35)
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .blue.opacity(0.28)], startPoint: .leading, endPoint: .trailing).frame(width: w)
                    LinearGradient(colors: [.blue.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing).frame(width: w)
                }.frame(height: g.size.height).offset(x: x - w)
            }.clipped().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct TapeImage: View {
    let label: RenderedLabel
    var height = 64.0

    var body: some View {
        if let i = label.previewImage(scale: 2) {
            let ratio = CGFloat(i.width) / CGFloat(i.height)
            // Long labels are squeezed to the window; the shape stays right.
            Image(decorative: i, scale: 2).resizable().aspectRatio(ratio, contentMode: .fit)
                .overlay(Crease(label: label))
                .overlay(Rectangle().stroke(.gray.opacity(0.6), lineWidth: 1))
                .frame(idealWidth: height * ratio, maxWidth: height * ratio, idealHeight: height)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        }
    }
}

/// Typing in one row shouldn't lay out every other label again.
@MainActor enum RenderCache {
    private struct Key: Hashable { var spec: LabelSpec; var tape: Int; var placement: Placement }
    private static var store: [Key: Result<RenderedLabel, Error>] = [:]

    static func render(_ spec: LabelSpec, _ tape: Int, _ placement: Placement) -> Result<RenderedLabel, Error> {
        let k = Key(spec: spec, tape: tape, placement: placement)
        if let r = store[k] { return r }
        let r = Result { try Renderer.render(spec, tapeMm: tape, placement: placement) }
        if store.count > 400 { store = [:] }
        store[k] = r
        return r
    }
}
