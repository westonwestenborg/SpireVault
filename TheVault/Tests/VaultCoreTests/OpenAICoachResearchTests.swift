import Foundation
import XCTest
@testable import VaultCore

final class OpenAICoachResearchTests: XCTestCase {
    func testResearchRequestIncludesOnlyPublicQuestionAndRelease() throws {
        let release = try JSONDecoder().decode(CoachGameCatalog.GameRelease.self, from: Data(
            #"{"version":"v0.114.0","commit":"a7b9a9c0"}"#.utf8
        ))
        let request = try OpenAICoachResearch.request(
            apiKey: "test", question: "What makes Defect Frost scale?", release: release
        )
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.timeoutInterval, 60)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        XCTAssertEqual(Set(json.keys), Set([
            "model", "input", "instructions", "tools", "tool_choice", "max_tool_calls",
            "max_output_tokens", "reasoning", "store", "service_tier",
        ]))
        XCTAssertEqual(json["input"] as? String,
                       "Installed Slay the Spire 2 build: v0.114.0, game commit a7b9a9c0\n\nWhat makes Defect Frost scale?")
        XCTAssertEqual(json["model"] as? String, "gpt-6.2-astra")
        XCTAssertEqual(json["tools"] as? [[String: String]], [["type": "web_search"]])
        XCTAssertEqual(json["tool_choice"] as? String, "required")
        XCTAssertEqual(json["max_tool_calls"] as? Int, 3)
        XCTAssertEqual(json["store"] as? Bool, false)
        XCTAssertEqual(json["reasoning"] as? [String: String], ["effort": "medium"])
    }

    func testResponseShowsInlineValidatedCitationAndFallbackSource() throws {
        // The citation marker ends at Unicode scalar offset 14. A combined accent
        // and an emoji differ in length across Unicode scalar and UTF-16 views.
        let response = try decode("""
        {"status":"completed","output":[{"type":"web_search_call","status":"completed"},
        {"type":"message","role":"assistant","content":[{"type":"output_text","text":"🧊é citeref Good.",
        "annotations":[
          {"type":"url_citation","start_index":4,"end_index":14,"url":"https://example.com/patch","title":"Patch"},
          {"type":"url_citation","start_index":-1,"end_index":999,"url":"https://example.com/guide","title":"Guide"},
          {"type":"url_citation","start_index":0,"end_index":1,"url":"file:///private/notes","title":"Invalid"},
          {"type":"file_citation","index":3,"file_id":"file_123"}
        ]}]}],"usage":{"total_tokens":127}}
        """)
        let formatted = try XCTUnwrap(response.paragraphs.first).attributedText()
        let shown = String(formatted.characters)
        XCTAssertEqual(shown, "🧊é  [Patch] Good. [Guide]")
        XCTAssertEqual(formatted.runs.compactMap(\.link).map(\.absoluteString),
                       ["https://example.com/patch", "https://example.com/guide"])
        XCTAssertNil(response.notice)
        XCTAssertEqual(response.usage?.totalTokens, 127)
        XCTAssertEqual(response.webActions, 1)
    }

    func testResponseReportsIncompleteFailureAndMissingEvidence() throws {
        let incomplete = try decode("""
        {"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},
         "output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Partial"}]}]}
        """)
        XCTAssertEqual(incomplete.paragraphs.first?.text, "Partial")
        XCTAssertTrue(try XCTUnwrap(incomplete.notice).contains("incomplete"))
        let failed = try decode(#"{"status":"failed","error":{"message":"Tool unavailable"}}"#)
        XCTAssertEqual(failed.notice, "Tool unavailable")
        let noEvidence = try decode("""
        {"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Guess"}]}]}
        """)
        XCTAssertTrue(try XCTUnwrap(noEvidence.notice).contains("unverified"))
        let refusal = try decode("""
        {"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"Declined"}]}]}
        """)
        XCTAssertEqual(refusal.notice, "Declined")
    }

    private func decode(_ json: String) throws -> OpenAICoachResearch.Response {
        try JSONDecoder().decode(OpenAICoachResearch.Response.self, from: Data(json.utf8))
    }
}
