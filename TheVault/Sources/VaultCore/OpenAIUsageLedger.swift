import Foundation

public struct OpenAIUsageTokens: Codable, Equatable {
    public private(set) var input: Int?
    public private(set) var output: Int?
    public private(set) var total: Int?
    public private(set) var cachedInput: Int?
    public private(set) var cacheWrite: Int?
    public private(set) var reasoning: Int?

    public init(input: Int?, output: Int?, total: Int? = nil, cachedInput: Int? = nil,
                cacheWrite: Int? = nil, reasoning: Int? = nil) {
        self.input = input
        self.output = output
        if let input, let output, total == nil {
            let (sum, overflow) = input.addingReportingOverflow(output)
            self.total = overflow ? nil : sum
        } else {
            self.total = total
        }
        self.cachedInput = cachedInput
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
    }

    public func estimatedStandardCost(model: String?, serviceTier: String?) -> Double? {
        guard serviceTier == "default", let input, let output, input >= 0, output >= 0 else { return nil }
        // Standard short-context rates per million tokens as of 2026-12-06.
        // https://developers.openai.com/api/docs/pricing
        let rates: (input: Double, cached: Double, cacheWrite: Double, output: Double)
        switch model {
        case "gpt-6.2-sol" where input <= 272_000: rates = (2, 0.10, 2.50, 10)
        case "gpt-6.2-astra" where input <= 272_000: rates = (8, 0.40, 10, 40)
        case "gpt-4o-mini", "gpt-4o-mini-2024-07-18": rates = (0.15, 0.075, 0.15, 0.60)
        case "gpt-4o", "gpt-4o-2024-08-06", "gpt-4o-2024-11-20": rates = (2.50, 1.25, 2.50, 10)
        case "gpt-4.1-mini", "gpt-4.1-mini-2025-04-14": rates = (0.40, 0.10, 0.40, 1.60)
        case "gpt-4.1", "gpt-4.1-2025-04-14": rates = (2, 0.50, 2, 8)
        default: return nil
        }
        let cached = cachedInput ?? 0
        let written = cacheWrite ?? 0
        guard written >= 0, written <= input, cached >= 0, cached <= input - written else { return nil }
        let uncached = input - written - cached
        return (Double(uncached) * rates.input + Double(cached) * rates.cached
            + Double(written) * rates.cacheWrite + Double(output) * rates.output) / 1_000_000
    }

    fileprivate mutating func add(_ other: Self) {
        func sum(_ first: Int?, _ second: Int?) -> Int? {
            guard let second else { return first }
            return (first ?? 0) + second
        }
        input = sum(input, other.input)
        output = sum(output, other.output)
        total = sum(total, other.total)
        cachedInput = sum(cachedInput, other.cachedInput)
        cacheWrite = sum(cacheWrite, other.cacheWrite)
        reasoning = sum(reasoning, other.reasoning)
    }
}

struct OpenAIInputTokenDetails: Decodable, Equatable {
    let cachedTokens: Int?
    let cacheWriteTokens: Int?

    enum CodingKeys: String, CodingKey {
        case cachedTokens = "cached_tokens"
        case cacheWriteTokens = "cache_write_tokens"
    }
}

struct OpenAIOutputTokenDetails: Decodable, Equatable {
    let reasoningTokens: Int?

    enum CodingKeys: String, CodingKey {
        case reasoningTokens = "reasoning_tokens"
    }
}

public struct OpenAIUsageReport: Codable, Equatable {
    public let model: String?
    public let serviceTier: String?
    public let tokens: OpenAIUsageTokens?
    public let isPartial: Bool
    public let knownSearches: Int
    public let searchFeesReported: Bool

    public init(model: String?, serviceTier: String?, tokens: OpenAIUsageTokens?, isPartial: Bool,
                knownSearches: Int = 0, searchFeesReported: Bool = true) {
        self.model = model
        self.serviceTier = serviceTier
        self.tokens = tokens
        self.isPartial = isPartial
        self.knownSearches = knownSearches
        self.searchFeesReported = searchFeesReported
    }
}

public struct OpenAIUsageLedger: Codable, Equatable {
    public enum Kind: String, Codable { case chat, research }

    public struct Entry: Codable, Equatable {
        public let date: Date
        public let kind: Kind
        public let report: OpenAIUsageReport
        public let tokenCostUSD: Double?
        public let searchCostUSD: Double
        public var hasUnpricedCost: Bool {
            tokenCostUSD == nil || (kind == .research && !report.searchFeesReported)
        }
        public var knownCostUSD: Double? {
            guard tokenCostUSD != nil || report.knownSearches > 0 else { return nil }
            return (tokenCostUSD ?? 0) + searchCostUSD
        }

        fileprivate init(date: Date, kind: Kind, report: OpenAIUsageReport) {
            self.date = date
            self.kind = kind
            self.report = report
            tokenCostUSD = report.tokens?.estimatedStandardCost(model: report.model, serviceTier: report.serviceTier)
            // Only search actions are charged. Opening or finding text in a page adds no tool fee.
            searchCostUSD = Double(report.knownSearches) * 0.01
        }
    }

