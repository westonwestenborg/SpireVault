import SwiftUI
import VaultCore

struct CoachUsageView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let service = state.aiService
            let ledger = service.openAIUsage
            let month = ledger.monthToDate(at: context.date)
            let all = ledger.allTime

            VStack(alignment: .leading, spacing: 10) {
                Label("OpenAI usage", systemImage: "chart.bar.xaxis").font(.headline)
                Text("Local estimates in USD before credits and tax. Tracks OpenAI requests from this Mac since \(ledger.trackingStartedAt.formatted(date: .abbreviated, time: .omitted)).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let retained = ledger.quarantinedUsageFile {
                    Text("Usage tracking restarted after the previous ledger could not be read. The original file was kept on this Mac.")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(retained)
                }
                if let issue = service.usageStorageError {
                    Text(issue).foregroundStyle(.orange)
                }
                if service.historyWasClipped {
                    Text("The latest request used only recent conversation to stay within the coach’s size limit. Current game state and your question were kept.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if all.requests == 0 {
                    Text("No completed attempts tracked yet. Earlier usage isn’t included.")
                        .foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                        GridRow {
                            Text(" ")
                            Text("Month to date")
                            Text("All tracked")
                        }
                        .fontWeight(.semibold)
                        metric("Known cost", Self.dollars(month.knownCostUSD), Self.dollars(all.knownCostUSD))
                        metric("Chat models", Self.dollars(month.chat.modelCostUSD), Self.dollars(all.chat.modelCostUSD))
                        metric("Research models", Self.dollars(month.research.modelCostUSD), Self.dollars(all.research.modelCostUSD))
                        metric("Search fees", Self.dollars(month.research.searchCostUSD), Self.dollars(all.research.searchCostUSD))
                        metric("Total tokens", Self.tokens(month.tokens.total), Self.tokens(all.tokens.total))
                        metric("Input", Self.tokens(month.tokens.input), Self.tokens(all.tokens.input))
                        metric("Cached input", Self.tokens(month.tokens.cachedInput), Self.tokens(all.tokens.cachedInput))
                        metric("Cache writes", Self.tokens(month.tokens.cacheWrite), Self.tokens(all.tokens.cacheWrite))
                        metric("Output", Self.tokens(month.tokens.output), Self.tokens(all.tokens.output))
                        metric("Reasoning (in output)", Self.tokens(month.tokens.reasoning), Self.tokens(all.tokens.reasoning))
                        metric("Requests", Self.tokens(month.requests), Self.tokens(all.requests))
                        if all.partial > 0 { metric("Partial requests", Self.tokens(month.partial), Self.tokens(all.partial)) }
                        if all.unpriced > 0 { metric("Requests with unpriced costs", Self.tokens(month.unpriced), Self.tokens(all.unpriced)) }
                        if all.missingTokenUsage > 0 { metric("Requests missing token breakdown", Self.tokens(month.missingTokenUsage), Self.tokens(all.missingTokenUsage)) }
                    }
                    Text("Totals include reported values. A dash means no value was reported or priced.")
                        .foregroundStyle(.secondary)
                    if let latest = ledger.latest { latestRequest(latest) }
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(_ label: String, _ month: String, _ all: String) -> some View {
        GridRow {
            Text(label)
            Text(month).monospacedDigit()
            Text(all).monospacedDigit()
        }
    }

    private func latestRequest(_ entry: OpenAIUsageLedger.Entry) -> some View {
        let kind = entry.kind == .chat ? "Chat" : "Research"
        let reported = entry.report.tokens
        let model = entry.report.model ?? "Model unreported"
        let tier = entry.report.serviceTier ?? "Tier unreported"
        return VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text("Latest tracked request").fontWeight(.semibold)
            Text("\(kind) · \(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(model) · \(tier)")
            Text("\(Self.tokens(reported?.total)) total tokens · \(Self.tokens(reported?.input)) input · \(Self.tokens(reported?.output)) output · \(Self.tokens(reported?.cachedInput)) cached · \(Self.tokens(reported?.cacheWrite)) writes · \(Self.tokens(reported?.reasoning)) reasoning")
            if entry.kind == .chat, let input = reported?.input, input > 0, let cached = reported?.cachedInput {
                Text("Cache reused \((Double(cached) / Double(input)).formatted(.percent.precision(.fractionLength(0)))) of this request’s input, as reported by OpenAI.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry.kind == .research {
                Text("Search fees: \(Self.dollars(entry.report.knownSearches > 0 || entry.report.searchFeesReported ? entry.searchCostUSD : nil)) · \(entry.report.knownSearches.formatted()) reported billable searches")
            }
            HStack {
                Text("Known estimate: \(Self.dollars(entry.knownCostUSD))").fontWeight(.semibold)
                if entry.report.isPartial { Text("Partial") }
                if entry.hasUnpricedCost { Text("Some costs unavailable") }
            }
        }
    }

    static func dollars(_ amount: Double?) -> String {
        guard let amount else { return "—" }
        if amount > 0, amount < 0.0001 { return "<$0.0001" }
        let precision = amount > 0 && amount < 0.01 ? 4 : 2
        return amount.formatted(.currency(code: "USD").precision(.fractionLength(precision)))
    }

    private static func tokens(_ count: Int?) -> String { count?.formatted() ?? "—" }
}
