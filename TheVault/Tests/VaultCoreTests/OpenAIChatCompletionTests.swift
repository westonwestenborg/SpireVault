import Foundation
import XCTest
@testable import VaultCore

final class OpenAIChatCompletionTests: XCTestCase {
    func testReasoningRequestUsesSupportedFieldsInBothModes() throws {
        for model in ["gpt-6.2-sol", "gpt-6.2-astra"] {
            for streaming in [false, true] {
                let body = try requestBody(model: model, streaming: streaming)
                XCTAssertEqual(body["model"] as? String, model)
                XCTAssertEqual(body["reasoning_effort"] as? String, "medium")
                XCTAssertEqual(body["max_completion_tokens"] as? Int, 8192)
                XCTAssertEqual(body["service_tier"] as? String, "default")
                XCTAssertNil(body["temperature"])
                XCTAssertNil(body["max_tokens"])
                XCTAssertEqual(body["prompt_cache_options"] as? [String: String], ["mode": "explicit", "ttl": "30m"])
                XCTAssertEqual(body["prompt_cache_key"] as? String, "the-vault-coach-v2")
                XCTAssertEqual(body["stream"] as? Bool, streaming ? true : nil)
                let options = body["stream_options"] as? [String: Bool]
                XCTAssertEqual(options?["include_usage"], streaming ? true : nil)

                let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
                XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["developer", "assistant", "user"])
                let content = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
                XCTAssertEqual(content.compactMap { $0["type"] as? String }, ["text", "image_url"])
                let image = try XCTUnwrap(content.last?["image_url"] as? [String: String])
                XCTAssertEqual(image["url"], "data:image/png;base64,AAE=")
            }
        }
    }

    func testLegacyModelKeepsItsExistingSamplingAndOutputLimit() throws {
        let body = try requestBody(model: "gpt-4o-mini", streaming: true)
        XCTAssertEqual(body["max_tokens"] as? Int, 700)
        XCTAssertEqual(body["temperature"] as? Double, 0.4)
        XCTAssertNil(body["reasoning_effort"])
        XCTAssertNil(body["max_completion_tokens"])
        XCTAssertNil(body["prompt_cache_options"])
        XCTAssertNil(body["prompt_cache_key"])
        XCTAssertEqual((body["stream_options"] as? [String: Bool])?["include_usage"], true)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "system")
    }

    func testUsageOnlyStreamEventIncludesReasoningAndCachePricing() throws {
        let delta = try decode("""
        {"choices":[{"delta":{"content":"Take Ba"},"finish_reason":null}],"usage":null}
        """)
        XCTAssertEqual(delta.delta, "Take Ba")
        XCTAssertNil(delta.usage)
        XCTAssertNil(delta.finishReason)

        let lengthEvent = try decode("""
        {"choices":[{"delta":{},"finish_reason":"length"}],"usage":null}
        """)
        XCTAssertNil(lengthEvent.delta)
        XCTAssertNil(lengthEvent.usage)
        XCTAssertEqual(lengthEvent.finishReason, "length")

        let finalEvent = try decode("""
        {
          "choices": [],
          "service_tier": "default",
          "usage": {
            "prompt_tokens": 2500,
            "completion_tokens": 500,
            "prompt_tokens_details": {"cached_tokens": 1000, "cache_write_tokens": 1000},
            "completion_tokens_details": {"reasoning_tokens": 300}
          }
        }
        """)
        let usage = try XCTUnwrap(finalEvent.usage)
        XCTAssertNil(finalEvent.delta)
        XCTAssertNil(finalEvent.finishReason)
        XCTAssertEqual(usage.totalTokens, 3000)
        XCTAssertEqual(usage.reasoningTokens, 300)
        XCTAssertEqual(
            try XCTUnwrap(usage.estimatedStandardCost(model: "gpt-6.2-sol", serviceTier: finalEvent.serviceTier)),
            0.0086,
            accuracy: 0.0000001
        )
        XCTAssertNil(usage.estimatedStandardCost(model: "custom-model", serviceTier: finalEvent.serviceTier))
        XCTAssertNil(usage.estimatedStandardCost(model: "gpt-6.2-sol", serviceTier: "priority"))
    }

    func testChangingBattleStatePreservesExplicitCachePrefix() throws {
        func body(_ state: String, _ question: String, _ image: Data, _ history: [(role: String, text: String)]) throws -> [String: Any] {
            let request = try OpenAIChatCompletion.request(
                model: "gpt-6.2-astra", apiKey: "test", system: "Stable coaching instructions.",
                stableReference: "[game-reference] Bash: apply Vulnerable.",
                currentContext: state, history: history, question: question,
                screenshotPNG: image, streaming: true
            )
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        let first = try body("HP 80; energy 3", "Play Bash?", Data([1]), [])
        let second = try body("HP 72; energy 1", "Block now?", Data([2]), [("user", "Play Bash?"), ("assistant", "Yes.")])
        let firstMessages = try XCTUnwrap(first["messages"] as? [[String: Any]])
        let secondMessages = try XCTUnwrap(second["messages"] as? [[String: Any]])
        for index in 0...1 {
            let original = try JSONSerialization.data(withJSONObject: firstMessages[index], options: .sortedKeys)
            let next = try JSONSerialization.data(withJSONObject: secondMessages[index], options: .sortedKeys)
            XCTAssertEqual(original, next)
            let blocks = try XCTUnwrap(secondMessages[index]["content"] as? [[String: Any]])
            XCTAssertEqual(blocks.last?["prompt_cache_breakpoint"] as? [String: String], ["mode": "explicit"])
        }
        XCTAssertEqual(secondMessages[1]["role"] as? String, "user")
        let tail = try XCTUnwrap(secondMessages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(tail[0]["text"] as? String, "HP 72; energy 1")
        XCTAssertEqual(tail[1]["text"] as? String, "Block now?")
        XCTAssertEqual((tail[2]["image_url"] as? [String: String])?["url"], "data:image/png;base64,Ag==")
        XCTAssertTrue(tail.allSatisfy { $0["prompt_cache_breakpoint"] == nil })
    }

    func testOversizedCurrentRequestFailsInsteadOfTruncatingDecision() throws {
        XCTAssertThrowsError(try OpenAIChatCompletion.request(
            model: "gpt-6.2-astra", apiKey: "test", system: "Coach.",
            history: [], question: String(repeating: "x", count: 128 * 1024 + 1),
            screenshotPNG: nil, streaming: false
        ))
    }

    func testNonStreamingResponseReportsContentAndUsageTogether() throws {
        let response = try decode("""
        {
          "choices": [{"message": {"content": "Upgrade Bash."}}],
          "usage": {"prompt_tokens": 2500, "completion_tokens": 500}
        }
        """)
        XCTAssertEqual(response.answer, "Upgrade Bash.")
        let usage = try XCTUnwrap(response.usage)
        XCTAssertEqual(usage.totalTokens, 3000)
        XCTAssertEqual(usage.reasoningTokens, 0)
        XCTAssertEqual(
            try XCTUnwrap(usage.estimatedStandardCost(model: "gpt-6.2-astra", serviceTier: response.serviceTier)),
            0.04,
            accuracy: 0.0000001
        )
    }

    func testNonStreamingLengthResponseKeepsUsageAlongsidePartialContent() throws {
        let response = try decode("""
        {
          "choices": [{"message": {"content": "Upgrade Ba"}, "finish_reason": "length"}],
          "usage": {"prompt_tokens": 2500, "completion_tokens": 500}
        }
        """)
        XCTAssertEqual(response.answer, "Upgrade Ba")
        XCTAssertEqual(response.finishReason, "length")
        XCTAssertEqual(response.usage?.totalTokens, 3000)
    }

    func testLongReasoningRequestDoesNotUseShortContextPrices() throws {
        let response = try decode("""
        {"choices":[],"usage":{"prompt_tokens":272001,"completion_tokens":500}}
        """)
        let usage = try XCTUnwrap(response.usage)
        XCTAssertEqual(usage.totalTokens, 272501)
        XCTAssertNil(usage.estimatedStandardCost(model: "gpt-6.2-sol", serviceTier: "default"))
    }

    private func requestBody(model: String, streaming: Bool) throws -> [String: Any] {
        let request = try OpenAIChatCompletion.request(
            model: model, apiKey: "test", system: "Coach the player.",
            history: [("assistant", "Previous answer.")],
            question: "Which card?", screenshotPNG: Data([0, 1]),
            streaming: streaming
        )
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode(_ string: String) throws -> OpenAIChatCompletion.Response {
        try JSONDecoder().decode(OpenAIChatCompletion.Response.self, from: Data(string.utf8))
    }
}
