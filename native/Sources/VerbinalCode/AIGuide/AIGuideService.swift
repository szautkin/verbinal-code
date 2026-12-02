import Foundation

/// One of the person's guides: a read-only tool every assistant sees, answering with standing instructions ("how we
/// name slabs here"). Verbinal's AIGuideToolEntry.
struct AIGuideEntry: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var description: String
    var body: String?

    /// What a call to this guide answers: the body if there is one, else the description.
    var callPayload: String {
        if let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return body }
        return description
    }
}

enum AIGuideError: LocalizedError, Equatable {
    case tooLong(field: String, limit: Int)
    case nameEmpty, nameTaken, nameCollidesWithTool, unknownTool(String), unknownGuide(String)

    var errorDescription: String? {
        switch self {
        case .tooLong(let field, let limit): "\(field) exceeds the \(limit)-character limit."
        case .nameEmpty: "Enter a name using letters, numbers, spaces, or underscores."
        case .nameTaken: "You already have a guide tool with this name."
        case .nameCollidesWithTool: "That name is already used by a built-in tool. Choose another."
        case .unknownTool(let name): "There is no tool called \(name)."
        case .unknownGuide(let name): "There is no guide called \(name) — list_guide_tools lists them."
        }
    }
}

/// What the person tells every assistant: their own guides, and their descriptions of Verbinal Code's tools (what an
/// assistant reads in tools/list). Kept across relaunches; a change reaches assistants on their next tools/list, and
/// connected ones are told (`tools/list_changed`). An assistant may only PROPOSE a change here — the kind "What every
/// assistant is told", which always waits for the person. Verbinal's AIGuideService (canfar-mac AIGuide/); plan G.
@MainActor
final class AIGuideService: ObservableObject {
    static let shared = AIGuideService(file: AppContainer.writableBase.appendingPathComponent("AIGuide/guide.json"))
    static let maxDescriptionChars = 600
    static let maxBodyChars = 4000

    @Published private(set) var overrides: [String: String] = [:]
    @Published private(set) var guides: [AIGuideEntry] = []
    /// The built-in tools' names: a guide may not take one, and only these may be re-described.
    var knownToolNames: Set<String> = []
    /// Told after every change — the server tells connected assistants their tool list changed.
    var onChange: (() -> Void)?
    private let file: URL?

    private struct Kept: Codable { var overrides: [String: String]; var guides: [AIGuideEntry] }

    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Kept.self, from: data) {
            overrides = kept.overrides
            guides = kept.guides
        }
    }

    func description(of tool: String, default def: String) -> String { overrides[tool] ?? def }
    func guide(named name: String) -> AIGuideEntry? { guides.first { $0.name == name } }
    /// A guide by its id or its name.
    func guide(_ idOrName: String) -> AIGuideEntry? {
        guides.first { $0.id.uuidString.caseInsensitiveCompare(idOrName) == .orderedSame || $0.name == Self.slug(idOrName) }
    }

    /// The person's guides as an assistant is told of them before anything else.
    var standingRules: String? {
        guard !guides.isEmpty else { return nil }
        let lines = guides.map { "- `\($0.name)` — \($0.description)" }.joined(separator: "\n")
        return """
        ## The person's standing rules — read these first
        They wrote these for every assistant that works in Verbinal Code. Call each by name for its whole text, and follow it.
        \(lines)
        """
    }

    /// The person's description of a tool; empty clears it.
    func setOverride(tool: String, description: String) throws {
        guard knownToolNames.isEmpty || knownToolNames.contains(tool) else { throw AIGuideError.unknownTool(tool) }
        let text = try validated(description, field: "Description", limit: Self.maxDescriptionChars)
        overrides[tool] = text.isEmpty ? nil : text
        saved()
    }

    func clearOverride(tool: String) {
        guard overrides.removeValue(forKey: tool) != nil else { return }
        saved()
    }

    @discardableResult
    func addGuide(name: String, description: String, body: String?) throws -> AIGuideEntry {
        let entry = AIGuideEntry(name: try validatedName(name, excluding: nil),
                                 description: try validated(description, field: "Description", limit: Self.maxDescriptionChars),
                                 body: try validatedBody(body))
        guides.append(entry)
        saved()
        return entry
    }

    func updateGuide(id: UUID, name: String, description: String, body: String?) throws {
        guard let i = guides.firstIndex(where: { $0.id == id }) else { throw AIGuideError.unknownGuide(id.uuidString) }
        guides[i] = AIGuideEntry(id: id, name: try validatedName(name, excluding: id),
                                 description: try validated(description, field: "Description", limit: Self.maxDescriptionChars),
                                 body: try validatedBody(body))
        saved()
    }

    func deleteGuide(id: UUID) {
        guard guides.contains(where: { $0.id == id }) else { return }
        guides.removeAll { $0.id == id }
        saved()
    }

    private func validatedName(_ raw: String, excluding id: UUID?) throws -> String {
        let slug = Self.slug(raw)
        guard !slug.isEmpty else { throw AIGuideError.nameEmpty }
        guard !knownToolNames.contains(slug) else { throw AIGuideError.nameCollidesWithTool }
        guard !guides.contains(where: { $0.name == slug && $0.id != id }) else { throw AIGuideError.nameTaken }
        return slug
    }

    private func validated(_ raw: String, field: String, limit: Int) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= limit else { throw AIGuideError.tooLong(field: field, limit: limit) }
        return trimmed
    }

    private func validatedBody(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = try validated(raw, field: "Instructions", limit: Self.maxBodyChars)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A tool name from what the person typed: lower-case letters and digits, words joined by `_`.
    nonisolated static func slug(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber { out.append(ch) }
            else if ch == " " || ch == "-" || ch == "_" || ch == "." { out.append("_") }
        }
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    private func saved() {
        if let file, let data = try? JSONEncoder().encode(Kept(overrides: overrides, guides: guides)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        onChange?()
    }
}
