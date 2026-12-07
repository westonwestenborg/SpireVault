import XCTest
@testable import VaultCore

final class CoachGuidanceTests: XCTestCase {
    func testAssistUsesTheSamePayloadContractAsEachSpecialist() {
        let assist = CoachGuidance.assist(hasScreenshot: true)
        for decision in CoachGuidance.Decision.allCases {
            let contract = decision.payload.schema
            XCTAssertEqual(assist.components(separatedBy: contract).count, 2)
            XCTAssertTrue(assist.contains("\(decision.rawValue) → \(decision.payload.rawValue)"))
            for hasScreenshot in [true, false] {
                let specialist = CoachGuidance.specialist(decision, hasScreenshot: hasScreenshot)
                XCTAssertEqual(specialist.components(separatedBy: contract).count, 2)
                XCTAssertTrue(specialist.hasPrefix(decision.question))
            }
        }
        XCTAssertEqual(CoachGuidance.Decision.cardReward.payload, CoachGuidance.Decision.bossRelic.payload)
    }

    func testAssistWithoutScreenshotRequestsOnlyAnUnstructuredPhaseSummary() {
        let assist = CoachGuidance.assist(hasScreenshot: false)
        XCTAssertTrue(assist.hasSuffix(#"Return "phase" (the string "other") and "summary" only."#))
        for payload in CoachGuidance.Payload.allCases {
            XCTAssertFalse(assist.contains(payload.schema))
        }
    }

    func testCustomInstructionsPreserveTheRulesAndExistingCharacterLimit() {
        let baseline = CoachGuidance.systemPrompt(customInstructions: "")
        XCTAssertEqual(CoachGuidance.systemPrompt(customInstructions: " \n\t"), baseline)

        let allowed = String(repeating: "🧊", count: 800)
        let customized = CoachGuidance.systemPrompt(customInstructions: " \n\(allowed)extra ")
        XCTAssertEqual(customized, baseline + "\n\nAdditional player-supplied instructions:\n" + allowed)
    }
}
