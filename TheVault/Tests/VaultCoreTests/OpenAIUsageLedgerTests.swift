import Foundation
import XCTest
@testable import VaultCore

final class OpenAIUsageLedgerTests: XCTestCase {
    func testResearchPricesTokenCategoriesAndBillableSearchesSeparately() throws {
        let response = try decodeResearch("""
        {"model":"gpt-6.2-astra","service_tier":"default","status":"completed",
         "usage":{"input_tokens":16000,"output_tokens":1426,"total_tokens":17426,
                  "input_tokens_details":{"cached_tokens":1000,"cache_write_tokens":2000},
                  "output_tokens_details":{"reasoning_tokens":1000}},
         "output":[{"type":"web_search_call","status":"completed","action":{"type":"search"}},
                   {"type":"web_search_call","status":"completed","action":{"type":"open_page"}},
                   {"type":"web_search_call","status":"completed","action":{"type":"find_in_page"}}]}
        """)
        var ledger = OpenAIUsageLedger()
        let id = ledger.begin(.research)
        ledger.finish(id, with: response.usageReport)

        let latest = try XCTUnwrap(ledger.latest)
        XCTAssertEqual(latest.report.tokens?.total, 17_426)
        XCTAssertEqual(latest.report.tokens?.reasoning, 1_000)
        XCTAssertEqual(latest.report.tokens?.cachedInput, 1_000)
        XCTAssertEqual(latest.report.tokens?.cacheWrite, 2_000)
        XCTAssertEqual(latest.report.knownSearches, 1)
        XCTAssertEqual(response.webActions, 3)
        XCTAssertEqual(try XCTUnwrap(latest.tokenCostUSD), 0.18144, accuracy: 0.0000001)
        XCTAssertEqual(latest.searchCostUSD, 0.01, accuracy: 0.0000001)
        XCTAssertEqual(try XCTUnwrap(ledger.allTime.knownCostUSD), 0.19144, accuracy: 0.0000001)
        XCTAssertEqual(ledger.allTime.unpriced, 0)
    }

    func testPartialResearchPreservesKnownSearchAndUnknownRateDoesNotEraseEarlierCosts() throws {
        let response = try decodeResearch("""
        {"model":"gpt-unknown","service_tier":"priority","status":"incomplete",
         "usage":{"input_tokens":12,"output_tokens":6,"total_tokens":18},
         "output":[{"type":"web_search_call","status":"completed","action":{"type":"search"}},
                   {"type":"web_search_call","status":"completed"}]}
        """)
        var ledger = OpenAIUsageLedger()
        let chat = ledger.begin(.chat)
        ledger.finish(chat, with: OpenAIUsageReport(
            model: "gpt-6.2-sol", serviceTier: "default",
            tokens: OpenAIUsageTokens(input: 2_500, output: 500, cachedInput: 1_000, cacheWrite: 1_000, reasoning: 300),
            isPartial: false
        ))
        let research = ledger.begin(.research)
        ledger.finish(research, with: response.usageReport)

        XCTAssertEqual(ledger.allTime.tokens.total, 3_018)
        XCTAssertEqual(ledger.allTime.chat.requests, 1)
        XCTAssertEqual(ledger.allTime.research.requests, 1)
        XCTAssertEqual(ledger.allTime.partial, 1)
        XCTAssertEqual(ledger.allTime.unpriced, 1)
        XCTAssertEqual(ledger.allTime.research.unreportedSearchFees, 1)
        XCTAssertNil(ledger.latest?.tokenCostUSD)
        XCTAssertEqual(try XCTUnwrap(ledger.allTime.knownCostUSD), 0.0186, accuracy: 0.0000001)
    }

