import XCTest
@testable import VaultCore

final class CoachConversationHistoryTests: XCTestCase {
    func testSnapshotExcludesAppendedQuestionAndPlaceholderAndRetainsLastAnswer() {
        var messages = [
            turn("user", "Which way?"),
            turn("assistant", "Take the left path."),
            turn("tracker", "Reached floor 7"),
        ]
        let prior = CoachConversationHistory(priorTurns: messages)
        messages += [turn("user", "What about this shop?"), turn("assistant", "")]
        XCTAssertEqual(prior.turns, Array(messages.prefix(2)))
        XCTAssertFalse(prior.wasClipped)
    }

    func testHistoryLimitCountsOnlyNonblankConversationTurns() {
        let messages = (0...12).flatMap { index in
            [turn("user", "Question \(index)"), turn("tracker", "New floor"), turn("assistant", " \n\t")]
        }
        let history = CoachConversationHistory(priorTurns: messages)
        XCTAssertEqual(history.turns.map(\.text), (1...12).map { "Question \($0)" })
        XCTAssertTrue(history.wasClipped)
    }

    func testHistoryUsesUTF8BytesAndKeepsCompleteRecentTurns() {
        let exactLimit = String(repeating: "🧊", count: CoachConversationHistory.maxHistoryBytes / 4)
        let history = CoachConversationHistory(priorTurns: [
            turn("user", "Earlier prompt"),
            turn("assistant", exactLimit),
        ])
        XCTAssertEqual(history.turns.map(\.text), [exactLimit])
        XCTAssertTrue(history.wasClipped)
        XCTAssertEqual(history.turns[0].text.utf8.count, CoachConversationHistory.maxHistoryBytes)

        let larger = CoachConversationHistory(priorTurns: [
            turn("user", "Earlier prompt"),
            turn("assistant", exactLimit + "é"),
        ])
        XCTAssertTrue(larger.turns.isEmpty)
        XCTAssertTrue(larger.wasClipped)
    }

    func testLocalRejectionsAndErrorsDoNotDisplacePreviousDialogue() {
        let rejectedQuestion = String(repeating: "🧊", count: CoachConversationHistory.maxRequestTextBytes)
        let previous = [turn("user", "What did I take?"), turn("assistant", "You took Haze.")]
        let history = CoachConversationHistory(priorTurns: previous + [
            .init(role: "user", text: rejectedQuestion, localOnly: true),
            .init(role: "assistant", text: "The request exceeds the text limit.", localOnly: true),
        ])
        XCTAssertEqual(history.turns, previous)
        XCTAssertFalse(history.wasClipped)
    }

    func testRejectsOversizedCurrentTextWithoutChangingComponents() {
        let fitting = String(repeating: "a", count: CoachConversationHistory.maxRequestTextBytes - 4)
        let question = "🧊"
        XCTAssertNoThrow(try CoachConversationHistory.validateRequestText([fitting, question]))
        XCTAssertThrowsError(try CoachConversationHistory.validateRequestText([fitting, question, "x"]))
        XCTAssertEqual(question, "🧊")
    }

    private func turn(_ role: String, _ text: String) -> CoachConversationHistory.Turn {
        .init(role: role, text: text)
    }
}
