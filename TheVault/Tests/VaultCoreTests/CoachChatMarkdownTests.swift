import Foundation
import XCTest
@testable import VaultCore

final class CoachChatMarkdownTests: XCTestCase {
    func testFormatsAdviceWithoutCollapsingListLines() {
        let result = CoachChatMarkdown.render("**Take Anger.**\n\n- It costs *zero* energy.\n- Play it after `Bash`.")

        XCTAssertEqual(String(result.characters), "Take Anger.\n\n- It costs zero energy.\n- Play it after Bash.")
        XCTAssertEqual(result.runs.first(where: { $0.inlinePresentationIntent == .stronglyEmphasized }).map {
            String(result.characters[$0.range])
        }, "Take Anger.")
        XCTAssertTrue(result.runs.contains { $0.inlinePresentationIntent == .emphasized })
        XCTAssertTrue(result.runs.contains { $0.inlinePresentationIntent == .code })
    }

    func testIncompleteStreamingMarkupRemainsVisible() {
        let result = CoachChatMarkdown.render("**Take Anger.**\n\nThen *upgrade")

        XCTAssertEqual(String(result.characters), "Take Anger.\n\nThen *upgrade")
        XCTAssertTrue(result.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    func testOnlyWebLinksRemainClickable() {
        let result = CoachChatMarkdown.render("[Guide](https://example.com) [File](file:///etc/hosts) ![Card](https://example.com/card.png)")

        XCTAssertEqual(String(result.characters), "Guide File Card")
        XCTAssertEqual(result.runs.compactMap { $0.link?.absoluteString }, ["https://example.com"])
        XCTAssertTrue(result.runs.allSatisfy { $0.imageURL == nil })
    }
}
