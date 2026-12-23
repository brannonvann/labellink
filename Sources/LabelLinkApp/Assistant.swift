import Foundation
import LabelCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence, on Macs that have it. The model runs on this Mac and nothing is sent anywhere.
/// Where it's missing or turned off, `isAvailable` is false and the window doesn't show it.
@MainActor enum Assistant {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Labels for a request such as "my spice rack". With labels already there, it can change those: "in Spanish".
    static func labels(for request: String, current: [String]) async throws -> [String] {
        let have = current.isEmpty ? "" : "\nThe labels now:\n" + current.prefix(100).joined(separator: "\n")
        let found = try await ask("""
            You write the text for sticky labels printed on narrow tape. Each label is one to four words: the name of the thing it goes on, and nothing else. \
            No numbering, explanations or duplicates. Start each with a capital letter. Name the things in the place, never the place itself: for "my desk drawers", give Pens, Chargers, Stamps. Give 8 to 15 labels unless a number is asked for. \
            If labels are given and the request is to change them, return all of them, changed. Otherwise make new ones for the request.
            """, "Request: \(request)\(have)")
        var all = found.flatMap { Batch.range(in: $0) ?? [$0] }
        // The small model sometimes starts with the words of the request.
        let asked = Set(request.lowercased().split { !$0.isLetter }.map(String.init))
        let own = all.drop { asked.contains($0.lowercased()) }
        if own.count >= 5 { all = Array(own) }
        all = all.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        guard !all.isEmpty else { throw LabelError("No labels came back. Try other words.") }
        return Array(all.prefix(PrintJob.maxLabels))
    }

    /// Fixes reading mistakes in lines from a photo. Gives the lines back as they were if the result strays from them.
    static func tidy(_ lines: [String]) async -> [String] {
        guard isAvailable, lines.count < 100, let fixed = try? await ask("""
            These lines were read from a photo of a list and will become labels. Return one label for each item, in the same order. \
            Fix obvious reading mistakes, and leave out page titles and stray marks. Never add items.
            """, lines.joined(separator: "\n")) else { return lines }
        func words(_ l: [String]) -> [String] { l.joined(separator: " ").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let known = Set(words(lines)), now = words(fixed)
        guard !fixed.isEmpty, fixed.count <= lines.count, fixed.count * 2 >= lines.count, now.filter(known.contains).count * 10 >= now.count * 6 else { return lines }
        return fixed
    }

    private static func ask(_ instructions: String, _ prompt: String) async throws -> [String] {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let list = DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self))
            let root = DynamicGenerationSchema(name: "Labels", properties: [.init(name: "labels", description: "The text of each label", schema: list)])
            let session = LanguageModelSession(instructions: instructions)
            let reply: GeneratedContent
            do { reply = try await session.respond(to: prompt, schema: GenerationSchema(root: root, dependencies: []), options: GenerationOptions(sampling: .greedy)).content }
            catch let e as LanguageModelSession.GenerationError {
                if case .guardrailViolation = e { throw LabelError("Apple Intelligence won't answer that. Try other words.") }
                throw e
            }
            var seen: Set<String> = []
            return try reply.value([String].self, forProperty: "labels").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        #endif
        throw LabelError("Apple Intelligence isn't available on this Mac.")
    }
}
