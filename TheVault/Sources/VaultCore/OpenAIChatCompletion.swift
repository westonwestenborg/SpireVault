import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The OpenAI Chat Completions contract used by the native Run Coach.
public enum OpenAIChatCompletion {
    public static let reasoningModels = ["gpt-6.2-sol", "gpt-6.2-astra"]

    public static func request(
        model: String,
        apiKey: String,
        system: String,
        stableReference: String = "",
        currentContext: String = "",
        history: [(role: String, text: String)],
        question: String,
        screenshotPNG: Data?,
        streaming: Bool
    ) throws -> URLRequest {
        try CoachConversationHistory.validateRequestText(
            [system, stableReference, currentContext, question] + history.map(\.text)
        )
        let url = URL(string: "https://api.openai.com/v1/chat/completions")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let usesReasoning = reasoningModels.contains(model)
        let instructionRole = usesReasoning ? "developer" : "system"
        // Explicit boundaries preserve reusable material even when the current
        // screenshot, save snapshot, question, or rolling history changes.
        // Keep game data in the user role; it must not become instructions.
        func reusableText(_ text: String) -> Any {
            guard usesReasoning else { return text }
            return [["type": "text", "text": text,
                     "prompt_cache_breakpoint": ["mode": "explicit"]]] as [[String: Any]]
        }
        var messages: [[String: Any]] = [["role": instructionRole, "content": reusableText(system)]]
        if !stableReference.isEmpty {
            messages.append(["role": "user", "content": reusableText(stableReference)])
        }
        messages += history.map { ["role": $0.role, "content": $0.text] }
        var content: [[String: Any]] = []
        if !currentContext.isEmpty {
            content.append(["type": "text", "text": currentContext])
        }
        content.append(["type": "text", "text": question])
        if let screenshotPNG {
            content.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:image/png;base64,\(screenshotPNG.base64EncodedString())",
                    "detail": "auto",
                ],
            ])
        }
        messages.append(["role": "user", "content": content])

        var body: [String: Any] = ["model": model, "messages": messages]
        if usesReasoning {
            // Do not pay to cache one-off images and changing decision state.
            // The provider still enforces its minimum cacheable prefix length.
            body["prompt_cache_options"] = ["mode": "explicit", "ttl": "30m"]
            body["prompt_cache_key"] = "the-vault-coach-v2"
            body["reasoning_effort"] = "medium"
            // This budget includes both reasoning and visible answer tokens.
            body["max_completion_tokens"] = 8192
            body["service_tier"] = "default"
        } else {
            body["max_tokens"] = 700
            body["temperature"] = 0.4
        }
        if streaming {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            body["stream"] = true
            body["stream_options"] = ["include_usage": true]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// One JSON response or one SSE data event, including a usage-only event.
    public struct Response: Decodable {
        public let usage: Usage?
        public let serviceTier: String?
        public let model: String?
        private let choices: [Choice]

        public var answer: String? { choices.first?.message?.content }
        public var delta: String? { choices.first?.delta?.content }
        public var finishReason: String? { choices.first?.finishReason }

        private enum CodingKeys: String, CodingKey {
            case choices, usage, model
            case serviceTier = "service_tier"
        }

        private struct Choice: Decodable {
            let message: Content?
            let delta: Content?
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message, delta
                case finishReason = "finish_reason"
            }
        }

        private struct Content: Decodable {
            let content: String?
        }
    }

    /// Buffers usage for one HTTP attempt. Multiple SSE events must not become multiple charges.
    public struct StreamUsage {
        private var tokens: OpenAIUsageTokens?
        private var model: String?
        private var serviceTier: String?
        private var receivedDone = false
        private var cutShort = false
        public private(set) var reachedOutputLimit = false

        public init() {}

        public mutating func observe(_ response: Response) {
            tokens = response.usage?.tokens ?? tokens
            model = response.model ?? model
            serviceTier = response.serviceTier ?? serviceTier
            if response.finishReason == "length" { reachedOutputLimit = true }
            if response.finishReason == "content_filter" { cutShort = true }
        }

        public mutating func markDone() { receivedDone = true }

        public var report: OpenAIUsageReport {
            OpenAIUsageReport(model: model, serviceTier: serviceTier, tokens: tokens,
                              isPartial: !receivedDone || reachedOutputLimit || cutShort)
        }
    }

    public struct Usage: Decodable {
        public let promptTokens: Int
        /// Includes reasoning tokens. Add prompt tokens, but do not add reasoning again.
        public let completionTokens: Int
        public var totalTokens: Int { promptTokens + completionTokens }
        public var reasoningTokens: Int { completionDetails?.reasoningTokens ?? 0 }
        public var tokens: OpenAIUsageTokens {
            OpenAIUsageTokens(input: promptTokens, output: completionTokens,
                              cachedInput: promptDetails?.cachedTokens, cacheWrite: promptDetails?.cacheWriteTokens,
                              reasoning: completionDetails?.reasoningTokens)
        }

        private let promptDetails: OpenAIInputTokenDetails?
        private let completionDetails: OpenAIOutputTokenDetails?

        private enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case promptDetails = "prompt_tokens_details"
            case completionDetails = "completion_tokens_details"
        }

        public func estimatedStandardCost(model: String, serviceTier: String?) -> Double? {
            tokens.estimatedStandardCost(model: model, serviceTier: serviceTier ?? "default")
        }
    }
}
