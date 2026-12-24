import LabelCore
import SwiftUI

extension View {
    /// The rounded text field style stays one line high on macOS, so fields that take several lines get their own frame.
    func multilineBox() -> some View {
        textFieldStyle(.plain).lineLimit(1...8).padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
            // Return makes a second line, as in any text box.
            .onKeyPress(.return) { NSApp.sendAction(#selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil) ? .handled : .ignored }
    }
}

/// Turns an optional value into a binding with a default.
func or<T>(_ b: Binding<T?>, _ d: T) -> Binding<T> { Binding(get: { b.wrappedValue ?? d }, set: { b.wrappedValue = $0 }) }

struct StylePanel: View {
    @ObservedObject var doc: Document
    var templates: [String] = []
    var tapeMm = 12

    var body: some View {
        ScrollViewReader { reader in ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // The same words in another design.
                DisclosureGroup("Design") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible())], alignment: .leading, spacing: 2) { DesignTiles(templates: templates, tapeMm: tapeMm) { doc.open($0) } }
                }
                ForEach(doc.design.elements.indices, id: \.self) { i in
                    let e = doc.design.elements[i]
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            if e.field != nil || e.content.map({ !$0.contains("{{") }) == true {
                                Picker("Content", selection: Binding(get: { e.field == nil }, set: { doc.setShared(i, $0) })) {
                                    Text("Each its own").tag(false); Text("All the same").tag(true)
                                }.pickerStyle(.segmented).labelsHidden()
                            }
                            ElementEditor(element: Binding(
                                get: { i < doc.design.elements.count ? doc.design.elements[i] : .text("") },
                                set: { if i < doc.design.elements.count { doc.design.elements[i] = $0 } }))
                        }.padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor.opacity(doc.selected == i && doc.design.elements.count > 1 ? 1 : 0), lineWidth: 2).padding(-4))
                    } label: {
                        HStack {
                            Label(e.type.title, systemImage: e.type.symbol).font(.headline)
                            Spacer()
                            if doc.design.elements.count > 1 {
                                Button { doc.movePart(i, to: i - 1) } label: { Image(systemName: "arrow.left") }.disabled(i == 0).help("Move left").accessibilityLabel("Move left")
                                Button { doc.removePart(i) } label: { Image(systemName: "trash") }.help("Remove").accessibilityLabel("Remove")
                            }
                        }.buttonStyle(.borderless)
                    }.id(i)
                }
                Picker("Border", selection: or($doc.design.border, .none)) { ForEach(LabelSpec.Border.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                if doc.finish != .strip {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Blank ends")
                        HStack(spacing: 6) {
                            ForEach([(Lead.even, "Even"), (.right, "Right"), (.cut, "Cut off")], id: \.0) { l, t in
                                PictureButton(title: t, help: t, isOn: doc.lead == l, width: 72) { doc.lead = l } picture: { LeadPicture(lead: l) }
                            }
                        }
                    }
                }
                optionalLength("Length", $doc.design.lengthMm, 50, (doc.finish == .strip ? 3 : 20)...1000)
                DisclosureGroup("More") {
                    VStack(alignment: .leading, spacing: 10) {
                        number("Margin", or($doc.design.marginMm, 2), 0...50)
                        number("Gap", or($doc.design.gapMm, 2), 0...50)
                        Picker("Position", selection: or($doc.design.align, .center)) { ForEach(Element.Align.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                        Toggle("White on black", isOn: or($doc.design.inverted, false))
                        Toggle("Mirror", isOn: or($doc.design.mirror, false))
                        Toggle("Upside down", isOn: or($doc.design.rotate180, false))
                    }.padding(.top, 8)
                }
            }.padding(14)
        }.onChange(of: doc.selected) { _, i in if let i { withAnimation { reader.scrollTo(i) } } } }
    }

    private func number(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        HStack { Text(t); Spacer(); TextField(t, value: v, format: .number).labelsHidden().frame(width: 56).multilineTextAlignment(.trailing)
            Stepper(t, value: v, in: r).labelsHidden(); Text("mm") }
    }
    private func optionalLength(_ t: String, _ v: Binding<Double?>, _ d: Double, _ r: ClosedRange<Double>) -> some View {
        HStack {
            Toggle(t, isOn: Binding(get: { v.wrappedValue != nil }, set: { v.wrappedValue = $0 ? d : nil }))
            Spacer()
            if v.wrappedValue != nil { TextField(t, value: or(v, d), format: .number).labelsHidden().frame(width: 56); Stepper(t, value: or(v, d), in: r).labelsHidden(); Text("mm") }
        }
    }
}

struct ElementEditor: View {
    @Binding var element: Element
    private static let fonts = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Content with its own column is typed in the list.
            if let c = element.content, element.field == nil, !c.hasPrefix("WIFI:") {
                TextField(element.type.title, text: or($element.content, ""), axis: .vertical).multilineBox()
            }
            switch element.type {
            case .text:
                Picker("Font", selection: or($element.font, Renderer.defaultFont)) { ForEach(Self.fonts, id: \.self) { Text($0).tag($0) } }.labelsHidden()
                HStack(spacing: 4) {
                    icon("Bold", "bold", or($element.bold, false)); icon("Italic", "italic", or($element.italic, false)); icon("Underline", "underline", or($element.underline, false))
                    icon("Sideways", "rotate.right", Binding(get: { (element.rotate ?? 0) % 180 != 0 }, set: { element.rotate = $0 ? 90 : nil }))
                    Spacer()
                    Picker("Lines", selection: or($element.align, .center)) {
                        ForEach(Element.Align.allCases, id: \.self) { Image(systemName: "text.align\($0.rawValue)").accessibilityLabel($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                HStack {
                    Picker("Size", selection: Binding(get: { element.sizeMm != nil }, set: { element.sizeMm = $0 ? 4 : nil })) { Text("Fill").tag(false); Text("Size").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if element.sizeMm != nil { Stepper("\(element.sizeMm ?? 4, specifier: "%.1f") mm", value: or($element.sizeMm, 4), in: 1...18, step: 0.5) }
                }
            case .barcode:
                Picker("Type", selection: or($element.symbology, .code128)) { ForEach(Barcode.Symbology.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Toggle("Show value", isOn: or($element.showText, true))
                Stepper("Bar width \(element.moduleDots ?? 2)", value: or($element.moduleDots, 2), in: 1...6)
            case .image:
                Text((element.path as NSString?)?.lastPathComponent ?? "Picture").lineLimit(1)
                Toggle("Photo", isOn: or($element.dither, false))
            case .qr, .space, .line, .row, .stack: EmptyView()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ title: String, _ symbol: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { Image(systemName: symbol) }.toggleStyle(.button).help(title).accessibilityLabel(title)
    }
}