    public struct Totals: Codable, Equatable {
        public private(set) var requests = 0
        public private(set) var partial = 0
        public private(set) var unpriced = 0
        public private(set) var missingTokenUsage = 0
        public private(set) var tokens = OpenAIUsageTokens(input: nil, output: nil)
        public private(set) var modelCostUSD: Double?
        public private(set) var searchCostUSD: Double?
        public private(set) var searchActions = 0
        public private(set) var unreportedSearchFees = 0

        fileprivate mutating func add(_ entry: Entry) {
            requests += 1
            if entry.report.isPartial { partial += 1 }
            if entry.hasUnpricedCost { unpriced += 1 }
            if let reported = entry.report.tokens { tokens.add(reported) }
            if entry.report.tokens?.input == nil || entry.report.tokens?.output == nil { missingTokenUsage += 1 }
            if let cost = entry.tokenCostUSD { modelCostUSD = (modelCostUSD ?? 0) + cost }
            if entry.kind == .research && (entry.report.knownSearches > 0 || entry.report.searchFeesReported) {
                searchCostUSD = (searchCostUSD ?? 0) + entry.searchCostUSD
            }
            searchActions += entry.report.knownSearches
            if entry.kind == .research && !entry.report.searchFeesReported { unreportedSearchFees += 1 }
        }
    }

    public struct Period: Codable, Equatable {
        public private(set) var chat = Totals()
        public private(set) var research = Totals()
        public var requests: Int { chat.requests + research.requests }
        public var partial: Int { chat.partial + research.partial }
        public var unpriced: Int { chat.unpriced + research.unpriced }
        public var missingTokenUsage: Int { chat.missingTokenUsage + research.missingTokenUsage }
        public var tokens: OpenAIUsageTokens {
            var result = chat.tokens
            result.add(research.tokens)
            return result
        }
        public var knownCostUSD: Double? {
            guard chat.modelCostUSD != nil || research.modelCostUSD != nil || research.searchActions > 0 else { return nil }
            return (chat.modelCostUSD ?? 0) + (research.modelCostUSD ?? 0) + (research.searchCostUSD ?? 0)
        }

        fileprivate mutating func add(_ entry: Entry) {
            switch entry.kind {
            case .chat: chat.add(entry)
            case .research: research.add(entry)
            }
        }
    }

    private struct Pending: Codable, Equatable {
        let date: Date
        let kind: Kind
        let month: String
    }

    public let trackingStartedAt: Date
    public private(set) var quarantinedUsageFile: String?
    public private(set) var allTime = Period()
    public private(set) var latest: Entry?
    private var months: [String: Period] = [:]
    private var pending: [UUID: Pending] = [:]

    public init(trackingStartedAt: Date = .now) { self.trackingStartedAt = trackingStartedAt }

    public func monthToDate(at date: Date = .now, calendar: Calendar = .current) -> Period {
        months[Self.monthKey(for: date, calendar: calendar)] ?? Period()
    }

    public mutating func begin(_ kind: Kind, at date: Date = .now, calendar: Calendar = .current) -> UUID {
        let id = UUID()
        pending[id] = Pending(date: date, kind: kind, month: Self.monthKey(for: date, calendar: calendar))
        return id
    }

    public mutating func finish(_ id: UUID, with report: OpenAIUsageReport) {
        guard let request = pending.removeValue(forKey: id) else { return }
        let entry = Entry(date: request.date, kind: request.kind, report: report)
        allTime.add(entry)
        months[request.month, default: Period()].add(entry)
        if latest.map({ request.date >= $0.date }) ?? true { latest = entry }
        // Lifetime totals survive after an older monthly bucket falls off.
        for key in months.keys.sorted().dropLast(36) { months.removeValue(forKey: key) }
    }

    @discardableResult
    public mutating func recoverInterruptedRequests() -> Bool {
        let interrupted = pending
        for (id, request) in interrupted {
            finish(id, with: OpenAIUsageReport(model: nil, serviceTier: nil, tokens: nil, isPartial: true,
                                               searchFeesReported: request.kind == .chat))
        }
        return !interrupted.isEmpty
    }

    public static func load(from file: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        } catch is DecodingError {
            let retained = file.appendingPathExtension("corrupt-\(UUID().uuidString)")
            let manager = FileManager.default
            try manager.moveItem(at: file, to: retained)
            var replacement = Self()
            replacement.quarantinedUsageFile = retained.lastPathComponent
            do {
                try replacement.save(to: file)
                return replacement
            } catch {
                // Restore the original name when possible. moveItem cannot overwrite an existing file.
                try? manager.moveItem(at: retained, to: file)
                throw error
            }
        }
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    private static func monthKey(for date: Date, calendar: Calendar) -> String {
        let values = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", values.year ?? 0, values.month ?? 0)
    }
}
