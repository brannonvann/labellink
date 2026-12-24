import AppIntents
import LabelCore

/// Actions for Shortcuts, Siri and Spotlight.
struct DesignEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Design"
    static let defaultQuery = DesignQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

    /// Designs with one thing to say; the rest, such as today's date, fills itself in.
    static func all() -> [DesignEntity] {
        let ready = Starter.all().filter { Set($0.design.fields).subtracting($0.defaults.keys).count == 1 }.map(\.title)
        let saved = TemplateStore().names().filter { n in (try? TemplateStore().load(n)).map { $0.fields.count == 1 } ?? false }
        return (ready + saved.filter { !ready.contains($0) }).map { DesignEntity(id: $0) }
    }
}

struct DesignQuery: EntityStringQuery {
    func entities(for ids: [String]) async throws -> [DesignEntity] { DesignEntity.all().filter { ids.contains($0.id) } }
    func entities(matching s: String) async throws -> [DesignEntity] { DesignEntity.all().filter { $0.id.localizedCaseInsensitiveContains(s) } }
    func suggestedEntities() async throws -> [DesignEntity] { DesignEntity.all() }
}

@MainActor private func printNow(_ texts: [String], _ design: DesignEntity?, _ copies: Int) async throws -> String {
    var r = JobRequest()
    if let name = design?.id {
        let starter = TemplateStore().names().contains(name) ? nil : Starter.all().first { $0.title == name }
        let fields = try (starter?.design ?? TemplateStore().load(name)).fields.filter { starter?.defaults[$0] == nil }
        r.template = name
        r.rows = texts.map { t in Dictionary(fields.map { ($0, t) }, uniquingKeysWith: { a, _ in a }) }
    } else { r.texts = texts }
    r.copies = copies
    let service = PrintService.shared
    let id = try service.submit(r.resolve())
    if let sets = try? r.sets() { Library.shared.addPrinted(sets) }
    _ = await wait(600) { service.job(id)?.isFinished ?? true }
    guard let j = service.job(id), j.state == .done else { throw LabelError(service.job(id)?.message ?? "It didn't print.") }
    return j.total == 1 ? "Printed." : "Printed \(j.total) labels."
}

struct PrintLabelIntent: AppIntent {
    static let title: LocalizedStringResource = "Print Label"
    static let description = IntentDescription("Prints text on the label printer. Each text becomes a label.")
    @Parameter(title: "Text", requestValueDialog: "What should it say?") var texts: [String]
    @Parameter(title: "Design") var design: DesignEntity?
    @Parameter(title: "Copies", default: 1, inclusiveRange: (1, 50)) var copies: Int
    static var parameterSummary: some ParameterSummary { Summary("Print \(\.$texts) as \(\.$design)") { \.$copies } }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try await printNow(texts, design, copies))")
    }
}

struct PrintSetIntent: AppIntent {
    static let title: LocalizedStringResource = "Print Label Set"
    static let description = IntentDescription("Prints a set such as Bin 1-20, A1-C4 or Mon-Fri.")
    @Parameter(title: "Set", requestValueDialog: "Which set? For example, Bin 1 to 20.") var range: String
    @Parameter(title: "Design") var design: DesignEntity?
    static var parameterSummary: some ParameterSummary { Summary("Print the set \(\.$range) as \(\.$design)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let l = Batch.range(in: range) else { throw LabelError("\"\(range)\" isn't a set. Try Bin 1-20.") }
        return .result(dialog: "\(try await printNow(l, design, 1))")
    }
}

struct LabelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PrintLabelIntent(), phrases: ["Print a label with \(.applicationName)", "Print a \(\.$design) label with \(.applicationName)"],
                    shortTitle: "Print Label", systemImageName: "tag")
        AppShortcut(intent: PrintSetIntent(), phrases: ["Print a label set with \(.applicationName)"], shortTitle: "Print Label Set", systemImageName: "square.stack")
    }
}