    func testStreamReportsUsageExactlyOnceAndDisconnectIsPartial() throws {
        let chunk = try decodeChat("""
        {"model":"gpt-6.2-sol","service_tier":"default","choices":[{"delta":{"content":"Go right."}}]}
        """)
        let usageOnly = try decodeChat(#"{"choices":[],"usage":{"prompt_tokens":2500,"completion_tokens":500}}"#)
        var stream = OpenAIChatCompletion.StreamUsage()
        stream.observe(chunk)
        stream.observe(usageOnly)
        stream.observe(usageOnly)
        XCTAssertTrue(stream.report.isPartial)
        XCTAssertEqual(stream.report.tokens?.total, 3_000)
        stream.markDone()
        XCTAssertFalse(stream.report.isPartial)
        XCTAssertEqual(stream.report.model, "gpt-6.2-sol")
        XCTAssertEqual(stream.report.serviceTier, "default")
        var ledger = OpenAIUsageLedger()
        let request = ledger.begin(.chat)
        ledger.finish(request, with: stream.report)
        ledger.finish(request, with: stream.report)
        XCTAssertEqual(ledger.allTime.requests, 1)
        XCTAssertEqual(ledger.allTime.tokens.total, 3_000)

        let missing = ledger.begin(.chat)
        ledger.finish(missing, with: OpenAIChatCompletion.StreamUsage().report)
        XCTAssertEqual(ledger.allTime.partial, 1)
        XCTAssertEqual(ledger.allTime.missingTokenUsage, 1)
        XCTAssertNil(ledger.latest?.knownCostUSD)
        XCTAssertEqual(try XCTUnwrap(ledger.allTime.knownCostUSD), 0.01, accuracy: 0.0000001)
    }

    func testLedgerPersistsLatestAndMonthBoundaryAndRecoversPendingRequest() throws {
        let calendar = gmtCalendar()
        let lastMonth = try date(month: 11, day: 30, hour: 23, calendar: calendar)
        let thisMonth = try date(month: 12, day: 1, hour: 0, calendar: calendar)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var ledger = OpenAIUsageLedger(trackingStartedAt: lastMonth)
        let older = ledger.begin(.chat, at: lastMonth, calendar: calendar)
        _ = ledger.begin(.research, at: thisMonth, calendar: calendar)
        let last = ledger.begin(.chat, at: thisMonth.addingTimeInterval(10), calendar: calendar)
        let report = OpenAIUsageReport(model: "gpt-6.2-astra", serviceTier: "default",
                                        tokens: OpenAIUsageTokens(input: 1_000, output: 20), isPartial: false)
        ledger.finish(last, with: report)
        ledger.finish(older, with: report)
        try ledger.save(to: url)

        var restored = try OpenAIUsageLedger.load(from: url)
        XCTAssertEqual(restored, ledger)
        XCTAssertTrue(restored.recoverInterruptedRequests())
        XCTAssertFalse(restored.recoverInterruptedRequests())
        XCTAssertEqual(restored.latest?.date, thisMonth.addingTimeInterval(10))
        XCTAssertEqual(restored.allTime.requests, 3)
        XCTAssertEqual(restored.monthToDate(at: thisMonth, calendar: calendar).requests, 2)
        XCTAssertEqual(restored.monthToDate(at: lastMonth, calendar: calendar).requests, 1)
        XCTAssertEqual(restored.monthToDate(at: thisMonth, calendar: calendar).unpriced, 1)
        XCTAssertEqual(try XCTUnwrap(restored.allTime.knownCostUSD), 0.0176, accuracy: 0.0000001)
    }

    func testMalformedLedgerIsRetainedAndTrackingRestartsPersistently() throws {
        let directory = try usageDirectory()
        let file = directory.appendingPathComponent("usage.json")
        let corrupt = Data("{bad ledger".utf8)
        try corrupt.write(to: file)

        var recovered = try OpenAIUsageLedger.load(from: file)
        let backup = directory.appendingPathComponent(try XCTUnwrap(recovered.quarantinedUsageFile))
        XCTAssertEqual(try Data(contentsOf: backup), corrupt)
        XCTAssertEqual(try OpenAIUsageLedger.load(from: file), recovered)

        let id = recovered.begin(.chat)
        recovered.finish(id, with: OpenAIUsageReport(model: "gpt-6.2-sol", serviceTier: "default",
                                                      tokens: OpenAIUsageTokens(input: 500, output: 20), isPartial: false))
        try recovered.save(to: file)
        let restored = try OpenAIUsageLedger.load(from: file)
        XCTAssertEqual(restored, recovered)
        XCTAssertEqual(restored.allTime.requests, 1)
        XCTAssertEqual(try Data(contentsOf: backup), corrupt)
    }

    func testLedgerReadFailureDoesNotMoveOrReplaceThePath() throws {
        let directory = try usageDirectory()
        let inaccessible = directory.appendingPathComponent("usage.json", isDirectory: true)
        try FileManager.default.createDirectory(at: inaccessible, withIntermediateDirectories: false)

        XCTAssertThrowsError(try OpenAIUsageLedger.load(from: inaccessible))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["usage.json"])
    }

    private func usageDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testUnknownModelOrTierLeavesUsageUnpriced() {
        let tokens = OpenAIUsageTokens(input: 1_000, output: 100)
        XCTAssertNil(tokens.estimatedStandardCost(model: "gpt-6.2-astra", serviceTier: nil))
        XCTAssertNil(tokens.estimatedStandardCost(model: "gpt-new", serviceTier: "default"))
        XCTAssertNil(tokens.estimatedStandardCost(model: "gpt-6.2-astra", serviceTier: "some-new-tier"))
    }

    private func decodeResearch(_ json: String) throws -> OpenAICoachResearch.Response {
        try JSONDecoder().decode(OpenAICoachResearch.Response.self, from: Data(json.utf8))
    }

    private func decodeChat(_ json: String) throws -> OpenAIChatCompletion.Response {
        try JSONDecoder().decode(OpenAIChatCompletion.Response.self, from: Data(json.utf8))
    }

    private func gmtCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(month: Int, day: Int, hour: Int, calendar: Calendar) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
    }
}
