import Foundation

/// A bounded snapshot of prior dialogue, taken before adding the current turn.
public struct CoachConversationHistory: Equatable {
    public static let maxTurns = 12
    public static let maxHistoryBytes = 24 * 1024
    public static let maxRequestTextBytes = 128 * 1024

    public struct Turn: Equatable {
        public let role: String
        public let text: String
        public let localOnly: Bool

        public init(role: String, text: String, localOnly: Bool = false) {
            self.role = role
            self.text = text
            self.localOnly = localOnly
        }
    }

    public let turns: [Turn]
    public let wasClipped: Bool

    public init(priorTurns: [Turn]) {
        var newestFirst: [Turn] = []
        var remaining = Self.maxHistoryBytes
        var clipped = false

        for turn in priorTurns.reversed() {
            guard !turn.localOnly, turn.role == "user" || turn.role == "assistant",
                  turn.text.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
            else { continue }
            let size = turn.text.utf8.count
            guard newestFirst.count < Self.maxTurns, size <= remaining else {
                clipped = true
                break
            }
            newestFirst.append(turn)
            remaining -= size
        }

        turns = newestFirst.reversed()
        wasClipped = clipped
    }

    /// Bound text independently of the optional image and provider-specific tokenization.
    public static func validateRequestText(_ components: [String]) throws {
        var remaining = maxRequestTextBytes
        for text in components {
            let size = text.utf8.count
            guard size <= remaining else { throw TextBudgetExceeded() }
            remaining -= size
        }
    }

    public struct TextBudgetExceeded: LocalizedError {
        public var errorDescription: String? {
            "The coach request exceeds the 128 KiB text limit. Shorten the question or start a fresh chat."
        }
    }
}
