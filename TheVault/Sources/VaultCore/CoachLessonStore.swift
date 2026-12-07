import Foundation

public struct CoachLesson: Codable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let source: String?
    public let version: String
    public let commit: String
    public let character: String?
    public let createdAt: Date
}

/// Read and update a small local list. The coach serializes writes on the main actor.
public struct CoachLessonStore {
    public static let textLimit = 500
    public static let sourceLimit = 1_000
    private let file: URL

    public init(file: URL) { self.file = file }

    public enum StoreError: LocalizedError {
        case empty, tooLong, full, missing, unknownRelease, duplicate

        public var errorDescription: String? {
            switch self {
            case .empty: return "Write a lesson first."
            case .tooLong: return "Shorten the lesson or source before saving."
            case .full: return "Delete a lesson before saving another. The limit is 100 lessons."
            case .missing: return "This lesson is no longer saved."
            case .unknownRelease: return "Launch Slay the Spire 2 so the Coach can identify the patch."
            case .duplicate: return "That lesson is already saved."
            }
        }
    }

    public func load() throws -> [CoachLesson] {
        do {
            return try JSONDecoder().decode([CoachLesson].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    public func save(
        text: String, source: String, release: CoachGameCatalog.GameRelease?,
        character: String?, editing id: UUID? = nil
    ) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoreError.empty }
        guard text.count <= Self.textLimit, source.count <= Self.sourceLimit else { throw StoreError.tooLong }
        var lessons = try load()
        let index = id.flatMap { id in lessons.firstIndex { $0.id == id } }
        if id != nil, index == nil { throw StoreError.missing }
        let original = index.map { lessons[$0] }
        guard let version = original?.version ?? release?.version,
              let commit = original?.commit ?? release?.commit else { throw StoreError.unknownRelease }
        let lesson = CoachLesson(
            id: original?.id ?? UUID(), text: text, source: source.isEmpty ? nil : source,
            version: version, commit: commit,
            character: original == nil ? character?.lowercased() : original?.character,
            createdAt: original?.createdAt ?? Date()
        )
        let duplicate = lessons.contains {
            $0.id != lesson.id && $0.text == lesson.text && $0.source == lesson.source &&
                $0.version == lesson.version && $0.commit == lesson.commit && $0.character == lesson.character
        }
        if duplicate {
            if index != nil { throw StoreError.duplicate }
            return
        }
        if let index { lessons[index] = lesson }
        else {
            guard lessons.count < 100 else { throw StoreError.full }
            lessons.insert(lesson, at: 0)
        }
        try write(lessons)
    }

    public func delete(id: UUID) throws {
        let lessons = try load()
        let remaining = lessons.filter { $0.id != id }
        if remaining.count != lessons.count { try write(remaining) }
    }

    /// Prefer lessons matching a question or current cards, then character-specific guidance.
    public static func relevant(
        _ lessons: [CoachLesson], release: CoachGameCatalog.GameRelease, character: String?, terms: [String]
    ) -> [CoachLesson] {
        let keywords = words(terms.joined(separator: " "))
        let character = character?.lowercased()
        return lessons.compactMap { lesson -> (CoachLesson, Int)? in
            guard lesson.version == release.version, lesson.commit == release.commit,
                  lesson.character == nil || lesson.character == character else { return nil }
            let matchingWords = keywords.intersection(words(lesson.text)).count
            let characterMatch = lesson.character != nil
            guard matchingWords > 0 || characterMatch else { return nil }
            return (lesson, 2 * matchingWords + (characterMatch ? 1 : 0))
        }.sorted {
            $0.1 == $1.1 ? $0.0.createdAt > $1.0.createdAt : $0.1 > $1.1
        }.prefix(3).map(\.0)
    }

    private static func words(_ text: String) -> Set<Substring> {
        let ignored: Set<Substring> = ["about", "after", "before", "could", "should", "their", "there",
                                      "these", "think", "those", "using", "what", "when", "where", "which", "with", "would"]
        return Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 4 })
            .subtracting(ignored)
    }

    private func write(_ lessons: [CoachLesson]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(lessons).write(to: file, options: .atomic)
    }
}
