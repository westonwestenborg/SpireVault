import Foundation

/// A local reference snapshot for a verified Slay the Spire 2 install.
public struct CoachGameCatalog {
    public struct GameRelease: Decodable, Equatable {
        public let version: String
        public let commit: String
    }

    public struct Entry: Decodable, Equatable {
        public let kind: String
        public let id: String
        public let name: String
        public let character: String?
        public let description: String
        public let upgraded: String?
        public let upgradeChanges: String?
        public let eligibility: String?
    }

    private struct Snapshot: Decodable {
        let formatVersion: Int
        let gameVersion: String
        let gameCommit: String
        let sourceCommit: String
        let entries: [Entry]
    }

    public let sourceCommit: String
    private let ids: [String: Entry]
    private let names: [String: [Entry]]

    public init?(data: Data, release: GameRelease) {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.formatVersion == 1,
              snapshot.gameVersion == release.version, snapshot.gameCommit == release.commit
        else { return nil }
        sourceCommit = snapshot.sourceCommit
        var ids: [String: Entry] = [:]
        for entry in snapshot.entries {
            ids[Self.key(entry.kind, entry.id)] = entry
        }
        self.ids = ids
        names = Dictionary(grouping: snapshot.entries, by: { Self.title($0.name) })
    }

    public func definition(kind: String, id: String) -> Entry? {
        ids[Self.key(kind, Self.splitUpgrade(id).name)]
    }

    /// Exact OCR titles first. User questions match complete words, never substrings.
    /// Do not resolve ambiguous same-title cards without the correct character.
    public func visibleReferences(
        titles: [String], question: String, character: String?
    ) -> [(entry: Entry, level: Int)] {
        var matches: [(entry: Entry, level: Int)] = []
        var seen: Set<String> = []
        func collect(_ title: String, level: Int) {
            guard let candidates = names[title] else { return }
            for (kind, entries) in Dictionary(grouping: candidates, by: \.kind).sorted(by: { $0.key < $1.key }) {
                let entry: Entry?
                if entries.count == 1 {
                    entry = entries.first
                } else {
                    let relevant = entries.filter { $0.character.map(Self.title) == character.map(Self.title) }
                    entry = kind == "card" && relevant.count == 1 && character != nil ? relevant.first : nil
                }
                if let entry, seen.insert("\(kind):\(entry.id):\(level)").inserted {
                    matches.append((entry, level))
                }
            }
        }
        for line in titles.prefix(100) {
            let parsed = Self.splitUpgrade(line)
            collect(Self.title(parsed.name), level: parsed.level)
        }
        let phrase = " " + Self.title(question) + " "
        if phrase.count > 2 {
            let writtenTitles = names.keys
                .filter { $0.count >= 3 && phrase.contains(" \($0) ") }
                .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
            for title in writtenTitles {
                collect(title, level: 0)
            }
        }
        return Array(matches.prefix(14))
    }

    public func promptBlock(
        deck: [String], relics: [String], potions: [String], enchantments: [String],
        character: String?, mode: String?, ascension: Int?,
        question: String, visibleTitles: [String]
    ) -> String {
        var lines: [String] = []
        let screenMatches = visibleReferences(titles: visibleTitles, question: question, character: character)
        if !screenMatches.isEmpty {
            lines.append("Matched visible or named definitions (candidate matches, not verified offers):")
            for match in screenMatches {
                lines.append(render(match.entry, level: match.level))
            }
        }
        var owned: [String] = []
        var missing: [String] = []
        for (kind, items) in [("card", deck), ("relic", relics), ("potion", potions), ("enchantment", enchantments)] {
            var seen: Set<String> = []
            for raw in items where seen.insert(raw).inserted {
                let item = Self.splitUpgrade(raw)
                if let entry = definition(kind: kind, id: item.name) {
                    owned.append(render(entry, level: item.level))
                } else {
                    missing.append("\(kind) \(raw)")
                }
            }
        }
        if !owned.isEmpty {
            lines.append("Owned definitions (card quantities are in the save snapshot):")
            lines += owned
        }
        if let character, let entry = definition(kind: "character", id: character) {
            lines.append(render(entry, level: 0))
        }
        if let mode, let entry = definition(kind: "mode", id: mode) {
            lines.append(render(entry, level: 0))
        }
        if let ascension, ascension >= 0, ascension <= 10 {
            for level in 0...ascension {
                let id = String(format: "LEVEL_%02d", level)
                if let entry = definition(kind: "ascension", id: id) {
                    lines.append("Ascension \(level): " + entry.description)
                }
            }
        }
        if !missing.isEmpty {
            lines.append("Missing owned definitions: " + missing.joined(separator: ", "))
        }
        var result: [String] = []
        var size = 0
        for line in lines {
            size += line.count + 1
            if size > 15_000 {
                result.append("Reference excerpt ended at its size limit; some entries were omitted.")
                break
            }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    private func render(_ entry: Entry, level: Int) -> String {
        let name = entry.name + (level > 0 ? (level == 1 ? "+" : "+\(level)") : "")
        var facts = entry.description.isEmpty ? "Effect text unavailable." : entry.description
        if entry.kind == "card", level > 0 { facts = "Base card: " + facts }
        if let upgraded = entry.upgraded, !upgraded.isEmpty {
            facts += " Upgrade text: \(upgraded)"
        }
        if let changes = entry.upgradeChanges, !changes.isEmpty {
            facts += " Upgrade changes: \(changes)."
        }
        if let eligibility = entry.eligibility, !eligibility.isEmpty {
            facts += " Relic pool eligibility (not actual offers): \(eligibility)"
        }
        if level > 1 {
            facts += " Higher upgrade levels: only the first upgrade is sourced."
        }
        return "- \(name) [\(entry.kind)]: " + String(facts.prefix(1_000))
    }

    private static func key(_ kind: String, _ raw: String) -> String {
        let prefix = kind + "."
        let id = raw.lowercased()
        return kind + ":" + title(id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id)
            .replacingOccurrences(of: " ", with: "")
    }

    private static func splitUpgrade(_ name: String) -> (name: String, level: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let plus = trimmed.lastIndex(of: "+") else { return (trimmed, 0) }
        let suffix = trimmed[trimmed.index(after: plus)...]
        guard suffix.allSatisfy(\.isNumber) else { return (trimmed, 0) }
        return (String(trimmed[..<plus]), Int(suffix) ?? 1)
    }

    private static func title(_ raw: String) -> String {
        raw.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}
