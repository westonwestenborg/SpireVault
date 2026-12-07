import Foundation
import AppKit
import CoreGraphics
import SwiftUI
import ScreenCaptureKit
import enum VaultCore.OpenAIChatCompletion
import enum VaultCore.OpenAICoachResearch
import struct VaultCore.OpenAIUsageLedger
import struct VaultCore.OpenAIUsageReport
import struct VaultCore.CoachGameCatalog
import struct VaultCore.CoachConversationHistory
import enum VaultCore.CoachGuidance
import struct VaultCore.CoachLesson
import struct VaultCore.CoachLessonStore

// =========================================================================
// OverlayAIService
// -------------------------------------------------------------------------
// Handles three things, end-to-end, for the Beta overlay coach:
//
//   1. Screenshot of the active display (the player's STS2 window).
//   2. Building a strict, JSON-shaped prompt that mirrors the web app's
//      `buildVisionPrompt` so a player swapping between desktop and
//      browser gets the same kind of advice.
//   3. Sending the chat-completion request to the configured provider
//      (OpenAI or Anthropic) and parsing the response.
//
// The user's API key is read from the local-disk key store on each call
// (`OverlayKeychain` — file-backed since v0.9.5; see that file for the
// migration off the macOS keychain) — we never hold it in memory longer
// than a single request. If no key is set we short-circuit with a humane
// "Add an API key in Beta → Run Coach" reply so the user knows exactly
// what to do.
//
// Privacy posture, copied from the web overlay engine:
//   * Engine never claims to read game memory.
//   * Only the screenshot the player explicitly invokes via Cmd+Enter
//     is sent — there's no continuous capture loop.
//   * Screenshots are downscaled before transit so we don't ship a 5K
//     monitor frame to a third-party API.
// =========================================================================

@MainActor
final class OverlayAIService: ObservableObject {

    // MARK: - Public types

    enum Provider: String, CaseIterable, Identifiable {
        case openai
        case anthropic
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .openai:    return "OpenAI"
            case .anthropic: return "Anthropic"
            }
        }
        var keychainAccount: String { rawValue }
        var defaultModel: String {
            switch self {
            case .openai:    return "gpt-4o-mini"
            case .anthropic: return "claude-sonnet-4-6"
            }
        }
        var suggestedModels: [String] {
            switch self {
            case .openai:    return ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"]
                    + OpenAIChatCompletion.reasoningModels
            case .anthropic: return [
                "claude-sonnet-4-6",
                "claude-haiku-4-5-20251001",
                "claude-opus-4-7",
            ]
            }
        }
        var apiKeyHint: String {
            switch self {
            case .openai:    return "sk-…  (platform.openai.com → API keys)"
            case .anthropic: return "sk-ant-…  (console.anthropic.com → API keys)"
            }
        }
    }

    /// Single message in the visible chat history. Kept tiny on purpose —
    /// just a role + body. Optional structured payloads ride alongside
    /// the text so the chat bubble can render richer affordances when
    /// the model returns them. The plain `text` always works as a
    /// fallback when the structured parse fails.
    ///
    /// Exactly zero or one of the structured plans should be set. Each
    /// matches a different game phase (path / reward / shop / event /
    /// combat). The `tracker` payload is special — it's posted by the
    /// snapshot diff watcher (no model call, no cost) and renders as a
    /// thin inline chip rather than a chat bubble.
    struct Message: Identifiable, Equatable, Codable {
        let id: UUID
        enum Role: String, Equatable, Codable { case user, assistant, system, tracker }
        let role: Role
        /// Mutable so the streaming path can append tokens in place
        /// without invalidating the message ID (which would defeat
        /// SwiftUI's diffing and cause the bubble to flash on every
        /// chunk). Value-type semantics — mutating still re-publishes
        /// the parent `messages` array.
        var text: String
        let createdAt: Date
        let attachedScreenshot: Bool
        /// `true` while the assistant is still streaming tokens into
        /// `text`. ChatBubble renders a subtle caret + dimmed style
        /// while this is on so the player knows tokens are still
        /// arriving. Cleared the moment the stream completes.
        var isStreaming: Bool
        var localOnly: Bool?
        /// Visual route card for the "Path" action.
        let pathPlan: PathPlan?
        /// Visual reward card for "Card pick" + "Boss relic" actions —
        /// both are "rank these N options and tell me which to take".
        let rewardPlan: RewardPlan?
        /// Visual shop list for the "Shop" action — itemized buys with
        /// prices and remaining-gold math.
        let shopPlan: ShopPlan?
        /// Visual event card for the "Event" action — `?` map nodes.
        let eventPlan: EventPlan?
        /// Visual play-order card for the "Fight" action — energy
        /// budget + ordered card plays for THIS turn.
        let combatPlan: CombatPlan?
        /// Inline observation chip ("→ Took Streamline+ · matches my pick")
        /// posted by the snapshot watcher when the live save changes.
        let tracker: TrackerNote?

        init(id: UUID = UUID(),
             role: Role, text: String,
             attachedScreenshot: Bool = false,
             isStreaming: Bool = false,
             localOnly: Bool? = nil,
             pathPlan: PathPlan? = nil,
             rewardPlan: RewardPlan? = nil,
             shopPlan: ShopPlan? = nil,
             eventPlan: EventPlan? = nil,
             combatPlan: CombatPlan? = nil,
             tracker: TrackerNote? = nil) {
            self.id = id
            self.role = role
            self.text = text
            self.createdAt = Date()
            self.attachedScreenshot = attachedScreenshot
            self.isStreaming = isStreaming
            self.localOnly = localOnly
            self.pathPlan = pathPlan
            self.rewardPlan = rewardPlan
            self.shopPlan = shopPlan
            self.eventPlan = eventPlan
            self.combatPlan = combatPlan
            self.tracker = tracker
        }
    }

    // MARK: - Structured plan models
    //
    // Every "phase" the player can be in maps to one of these. The model
    // is asked to emit a strict JSON object matching the schema; if the
    // parse fails we fall through to plain text so the feature degrades
    // gracefully. Each plan owns its own JSON-schema instructions
    // (defined further down) so a future schema bump is isolated.

    /// Structured route for the "Path" action. The first node is the
    /// IMMEDIATE next step.
    struct PathPlan: Equatable, Codable {
        let summary: String
        let nodes: [PathNode]
    }

    struct PathNode: Equatable, Codable, Identifiable {
        var id: String { "\(label)-\(type)-\(why ?? "")" }
        let label: String
        /// One of `combat | elite | shop | rest | event | chest | boss | unknown`.
        let type: String
        /// Navigation direction at the fork for this step, e.g. "LEFT", "RIGHT", "CENTER".
        /// Only meaningful when there is a visible choice on the map.
        let direction: String?
        let why: String?
    }

    /// Card-reward / boss-relic plan. Same shape because the decision
    /// is the same: rank N options, mark one as "TAKE".
    struct RewardPlan: Equatable, Codable {
        let summary: String
        /// "card_reward" | "boss_relic" | "elite_relic" | "event_reward" | "other"
        let kind: String?
        let options: [RewardOption]
    }

    struct RewardOption: Equatable, Codable, Identifiable {
        var id: String { "\(label)-\(verdict)" }
        let label: String
        /// "TAKE" | "MAYBE" | "SKIP"
        let verdict: String
        /// "S" | "A" | "B" | "C" | "D" — fine-grain rank used only for
        /// sort + small badge color.
        let rank: String?
        let why: String?
        /// Optional callouts we render as small chips under the label.
        let synergies: [String]?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label    = try c.decode(String.self, forKey: .label)
            verdict  = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "SKIP"
            rank     = try c.decodeIfPresent(String.self, forKey: .rank)
            why      = try c.decodeIfPresent(String.self, forKey: .why)
            synergies = try c.decodeIfPresent([String].self, forKey: .synergies)
        }
    }

    /// Shop plan. Itemizes everything on screen and recommends a buy
    /// order. The model is told the player's current gold so the
    /// recommendation respects budget.
    struct ShopPlan: Equatable, Codable {
        let summary: String
        let goldStart: Int?
        let goldAfter: Int?
        let items: [ShopItem]
    }

    struct ShopItem: Equatable, Codable, Identifiable {
        var id: String { "\(label)-\(price ?? -1)" }
        let label: String
        /// "card" | "relic" | "potion" | "removal" | "upgrade" | "other"
        let kind: String?
        let price: Int?
        /// "BUY" | "MAYBE" | "SKIP"
        let verdict: String
        let why: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label   = try c.decode(String.self, forKey: .label)
            kind    = try c.decodeIfPresent(String.self, forKey: .kind)
            price   = try c.decodeIfPresent(Int.self, forKey: .price)
            verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "SKIP"
            why     = try c.decodeIfPresent(String.self, forKey: .why)
        }
    }

    /// Event plan. STS2 `?` nodes have 1-N text choices; the model picks
    /// one as the recommendation and explains the others.
    struct EventPlan: Equatable, Codable {
        let summary: String
        let eventName: String?
        let options: [EventOption]
    }

    struct EventOption: Equatable, Codable, Identifiable {
        var id: String { "\(label)-\(verdict)" }
        let label: String
        /// "TAKE" | "MAYBE" | "SKIP" | "AVOID"
        let verdict: String
        let why: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label   = try c.decode(String.self, forKey: .label)
            verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "SKIP"
            why     = try c.decodeIfPresent(String.self, forKey: .why)
        }
    }

    /// Combat play-order plan for the "Fight" action. The model is told
    /// the player's hand, energy, block, HP, and the enemy intent and
    /// asked to return an ORDERED play sequence. The card view renders
    /// it like a turn checklist: "1. Defend  2. Bash → Cultist  3. Strike".
    struct CombatPlan: Equatable, Codable {
        let summary: String
        /// Visible remaining energy, when the current turn supplies it.
        let energy: Int?
        /// Estimated incoming damage so the player sees the math.
        let incomingDamage: Int?
        /// Plays in the order they should be performed.
        let plays: [CombatPlay]
        /// Visible cards that qualify to be retained for the next turn.
        let reserve: [String]?
        /// One-line guidance for the next turn.
        let nextTurn: String?
    }

    struct CombatPlay: Equatable, Codable, Identifiable {
        var id: String { "\(order)-\(card)" }
        /// 1-based ordinal so the UI doesn't have to renumber.
        let order: Int
        /// Card name as it appears on the card.
        let card: String
        /// Optional target enemy name.
        let target: String?
        /// Optional why bullet (≤ 14 words).
        let why: String?
    }

    /// Snapshot-watcher observation rendered as a thin inline chip in the
    /// chat. Carries an optional verdict against the most recent advice
    /// so we can show "matches my pick" / "different from my pick" /
    /// "you skipped" without needing a model call.
    struct TrackerNote: Equatable, Codable {
        enum Kind: String, Equatable, Codable {
            case cardAdded, cardRemoved, cardUpgraded
            case relicAdded, relicLost
            case potionAdded, potionUsed
            case goldGained, goldSpent
            case hpHealed, hpLost
            case floorAdvanced
        }
        enum MatchVerdict: String, Equatable, Codable {
            case matched   // player took what we recommended
            case different // player took something we ranked but not TAKE
            case skipped   // player took nothing / skipped a reward
            case unrelated // we never gave advice for this beat
        }
        let kind: Kind
        let label: String
        let detail: String?
        let floor: Int
        let matchVerdict: MatchVerdict
        /// Optional comparison line — "I picked Streamline+", "I had it as MAYBE", etc.
        let matchComment: String?
    }

    // MARK: - Published state

    @Published private(set) var messages: [Message] = [] {
        didSet { scheduleSaveCurrentChat() }
    }
    @Published private(set) var isThinking = false
    @Published private(set) var lastError: String?
    /// Brief one-liner the overlay shows under the input row. Distinct
    /// from `lastError` because we want non-error transitions ("Captured
    /// screen", "Sent to Anthropic…") to surface there too.
    @Published private(set) var statusLine: String?

    @Published private(set) var researchResponse: OpenAICoachResearch.Response?
    @Published private(set) var researchQuestion: String?
    @Published private(set) var researchRelease: CoachGameCatalog.GameRelease?
    @Published private(set) var researchError: String?
    @Published private(set) var isResearching = false
    @Published private(set) var savedLessons: [CoachLesson] = []
    @Published private(set) var lessonLoadError: String?
    @Published private(set) var historyWasClipped = false
    @Published private(set) var openAIUsage = OpenAIUsageLedger()
    @Published private(set) var usageStorageError: String?

    // MARK: - Plumbing

    private weak var appState: AppState?
    private let session: URLSession
    private lazy var reasoningSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config)
    }()
    /// Live save reader. Owned by the AI service so cache invalidation
    /// is co-located with the prompt builder — when the user hits
    /// "refresh save", we wipe the cache and the next prompt is built
    /// from a fresh disk read.
    let liveReader = STS2LiveSaveReader()
    private let gameReference = STS2CoachReference()
    private let lessonStore = CoachLessonStore(file: URL.applicationSupportDirectory
        .appendingPathComponent("AscensionCompanion/vault/coach-lessons.json"))
    private let usageFile = URL.applicationSupportDirectory
        .appendingPathComponent("AscensionCompanion/vault/coach-openai-usage.json")
    private var usageFileReadable = true
    private lazy var researchSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = OpenAICoachResearch.timeout
        return URLSession(configuration: configuration)
    }()
    /// Set by `OverlayController` so the service can notify the
    /// controller when a tracker chip or follow-up message lands —
    /// the controller needs this to bump the "unseen observations"
    /// dot on the collapsed pill. Weak to avoid a retain cycle (the
    /// controller owns AppState, which owns this service).
    weak var observerDelegate: OverlayObserverDelegate?

    /// Display selected by `OverlayController` for macOS 13 screenshot capture.
    var gameDisplayID: CGDirectDisplayID = CGMainDisplayID()

    init(appState: AppState) {
        self.appState = appState
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 90
        self.session = URLSession(configuration: cfg)
        loadLessons()
        loadUsage()
    }

    /// Read the live save right now (bypasses cache) AND emit any
    /// tracker chips that result from the diff against the previous
    /// snapshot. Called by the 4-second poll loop and by the manual
    /// "refresh save" button.
    ///
    /// Why both paths share this method: outcome detection needs to see
    /// every change, including the ones the user triggers by manually
    /// refreshing. Splitting "passive" vs "active" refresh would just
    /// drop tracker beats whenever the user got impatient.
    @discardableResult
    func refreshLiveSnapshot() -> STS2LiveSaveReader.LiveRunSnapshot? {
        let snap = liveReader.snapshot(saveFolder: appState?.saveFolder, forceRefresh: true)
        adoptSnapshot(snap)
        // Emit tracker chips for any diff. We hold the snapshot used
        // for the LAST diff separately from `liveSnapshot` so settings
        // changes that re-read the save don't double-emit deltas.
        if let snap, snap.inProgress {
            let deltas = SnapshotDelta.diff(previous: lastDiffedSnapshot, current: snap)
            for delta in deltas {
                postTracker(for: delta)
            }
            lastDiffedSnapshot = snap
        }
        
        return snap
    }

    private func syncSnapshotForRequest() {
        adoptSnapshot(liveReader.snapshot(saveFolder: appState?.saveFolder, forceRefresh: true))
    }

    /// A live run may change while capture, OCR, or a provider request is suspended.
    private func adoptSnapshot(_ snapshot: STS2LiveSaveReader.LiveRunSnapshot?) {
        let active = snapshot.flatMap { $0.inProgress ? $0 : nil }
        let newSeed = active?.seed
        let newStart = active?.startTime
        let seedChanged = newSeed != nil && newSeed != currentSeed
        let startChanged = newStart != nil && currentRunStartedAt != nil && newStart != currentRunStartedAt
        // A missing or unreadable save leaves activity unknown until a valid read.
        let activityChanged: Bool
        if let snapshot {
            activityChanged = lastKnownRunInProgress != nil && lastKnownRunInProgress != snapshot.inProgress
            lastKnownRunInProgress = snapshot.inProgress
        } else {
            activityChanged = false
        }

        if seedChanged || startChanged || activityChanged {
            invalidateConversationRequests()
        }
        if seedChanged, let newSeed {
            if let oldSeed = currentSeed, !messages.isEmpty {
                OverlayChatStore.save(messages: messages.filter { !$0.isStreaming }, for: oldSeed)
            }
            currentSeed = newSeed
            messages = OverlayChatStore.load(for: newSeed).filter { !$0.isStreaming }
        }
        if seedChanged { currentRunStartedAt = newStart }
        else if let newStart { currentRunStartedAt = newStart }
        liveSnapshot = snapshot
    }

    private func invalidateConversationRequests() {
        conversationGeneration = UUID()
        followupTask?.cancel()
        followupTask = nil
        if messages.contains(where: \.isStreaming) {
            messages.removeAll(where: \.isStreaming)
        }
        isThinking = false
        lastError = nil
        statusLine = nil
        historyWasClipped = false
    }

    /// Cached snapshot the overlay header reads from. Keeping this on
    /// the @Published surface lets SwiftUI redraw the header without
    /// each view holding its own cache or peeking into the reader.
    @Published private(set) var liveSnapshot: STS2LiveSaveReader.LiveRunSnapshot?

    /// The snapshot we last computed a diff against. Distinct from
    /// `liveSnapshot` because the latter can refresh purely for header
    /// rendering whereas this one only advances when we've actually
    /// processed (and posted tracker chips for) the deltas.
    private var lastDiffedSnapshot: STS2LiveSaveReader.LiveRunSnapshot?
    
    private var currentSeed: String?
    private var currentRunStartedAt: Int?
    private var lastKnownRunInProgress: Bool?
    private var conversationGeneration = UUID()
    private var saveChatDebounceWork: DispatchWorkItem?
    
    /// Save the current chat to disk for the active seed, debounced to avoid thrashing during streaming.
    private func scheduleSaveCurrentChat() {
        saveChatDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let seed = self.currentSeed, !self.messages.isEmpty {
                OverlayChatStore.save(messages: self.messages, for: seed)
            }
        }
        saveChatDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    
    /// Save immediately (used for forced overwrite/clear).
    private func saveCurrentChatImmediate() {
        saveChatDebounceWork?.cancel()
        if let seed = currentSeed, !messages.isEmpty {
            OverlayChatStore.save(messages: messages, for: seed)
        }
    }

    // MARK: - Research and lessons

    func research(_ rawQuestion: String) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= OpenAICoachResearch.questionLimit, !isResearching else { return }

        researchError = nil
        researchResponse = nil
        researchQuestion = question
        researchRelease = gameReference.installedRelease()
        guard let key = OverlayKeychain.apiKey(for: Provider.openai.keychainAccount), !key.isEmpty else {
            researchError = "Add an OpenAI API key in Run Coach settings to use research."
            return
        }

        isResearching = true
        defer { isResearching = false }
        do {
            let request = try OpenAICoachResearch.request(
                apiKey: key, question: question, release: researchRelease
            )
            let tracking = beginUsage(.research)
            var report = OpenAIUsageReport(model: nil, serviceTier: nil, tokens: nil, isPartial: true,
                                           searchFeesReported: false)
            defer { finishUsage(tracking, report: report) }
            let (data, response) = try await researchSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw OverlayAIError.malformed("OpenAI returned an invalid research response.")
            }
            guard http.statusCode == 200 else {
                throw OverlayAIError.network(parseProviderError(data: data, status: http.statusCode, provider: "OpenAI"))
            }
            guard let result = try? JSONDecoder().decode(OpenAICoachResearch.Response.self, from: data) else {
                throw OverlayAIError.malformed("OpenAI returned unreadable research results.")
            }
            report = result.usageReport
            researchResponse = result
        } catch let error as URLError where error.code == .timedOut {
            researchError = "Research timed out. You can retry or return to the Coach for local advice."
        } catch {
            researchError = (error as? OverlayAIError)?.message ?? error.localizedDescription
        }
    }

    var lessonScope: (release: CoachGameCatalog.GameRelease?, character: String?) {
        let snapshot = liveReader.snapshot(saveFolder: appState?.saveFolder)
        return (gameReference.installedRelease(), snapshot?.inProgress == true ? snapshot?.character : nil)
    }

    func loadLessons() {
        do {
            savedLessons = try lessonStore.load()
            lessonLoadError = nil
        } catch {
            savedLessons = []
            lessonLoadError = "The saved lessons file could not be read. Existing data was left intact."
        }
    }

    func saveLesson(text: String, source: String, release: CoachGameCatalog.GameRelease?,
                    character: String?, editing id: UUID?) throws {
        try lessonStore.save(text: text, source: source, release: release, character: character, editing: id)
        loadLessons()
    }

    func deleteLesson(id: UUID) throws {
        try lessonStore.delete(id: id)
        loadLessons()
    }

    // MARK: - Public actions

    /// Reset the visible chat while preserving the local usage ledger.
    func clearConversation() {
        invalidateConversationRequests()
        messages.removeAll()
        // Snapshot diff baseline stays — we still want tracker chips
        // for whatever happens next without first re-baselining off a
        // stale read. Setting to current snap ensures the very next
        // diff is empty (no spurious "removed everything" beat).
        lastDiffedSnapshot = liveSnapshot
        
        if let seed = currentSeed {
            OverlayChatStore.save(messages: [], for: seed) // Overwrite with empty
        }
    }

    /// Convert a snapshot delta into a tracker chip and post it into
    /// the chat. Cheap (no model call) — runs on every poll tick when
    /// something changed. Also matches the delta against the most
    /// recent structured advice so the chip can show "matches my pick"
    /// or "different from my pick".
    private func postTracker(for delta: SnapshotDelta) {
        let (verdict, comment) = matchAgainstRecentAdvice(delta: delta)
        let note = TrackerNote(
            kind: TrackerNote.Kind(rawValue: delta.kind.rawValue) ?? .floorAdvanced,
            label: delta.label,
            detail: delta.detail,
            floor: delta.floor,
            matchVerdict: verdict,
            matchComment: comment
        )
        messages.append(.init(role: .tracker, text: delta.label, tracker: note))
        observerDelegate?.notePotentiallyUnseenMessage()
        // Optional auto-follow-up: if the player took something
        // different from our TAKE pick (or skipped), the Coach posts
        // a one-line "OK noted, here's the pivot" assistant message.
        // Off uses zero tokens; on adds one ~100-token call per
        // disagreed-pick — the value of "OK Bash works if you upgrade
        // it" outweighs the cost.
        if (verdict == .different || verdict == .skipped),
           appState?.config.overlayCoachAutoFollowup == true {
            scheduleCoachFollowup(for: note)
        }
    }

    /// Fire a small streaming call asking the model to acknowledge the
    /// player's deviation and offer one-line pivot advice. We deliberately
    /// don't include the screenshot — this is a fast text-only beat
    /// meant to feel conversational, not analytical.
    ///
    /// Coalescing: only one in-flight follow-up at a time. If a second
    /// tracker fires while one is still streaming, we skip — we'd rather
    /// drop the second nudge than emit two stacked Coach replies.
    private var followupTask: Task<Void, Never>?

    private func scheduleCoachFollowup(for note: TrackerNote) {
        if followupTask != nil { return }
        guard let appState else { return }
        let provider = currentProvider()
        guard let key = OverlayKeychain.apiKey(for: provider.keychainAccount),
              !key.isEmpty else { return }
        let model = appState.config.overlayAIModel.isEmpty
            ? provider.defaultModel
            : appState.config.overlayAIModel
        let generation = conversationGeneration
        let priorHistory = capturePriorHistory()
        let runContext = buildRunContext()
        let comment = note.matchComment ?? ""
        let floorContext = note.floor > 0 ? " on floor \(note.floor)" : ""
        let userQuestion = """
        The player just \(verbForFollowup(note.kind)) "\(note.label)"\(floorContext). \
        That's different from what I recommended last (\(comment)). In ONE short \
        sentence (≤ 22 words), acknowledge the pick and give one concrete pivot \
        — what to look for at the NEXT decision. Lead with "OK" or "Got it". \
        Don't restate the pick. Don't lecture. Don't apologize. No bullet \
        points; one sentence only.
        """
        guard let prompt = try? preparePrompt(provider: provider, question: userQuestion,
                                              runContext: runContext, priorHistory: priorHistory,
                                              generation: generation) else { return }
        let placeholder = Message(role: .assistant, text: "", isStreaming: true)
        messages.append(placeholder)
        observerDelegate?.notePotentiallyUnseenMessage()
        let placeholderID = placeholder.id

        followupTask = Task { [weak self] in
            guard let self else { return }
            defer { if conversationGeneration == generation { followupTask = nil } }
            var accumulated = ""
            do {
                let stream = streamProvider(provider: provider, model: model, apiKey: key,
                                            prompt: prompt, screenshotPNG: nil)
                for try await chunk in stream {
                    try requireCurrentConversation(generation)
                    accumulated += chunk
                    if let idx = messages.firstIndex(where: { $0.id == placeholderID }) {
                        messages[idx].text = accumulated
                    }
                }
                try requireCurrentConversation(generation)
                if let idx = messages.firstIndex(where: { $0.id == placeholderID }) {
                    if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        messages.remove(at: idx)
                    } else {
                        messages[idx].isStreaming = false
                    }
                }
            } catch {
                guard conversationGeneration == generation else { return }
                // Silent on follow-up errors — the tracker chip already
                // landed and that's the load-bearing UI. We just drop
                // the empty placeholder so it doesn't dangle.
                if let idx = messages.firstIndex(where: { $0.id == placeholderID }) {
                    messages.remove(at: idx)
                }
            }
        }
    }

    private func verbForFollowup(_ kind: TrackerNote.Kind) -> String {
        switch kind {
        case .cardAdded:    return "took"
        case .cardRemoved:  return "removed"
        case .cardUpgraded: return "upgraded"
        case .relicAdded:   return "picked up the relic"
        case .relicLost:    return "lost the relic"
        case .potionAdded:  return "picked up the potion"
        case .potionUsed:   return "used the potion"
        case .goldSpent:    return "spent"
        case .goldGained:   return "gained"
        case .hpHealed:     return "healed"
        case .hpLost:       return "lost HP from"
        case .floorAdvanced: return "advanced to"
        }
    }

    /// Walk back through the recent assistant messages looking for a
    /// structured plan whose options match the player's actual pick.
    /// Returns a verdict + optional comparison line.
    ///
    /// We only look back ~6 assistant messages — older advice isn't
    /// relevant to "did you take that card?" beats. We deliberately
    /// don't fetch the model again to interpret; the matching here is
    /// pure string compare against the labels we already have.
    private func matchAgainstRecentAdvice(delta: SnapshotDelta)
        -> (TrackerNote.MatchVerdict, String?) {
        let recentAssistant = messages
            .reversed()
            .prefix(20)
            .filter { $0.role == .assistant }
            .prefix(6)

        switch delta.kind {
        case .cardAdded, .relicAdded, .potionAdded:
            // Look for the most recent reward / shop / event plan and
            // compare the label to the picked item.
            for msg in recentAssistant {
                if let plan = msg.rewardPlan {
                    if let verdict = compareLabelToReward(label: delta.label, plan: plan) {
                        return verdict
                    }
                }
                if let plan = msg.shopPlan, delta.kind == .relicAdded || delta.kind == .potionAdded || delta.kind == .cardAdded {
                    if let verdict = compareLabelToShop(label: delta.label, plan: plan) {
                        return verdict
                    }
                }
                if let plan = msg.eventPlan, delta.kind == .relicAdded || delta.kind == .potionAdded || delta.kind == .cardAdded {
                    if let verdict = compareLabelToEvent(label: delta.label, plan: plan) {
                        return verdict
                    }
                }
            }
        case .goldSpent:
            // Look for a shop plan; verify the spend roughly matches our
            // recommended buy total (within 50g — the player may have
            // skipped one MAYBE item).
            for msg in recentAssistant {
                if let plan = msg.shopPlan,
                   let start = plan.goldStart, let after = plan.goldAfter {
                    let recommended = start - after
                    let actual = abs(Int(delta.label.dropLast()) ?? 0) // "-150g"
                    if abs(recommended - actual) <= 50 {
                        return (.matched, "Matches the buy plan I laid out (\(recommended)g)")
                    }
                    return (.different, "I had the buy plan at \(recommended)g")
                }
            }
        default:
            break
        }
        return (.unrelated, nil)
    }

    private func compareLabelToReward(label: String, plan: RewardPlan)
        -> (TrackerNote.MatchVerdict, String?)? {
        guard let pick = plan.options.first(where: { labelsMatch($0.label, label) }) else {
            return nil
        }
        let take = plan.options.first(where: { $0.verdict.uppercased() == "TAKE" })
        if pick.verdict.uppercased() == "TAKE" {
            return (.matched, "Matches my pick")
        }
        if let take {
            return (.different, "I had \(take.label) as TAKE; you took \(pick.label)")
        }
        return (.different, "I had this as \(pick.verdict)")
    }

    private func compareLabelToShop(label: String, plan: ShopPlan)
        -> (TrackerNote.MatchVerdict, String?)? {
        guard let item = plan.items.first(where: { labelsMatch($0.label, label) }) else {
            return nil
        }
        if item.verdict.uppercased() == "BUY" {
            return (.matched, "Matches the buy plan")
        }
        return (.different, "I had this as \(item.verdict)")
    }

    private func compareLabelToEvent(label: String, plan: EventPlan)
        -> (TrackerNote.MatchVerdict, String?)? {
        guard let opt = plan.options.first(where: { labelsMatch($0.label, label) }) else {
            return nil
        }
        if opt.verdict.uppercased() == "TAKE" {
            return (.matched, "Matches my pick")
        }
        return (.different, "I had this as \(opt.verdict)")
    }

    /// Tolerant label matching for `Streamline+` vs `Streamline+1` vs
    /// `streamline+0`. Lowercase, strip non-alphanumerics, compare
    /// stems. The model's labels are human-friendly ("Streamline+");
    /// the snapshot labels are derived from the save's IDs after pretty
    /// printing — they're close but rarely byte-identical.
    private func labelsMatch(_ a: String, _ b: String) -> Bool {
        let na = stem(a)
        let nb = stem(b)
        if na == nb { return true }
        // Allow prefix match for cases where one side has an upgrade
        // suffix the other doesn't ("streamline" vs "streamline1").
        return na.hasPrefix(nb) || nb.hasPrefix(na)
    }

    private func stem(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return s.lowercased().unicodeScalars
            .filter { allowed.contains($0) }
            .reduce(into: "") { $0.append(Character($1)) }
    }

    /// Send the current input to the model. If the user has the
    /// "attach screenshot" flag enabled and we can grab one, we attach
    /// it as a vision input.
    func ask(_ rawQuestion: String, includeScreenshot: Bool? = nil) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isThinking, let appState else { return }
        do {
            try CoachConversationHistory.validateRequestText([question])
        } catch {
            lastError = error.localizedDescription
            return
        }
        let provider = currentProvider()
        guard let key = OverlayKeychain.apiKey(for: provider.keychainAccount),
              !key.isEmpty else {
            messages.append(.init(role: .user, text: question, localOnly: true))
            messages.append(.init(
                role: .assistant,
                text: "Add an API key under Beta → Run Coach to enable the overlay's AI advice. The Vault never sees your key — it's stored on your local disk and used only to call \(provider.displayName) directly.",
                localOnly: true
            ))
            return
        }

        syncSnapshotForRequest()
        let generation = conversationGeneration
        let priorHistory = capturePriorHistory()
        isThinking = true
        defer { if conversationGeneration == generation { isThinking = false } }

        let attach = includeScreenshot ?? appState.config.overlayAttachScreenshot
        var screenshotPNG: Data?
        if attach {
            screenshotPNG = await captureGameScreenPNG(sendingStatus: "Sending to \(provider.displayName)…", generation: generation)
        } else {
            statusLine = "Sending to \(provider.displayName)…"
        }

        guard conversationGeneration == generation else { return }
        let model = appState.config.overlayAIModel.isEmpty
            ? provider.defaultModel
            : appState.config.overlayAIModel
        let visibleTitles = await STS2CoachReference.visibleTitles(in: screenshotPNG)
        syncSnapshotForRequest()
        guard conversationGeneration == generation else { return }
        let runContext = buildRunContext(question: question, visibleTitles: visibleTitles)
        let streamingEnabled = appState.config.overlayStreamingEnabled
        var streamingReplyID: UUID?

        do {
            let prompt = try preparePrompt(provider: provider, question: question, runContext: runContext,
                                           priorHistory: priorHistory, generation: generation)
            messages.append(.init(role: .user, text: question, attachedScreenshot: screenshotPNG != nil))
            if streamingEnabled {
                // Insert the placeholder bubble FIRST so the chat
                // visibly opens with a "the assistant is starting…"
                // beat — without this, the user sees nothing for the
                // ~300ms before the first token lands.
                let placeholder = Message(role: .assistant, text: "", isStreaming: true)
                messages.append(placeholder)
                streamingReplyID = placeholder.id

                var accumulated = ""
                let stream = streamProvider(provider: provider, model: model, apiKey: key,
                                            prompt: prompt, screenshotPNG: screenshotPNG)
                for try await chunk in stream {
                    try requireCurrentConversation(generation)
                    accumulated += chunk
                    if let idx = messages.firstIndex(where: { $0.id == placeholder.id }) {
                        messages[idx].text = accumulated
                    }
                }
                syncSnapshotForRequest()
                try requireCurrentConversation(generation)
                if let idx = messages.firstIndex(where: { $0.id == placeholder.id }) {
                    messages[idx].isStreaming = false
                    if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // Empty response — replace the placeholder with
                        // a humane error so the user isn't left staring
                        // at a blank bubble.
                        messages[idx].text = "⚠︎ Provider returned no content."
                        messages[idx].localOnly = true
                    }
                }
            } else {
                let answer = try await callProvider(provider: provider, model: model, apiKey: key,
                                                    prompt: prompt, screenshotPNG: screenshotPNG)
                syncSnapshotForRequest()
                try requireCurrentConversation(generation)
                messages.append(.init(role: .assistant, text: answer))
            }
            lastError = nil
            statusLine = nil
        } catch is CancellationError {
            return
        } catch {
            guard conversationGeneration == generation else { return }
            let message = (error as? OverlayAIError)?.message ?? (error as NSError).localizedDescription
            statusLine = nil
            lastError = message
            if error is CoachConversationHistory.TextBudgetExceeded { return }
            if let streamingReplyID {
                // A tracker or follow-up may have added messages during the stream.
                guard let idx = messages.firstIndex(where: { $0.id == streamingReplyID }) else { return }
                let partial = messages[idx].text
                messages[idx].text = partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "⚠︎ \(message)"
                    : "\(partial)\n\n⚠︎ Incomplete reply. \(message)"
                messages[idx].isStreaming = false
                messages[idx].localOnly = true
            } else {
                messages.append(.init(role: .assistant, text: "⚠︎ \(message)", localOnly: true))
            }
        }
    }

    // MARK: - Structured specialist actions
    //
    // Specialist buttons use their phase's shared response contract.
    // The decoded plan and summary let the overlay render a visual card.
    //
    // STS2 lets the player draw on its own map — our job is to *show*
    // them what to draw. The same principle applies to card rewards
    // (rank the cards visually), shops (show the buy order), and events
    // (rank each option). Make the decision visible so the player only
    // has to glance at the panel and act.

    /// Execute a structured request end-to-end: refresh save, capture
    /// screen, send the prompt with the JSON schema, parse, post the
    /// assistant message with the right structured payload.
    ///
    /// Centralized here so the per-phase methods stay one-liners and
    /// improvements (cost tracking, error formatting, history pruning)
    /// land in one place.
    private func runStructured(
        kind: CoachGuidance.Decision,
        statusVerb: String
    ) async {
        guard !isThinking, let appState else { return }
        let userQuestion = kind.question
        let provider = currentProvider()
        guard let key = OverlayKeychain.apiKey(for: provider.keychainAccount),
              !key.isEmpty else {
            messages.append(.init(role: .user, text: userQuestion, localOnly: true))
            messages.append(.init(
                role: .assistant,
                text: "Add an API key under Coach → Settings to enable AI advice.", localOnly: true
            ))
            return
        }

        syncSnapshotForRequest()
        let generation = conversationGeneration
        let priorHistory = capturePriorHistory()
        isThinking = true
        defer { if conversationGeneration == generation { isThinking = false } }

        let png: Data?
        if appState.config.overlayAttachScreenshot {
            png = await captureGameScreenPNG(sendingStatus: "\(statusVerb) with \(provider.displayName)…", generation: generation)
        } else {
            png = nil
            statusLine = "Sending run context to \(provider.displayName)…"
        }

        guard conversationGeneration == generation else { return }
        let model = appState.config.overlayAIModel.isEmpty
            ? provider.defaultModel
            : appState.config.overlayAIModel

        let visibleTitles = await STS2CoachReference.visibleTitles(in: png)
        syncSnapshotForRequest()
        guard conversationGeneration == generation else { return }
        let runContext = buildRunContext(question: userQuestion, visibleTitles: visibleTitles)

        do {
            let instructions = CoachGuidance.specialist(kind, hasScreenshot: png != nil)
            let prompt = try preparePrompt(provider: provider, question: instructions,
                                           runContext: runContext, priorHistory: priorHistory, generation: generation)
            messages.append(.init(role: .user, text: userQuestion, attachedScreenshot: png != nil))
            let raw = try await callProvider(provider: provider, model: model, apiKey: key,
                                             prompt: prompt, screenshotPNG: png)
            syncSnapshotForRequest()
            try requireCurrentConversation(generation)
            let assistantMessage = buildAssistantMessage(kind: kind, raw: raw)
            messages.append(assistantMessage)
            lastError = nil
            statusLine = nil
        } catch is CancellationError {
            return
        } catch {
            guard conversationGeneration == generation else { return }
            let message = (error as? OverlayAIError)?.message ?? error.localizedDescription
            lastError = message
            statusLine = nil
            if !(error is CoachConversationHistory.TextBudgetExceeded) {
                messages.append(.init(role: .assistant, text: "⚠︎ \(message)", localOnly: true))
            }
        }
    }

    /// Build the assistant message for a structured response, attempting
    /// to parse the right payload type for the kind. Falls back to a
    /// plain-text bubble when the parse fails.
    private func buildAssistantMessage(kind: CoachGuidance.Decision, raw: String) -> Message {
        switch kind {
        case .path:
            if let plan: PathPlan = decodeJSON(raw), !plan.nodes.isEmpty {
                return .init(role: .assistant, text: plan.summary, pathPlan: plan)
            }
        case .cardReward, .bossRelic:
            if let plan: RewardPlan = decodeJSON(raw), plan.kind == kind.rawValue, !plan.options.isEmpty {
                return .init(role: .assistant, text: plan.summary, rewardPlan: plan)
            }
        case .shop:
            if let plan: ShopPlan = decodeJSON(raw), !plan.items.isEmpty {
                return .init(role: .assistant, text: plan.summary, shopPlan: plan)
            }
        case .event:
            if let plan: EventPlan = decodeJSON(raw), !plan.options.isEmpty {
                return .init(role: .assistant, text: plan.summary, eventPlan: plan)
            }
        case .combat:
            if let plan: CombatPlan = decodeJSON(raw), !plan.plays.isEmpty {
                return .init(role: .assistant, text: plan.summary, combatPlan: plan)
            }
        }
        return .init(role: .assistant, text: summaryOrPlainText(raw))
    }

    private func summaryOrPlainText(_ raw: String) -> String {
        struct SummaryOnly: Decodable { let summary: String }
        if let answer: SummaryOnly = decodeJSON(raw), !answer.summary.isEmpty { return answer.summary }
        return stripCodeFences(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Generic JSON decoder used by every structured action. Tolerates
    /// markdown fences and prose preambles around the JSON object so
    /// imperfect model outputs still parse.
    private func decodeJSON<T: Decodable>(_ raw: String) -> T? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = stripCodeFences(trimmed)
        if let data = candidate.data(using: .utf8),
           let v = try? JSONDecoder().decode(T.self, from: data) {
            return v
        }
        if let extracted = extractFirstJSONObject(from: trimmed),
           let data = extracted.data(using: .utf8),
           let v = try? JSONDecoder().decode(T.self, from: data) {
            return v
        }
        return nil
    }

    private func stripCodeFences(_ s: String) -> String {
        var out = s
        if out.hasPrefix("```") {
            if let firstNewline = out.firstIndex(of: "\n") {
                out = String(out[out.index(after: firstNewline)...])
            }
            if let endRange = out.range(of: "```", options: .backwards) {
                out = String(out[..<endRange.lowerBound])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractFirstJSONObject(from s: String) -> String? {
        guard let start = s.firstIndex(of: "{") else { return nil }
        var depth = 0
        var i = start
        while i < s.endIndex {
            let c = s[i]
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 {
                    return String(s[start...i])
                }
            }
            i = s.index(after: i)
        }
        return nil
    }

    // MARK: - Auto-Assist

    /// One request identifies the phase and returns its summary and matching plan.
    private func runAutoAssist() async {
        guard !isThinking, let appState else { return }
        let provider = currentProvider()
        guard let key = OverlayKeychain.apiKey(for: provider.keychainAccount),
              !key.isEmpty else {
            messages.append(.init(role: .user, text: "Assist: what should I do right now?", localOnly: true))
            messages.append(.init(
                role: .assistant,
                text: "Add an API key under Coach → Settings to enable Assist.", localOnly: true
            ))
            return
        }
        syncSnapshotForRequest()
        let generation = conversationGeneration
        let priorHistory = capturePriorHistory()
        isThinking = true
        defer { if conversationGeneration == generation { isThinking = false } }
        let png: Data?
        if appState.config.overlayAttachScreenshot {
            png = await captureGameScreenPNG(sendingStatus: "Reading the screenshot with \(provider.displayName)…", generation: generation)
        } else {
            png = nil
            statusLine = "Sending run context to \(provider.displayName)…"
        }

        guard conversationGeneration == generation else { return }
        let model = appState.config.overlayAIModel.isEmpty
            ? provider.defaultModel
            : appState.config.overlayAIModel

        let visibleTitles = await STS2CoachReference.visibleTitles(in: png)
        syncSnapshotForRequest()
        guard conversationGeneration == generation else { return }
        let runContext = buildRunContext(visibleTitles: visibleTitles)

        do {
            let instructions = CoachGuidance.assist(hasScreenshot: png != nil)
            let prompt = try preparePrompt(provider: provider, question: instructions,
                                           runContext: runContext, priorHistory: priorHistory, generation: generation)
            messages.append(.init(role: .user, text: "Assist: what should I do right now?", attachedScreenshot: png != nil))
            let raw = try await callProvider(provider: provider, model: model, apiKey: key,
                                             prompt: prompt, screenshotPNG: png)
            syncSnapshotForRequest()
            try requireCurrentConversation(generation)
            messages.append(buildAssistMessage(raw: raw))
            lastError = nil
            statusLine = nil
        } catch is CancellationError {
            return
        } catch {
            guard conversationGeneration == generation else { return }
            let message = (error as? OverlayAIError)?.message ?? error.localizedDescription
            lastError = message
            statusLine = nil
            if !(error is CoachConversationHistory.TextBudgetExceeded) {
                messages.append(.init(role: .assistant, text: "⚠︎ \(message)", localOnly: true))
            }
        }
    }

    /// Decode the summary and the selected phase payload, if present.
    private func buildAssistMessage(raw: String) -> Message {
        struct Wrapper: Decodable {
            let summary: String?
            var path: PathPlan?
            var reward: RewardPlan?
            var shop: ShopPlan?
            var event: EventPlan?
            var combat: CombatPlan?

            private enum CodingKeys: String, CodingKey {
                case phase, summary, path, reward, shop, event, combat
            }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                summary = try? fields.decode(String.self, forKey: .summary)
                guard let phase = try? fields.decode(String.self, forKey: .phase),
                      let decision = CoachGuidance.Decision(rawValue: phase) else { return }
                switch decision {
                case .path: path = try? fields.decode(PathPlan.self, forKey: .path)
                case .cardReward, .bossRelic:
                    if let plan = try? fields.decode(RewardPlan.self, forKey: .reward),
                       plan.kind == phase {
                        reward = plan
                    }
                case .shop: shop = try? fields.decode(ShopPlan.self, forKey: .shop)
                case .event: event = try? fields.decode(EventPlan.self, forKey: .event)
                case .combat: combat = try? fields.decode(CombatPlan.self, forKey: .combat)
                }
            }
        }
        guard let wrapper: Wrapper = decodeJSON(raw) else {
            return .init(role: .assistant, text: summaryOrPlainText(raw))
        }
        let summary = [wrapper.summary, wrapper.path?.summary, wrapper.reward?.summary, wrapper.shop?.summary,
                       wrapper.event?.summary, wrapper.combat?.summary].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return .init(
            role: .assistant,
            text: summary ?? summaryOrPlainText(raw),
            pathPlan: wrapper.path.flatMap { $0.nodes.isEmpty ? nil : $0 },
            rewardPlan: wrapper.reward.flatMap { $0.options.isEmpty ? nil : $0 },
            shopPlan: wrapper.shop.flatMap { $0.items.isEmpty ? nil : $0 },
            eventPlan: wrapper.event.flatMap { $0.options.isEmpty ? nil : $0 },
            combatPlan: wrapper.combat.flatMap { $0.plays.isEmpty ? nil : $0 }
        )
    }

    // MARK: - Token + spend tracking

    private func loadUsage() {
        do {
            openAIUsage = try OpenAIUsageLedger.load(from: usageFile)
            if openAIUsage.recoverInterruptedRequests() { saveUsage() }
        } catch {
            usageFileReadable = false
            usageStorageError = "Usage history could not be loaded. New estimates are available for this launch."
        }
    }

    private func beginUsage(_ kind: OpenAIUsageLedger.Kind) -> UUID {
        let id = openAIUsage.begin(kind)
        saveUsage()
        return id
    }

    private func finishUsage(_ id: UUID, report: OpenAIUsageReport) {
        openAIUsage.finish(id, with: report)
        saveUsage()
    }

    private func saveUsage() {
        guard usageFileReadable else { return }
        do {
            try openAIUsage.save(to: usageFile)
            usageStorageError = nil
        } catch {
            usageStorageError = "Usage changes could not be saved to this Mac."
        }
    }

    /// Quick "Recap" — summarize what we've discussed so far. Useful
    /// at the end of a fight or after a card reward to capture the
    /// thread without re-typing.
    func recap() async {
        guard !messages.isEmpty else {
            messages.append(.init(
                role: .assistant,
                text: "Nothing to recap yet — ask a question or hit \"What should I do?\" first."
            ))
            return
        }
        await ask("Recap the run-coach advice we've discussed in this conversation as 3-5 short bullets a player can act on next. Keep it concrete; don't restate generic STS2 tips.",
                  includeScreenshot: false)
    }

    /// Cluely-style "What should I do?" — but instead of a generic
    /// "look at the screen" prompt, this now does a TWO-pass call:
    ///
    ///   1. Phase detection (cheap text classification of the screen).
    ///   2. Dispatch to the appropriate structured specialist
    ///      (card / relic / shop / event / path / combat).
    ///
    /// The result is the player gets the right visual card without
    /// having to know which chip to press. Cmd+Enter from anywhere
    /// in the overlay routes here.
    func whatShouldIDo() async {
        await runAutoAssist()
    }

    // MARK: - Game-phase actions
    //
    // Each of these is a specialized variant of `ask` with a tightly
    // scoped prompt. The model gets the same live-save context block
    // either way, but the question framing is what produces the
    // difference between "general advice" and "best Defect card to take
    // for a deck that already runs Cold Snap and Streamline." The chips
    // in the overlay call straight into these.

    func askCardPick() async {
        await runStructured(kind: .cardReward, statusVerb: "Ranking cards")
    }

    func askRelicPick() async {
        await runStructured(kind: .bossRelic, statusVerb: "Ranking relics")
    }

    func askShop() async {
        await runStructured(kind: .shop, statusVerb: "Reading shop")
    }

    func askEvent() async {
        await runStructured(kind: .event, statusVerb: "Reading event")
    }

    func askPath() async {
        await runStructured(kind: .path, statusVerb: "Reading map")
    }

    func askCombat() async {
        await runStructured(kind: .combat, statusVerb: "Planning turn")
    }

    func askDeckPlan() async {
        await ask(CoachGuidance.deckPlan, includeScreenshot: false)
    }

    // MARK: - Provider dispatch

    /// Convenience accessor that maps the persisted raw provider string to
    /// our enum, falling back to OpenAI when the user-supplied value is
    /// from a future build we don't recognize.
    func currentProvider() -> Provider {
        let raw = appState?.config.overlayAIProviderRaw ?? "openai"
        return Provider(rawValue: raw) ?? .openai
    }

    private struct RunContext {
        var stableReference = ""
        var decision = ""
    }

    private struct ProviderPrompt {
        let system: String
        let runContext: RunContext
        let priorHistory: CoachConversationHistory
        let question: String
        let generation: UUID

        var currentContext: String {
            let notice = priorHistory.wasClipped
                ? "[conversation history] Some earlier messages were omitted to stay within the history limit."
                : ""
            return [notice, runContext.decision].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        var anthropicSystem: String {
            [system, runContext.stableReference, currentContext].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    private func preparePrompt(
        provider: Provider, question: String, runContext: RunContext,
        priorHistory: CoachConversationHistory, generation: UUID
    ) throws -> ProviderPrompt {
        try requireCurrentConversation(generation)
        let system = CoachGuidance.systemPrompt(customInstructions: appState?.config.overlayCustomSystemPrompt ?? "")
        let prompt = ProviderPrompt(system: system, runContext: runContext, priorHistory: priorHistory,
                                    question: question, generation: generation)
        let text = provider == .openai
            ? [system, runContext.stableReference, prompt.currentContext, question]
            : [prompt.anthropicSystem, question]
        try CoachConversationHistory.validateRequestText(text + priorHistory.turns.map(\.text))
        return prompt
    }

    private func requireCurrentConversation(_ generation: UUID) throws {
        guard conversationGeneration == generation, !Task.isCancelled else { throw CancellationError() }
    }

    private func callProvider(
        provider: Provider, model: String, apiKey: String, prompt: ProviderPrompt, screenshotPNG: Data?
    ) async throws -> String {
        func send() async throws -> String {
            try requireCurrentConversation(prompt.generation)
            switch provider {
            case .openai:
                return try await callOpenAI(model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG)
            case .anthropic:
                return try await callAnthropic(model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG)
            }
        }

        do {
            return try await send()
        } catch {
            let nsErr = error as NSError
            let isTLSOrNetwork = nsErr.domain == NSURLErrorDomain &&
                [NSURLErrorSecureConnectionFailed,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorTimedOut,
                 NSURLErrorCannotConnectToHost].contains(nsErr.code)
            guard isTLSOrNetwork else { throw error }
            try await Task.sleep(nanoseconds: 600_000_000)
            syncSnapshotForRequest()
            return try await send()
        }
    }

    /// Snapshot dialogue before this request adds its own question or streaming placeholder.
    private func capturePriorHistory() -> CoachConversationHistory {
        let history = CoachConversationHistory(priorTurns: messages.compactMap { message in
            guard !message.isStreaming else { return nil }
            let wasLegacyError = message.role == .assistant && message.text.hasPrefix("⚠︎ ")
            return .init(role: message.role.rawValue, text: message.text,
                         localOnly: message.localOnly == true || wasLegacyError)
        })
        if historyWasClipped != history.wasClipped { historyWasClipped = history.wasClipped }
        return history
    }

    /// Separate stable game definitions from the latest save, visible options, and conversation.
    private func buildRunContext(question: String = "", visibleTitles: [String] = []) -> RunContext {
        guard let appState else { return RunContext() }
        var bits: [String] = []
        let snap = liveSnapshot
        let release = gameReference.installedRelease()
        let references = gameReference.promptBlocks(release: release, snapshot: snap,
                                                    question: question, visibleTitles: visibleTitles)
        if let snap, snap.inProgress {
            bits.append(snap.promptBlock())
        }
        if !references.decision.isEmpty { bits.append("[game-reference]\n" + references.decision) }
        if !savedLessons.isEmpty, let release {
            let active = snap.flatMap { $0.inProgress ? $0 : nil }
            let terms = [question] + visibleTitles + (active?.deck ?? []) + (active?.relics ?? [])
            let relevant = CoachLessonStore.relevant(
                savedLessons, release: release, character: active?.character, terms: terms
            )
            if !relevant.isEmpty {
                let notes = relevant.map { lesson in
                    "- " + lesson.text + (lesson.source.map { "\n  Source: " + $0 } ?? "")
                }
                bits.append("[player-saved-lessons]\n" + notes.joined(separator: "\n"))
            }
        }
        if let p = appState.steamAuth.profile {
            bits.append("Steam: \(p.personaName) (\(p.steamID))")
            if let s = p.stats {
                bits.append("Lifetime: \(s.totalRuns) runs · \(s.wins) wins · best A\(s.maxAscension)\(s.preferredCharacter.map { " · main \($0)" } ?? "")")
            }
        }
        let runs = appState.runs
        if !runs.isEmpty {
            let recent = runs.sorted {
                ($0.endedAt ?? $0.parsedAt) > ($1.endedAt ?? $1.parsedAt)
            }.prefix(3)
            for (i, r) in recent.enumerated() {
                let outcome = r.won == true ? "WIN" : "loss"
                let ch = r.character.map { String(describing: $0) } ?? "?"
                let asc = r.ascension.map { "A\($0)" } ?? "A?"
                let floor = r.floorReached.map { " · floor \($0)" } ?? ""
                bits.append("Last run #\(i+1): \(ch) \(asc) — \(outcome)\(floor)")
            }
        }
        return RunContext(stableReference: references.stable, decision: bits.joined(separator: "\n\n"))
    }

    // MARK: - OpenAI

    private func callOpenAI(
        model: String,
        apiKey: String,
        prompt: ProviderPrompt,
        screenshotPNG: Data?
    ) async throws -> String {
        let request = try openAIRequest(
            model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG, streaming: false
        )
        let tracking = beginUsage(.chat)
        var report = OpenAIUsageReport(model: nil, serviceTier: nil, tokens: nil, isPartial: true)
        defer { finishUsage(tracking, report: report) }
        let (data, resp) = try await openAISession(for: model).data(for: request)
        guard let http = resp as? HTTPURLResponse else {
            throw OverlayAIError.network("OpenAI returned a malformed response")
        }
        if http.statusCode != 200 {
            throw OverlayAIError.network(parseProviderError(data: data, status: http.statusCode, provider: "OpenAI"))
        }
        guard let response = try? JSONDecoder().decode(OpenAIChatCompletion.Response.self, from: data) else {
            throw OverlayAIError.malformed("OpenAI returned a malformed completion")
        }
        report = OpenAIUsageReport(
            model: response.model, serviceTier: response.serviceTier, tokens: response.usage?.tokens,
            isPartial: response.finishReason == "length" || response.finishReason == "content_filter"
        )
        if response.finishReason == "length" { throw OverlayAIError.outputLimit }
        guard let answer = response.answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OverlayAIError.malformed("OpenAI returned an empty completion")
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func openAIRequest(
        model: String,
        apiKey: String,
        prompt: ProviderPrompt,
        screenshotPNG: Data?,
        streaming: Bool
    ) throws -> URLRequest {
        try OpenAIChatCompletion.request(
            model: model, apiKey: apiKey, system: prompt.system,
            stableReference: prompt.runContext.stableReference, currentContext: prompt.currentContext,
            history: prompt.priorHistory.turns.map { ($0.role, $0.text) },
            question: prompt.question, screenshotPNG: screenshotPNG, streaming: streaming
        )
    }

    private func openAISession(for model: String) -> URLSession {
        OpenAIChatCompletion.reasoningModels.contains(model) ? reasoningSession : session
    }

    // MARK: - Anthropic

    private func callAnthropic(
        model: String,
        apiKey: String,
        prompt: ProviderPrompt,
        screenshotPNG: Data?
    ) async throws -> String {
        let system = prompt.anthropicSystem
        try CoachConversationHistory.validateRequestText([system, prompt.question] + prompt.priorHistory.turns.map(\.text))
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        var msgs: [[String: Any]] = []
        for turn in prompt.priorHistory.turns {
            msgs.append([
                "role": turn.role,
                "content": [["type": "text", "text": turn.text]],
            ])
        }
        var lastUser: [[String: Any]] = []
        if let png = screenshotPNG {
            let b64 = png.base64EncodedString()
            lastUser.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/png",
                    "data": b64,
                ],
            ])
        }
        lastUser.append(["type": "text", "text": prompt.question])
        msgs.append(["role": "user", "content": lastUser])

        let body: [String: Any] = [
            "model": model,
            "system": system,
            "messages": msgs,
            "max_tokens": 700,
            "temperature": 0.4,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw OverlayAIError.network("Anthropic returned a malformed response")
        }
        if http.statusCode != 200 {
            throw OverlayAIError.network(parseProviderError(data: data, status: http.statusCode, provider: "Anthropic"))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]] else {
            throw OverlayAIError.malformed("Anthropic returned an empty completion")
        }
        var combined = ""
        for part in content {
            if let type = part["type"] as? String, type == "text",
               let text = part["text"] as? String {
                combined.append(text)
            }
        }
        let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw OverlayAIError.malformed("Anthropic returned no text content")
        }
        return trimmed
    }

    private func parseProviderError(data: Data, status: Int, provider: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any],
               let msg = err["message"] as? String {
                return "\(provider) \(status): \(msg)"
            }
            if let msg = obj["message"] as? String {
                return "\(provider) \(status): \(msg)"
            }
        }
        return "\(provider) returned HTTP \(status)"
    }

    // MARK: - Streaming
    //
    // Token-by-token responses for free-form chat. Both providers speak
    // SSE — OpenAI uses the OpenAI-flavored "data: {json}\n\n" framing
    // with a final "data: [DONE]" sentinel; Anthropic uses the messages
    // API streaming format with named events (`content_block_delta`,
    // `message_stop`).
    //
    // We expose a single `streamProvider(...)` AsyncThrowingStream<String>
    // that yields incremental text chunks, then completes (or throws).
    // The caller is responsible for accumulating the chunks into a UI
    // bubble — the stream itself is stateless.
    //
    // Why structured calls don't go through here: a JSON object can't
    // render until it's fully parsed, and a half-streamed JSON would
    // either look like garbage or trigger a parse failure on every
    // intermediate token. For structured paths the value of streaming
    // is roughly zero; for free-form chat it's the difference between
    // "the chat is alive" and "the chat is broken".

    private func streamProvider(
        provider: Provider, model: String, apiKey: String, prompt: ProviderPrompt, screenshotPNG: Data?
    ) -> AsyncThrowingStream<String, Error> {
        switch provider {
        case .openai:
            return streamOpenAI(model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG)
        case .anthropic:
            return streamAnthropic(model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG)
        }
    }

    private func streamOpenAI(
        model: String,
        apiKey: String,
        prompt: ProviderPrompt,
        screenshotPNG: Data?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try requireCurrentConversation(prompt.generation)
                    let request = try openAIRequest(
                        model: model, apiKey: apiKey, prompt: prompt, screenshotPNG: screenshotPNG, streaming: true
                    )
                    let tracking = beginUsage(.chat)
                    var usage = OpenAIChatCompletion.StreamUsage()
                    defer { finishUsage(tracking, report: usage.report) }
                    let (bytes, resp) = try await openAISession(for: model).bytes(for: request)
                    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                        // Drain the body so we can show a real error
                        // message instead of just "HTTP 401".
                        var bodyData = Data()
                        for try await byte in bytes { bodyData.append(byte) }
                        throw OverlayAIError.network(
                            parseProviderError(data: bodyData,
                                               status: http.statusCode,
                                               provider: "OpenAI")
                        )
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        // OpenAI prefixes every event with "data: ".
                        // The terminal sentinel is literally "data: [DONE]".
                        guard line.hasPrefix("data: ") else { continue }
                        let payload = String(line.dropFirst(6))
                        if payload == "[DONE]" {
                            usage.markDone()
                            break
                        }
                        guard let response = try? JSONDecoder().decode(
                            OpenAIChatCompletion.Response.self, from: Data(payload.utf8)
                        ) else { continue }
                        if let chunk = response.delta, !chunk.isEmpty {
                            continuation.yield(chunk)
                        }
                        usage.observe(response)
                    }
                    if usage.reachedOutputLimit { throw OverlayAIError.outputLimit }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamAnthropic(
        model: String,
        apiKey: String,
        prompt: ProviderPrompt,
        screenshotPNG: Data?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try requireCurrentConversation(prompt.generation)
                    let system = prompt.anthropicSystem
                    try CoachConversationHistory.validateRequestText([system, prompt.question] + prompt.priorHistory.turns.map(\.text))
                    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    var msgs: [[String: Any]] = []
                    for turn in prompt.priorHistory.turns {
                        msgs.append([
                            "role": turn.role,
                            "content": [["type": "text", "text": turn.text]],
                        ])
                    }
                    var lastUser: [[String: Any]] = []
                    if let png = screenshotPNG {
                        let b64 = png.base64EncodedString()
                        lastUser.append([
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": "image/png",
                                "data": b64,
                            ],
                        ])
                    }
                    lastUser.append(["type": "text", "text": prompt.question])
                    msgs.append(["role": "user", "content": lastUser])

                    let body: [String: Any] = [
                        "model": model,
                        "system": system,
                        "messages": msgs,
                        "max_tokens": 700,
                        "temperature": 0.4,
                        "stream": true,
                    ]
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await session.bytes(for: req)
                    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                        var bodyData = Data()
                        for try await byte in bytes { bodyData.append(byte) }
                        throw OverlayAIError.network(
                            parseProviderError(data: bodyData,
                                               status: http.statusCode,
                                               provider: "Anthropic")
                        )
                    }

                    // Anthropic sends pairs of `event: <name>` and
                    // `data: <json>` lines per SSE message. We only care
                    // about `content_block_delta` events with a text
                    // delta — `ping`, `message_start`, etc. are
                    // headers we can ignore for the streaming UI.
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data: ") else { continue }
                        let payload = String(line.dropFirst(6))
                        guard let data = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = obj["type"] as? String
                        else { continue }
                        if type == "message_stop" { break }
                        if type == "content_block_delta",
                           let delta = obj["delta"] as? [String: Any],
                           let chunk = delta["text"] as? String,
                           !chunk.isEmpty {
                            continuation.yield(chunk)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Screenshot capture

    // MARK: - Screen capture permission

    /// Current TCC screen-recording grant state. Published so the
    /// BetaView and overlay pill can surface a clear "go grant this"
    /// banner instead of silently failing mid-game.
    @Published private(set) var screenCaptureGranted: Bool = CGPreflightScreenCaptureAccess()

    /// Re-checks the TCC grant and updates `screenCaptureGranted`.
    /// Call after a permission prompt resolves (from `applyEnabled` in
    /// OverlayController) so the UI reflects the new state immediately.
    func refreshScreenCaptureStatus() {
        screenCaptureGranted = CGPreflightScreenCaptureAccess()
    }

    /// Triggers the TCC screen-recording dialog if not yet granted, then
    /// refreshes `screenCaptureGranted`. Safe to call from BetaView buttons
    /// so ScreenCaptureKit doesn't need to be imported there.
    func prewarmAndRefresh() {
        guard #available(macOS 14.0, *) else {
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
            return
        }
        Task { @MainActor [weak self] in
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            self?.screenCaptureGranted = CGPreflightScreenCaptureAccess()
        }
    }

    // MARK: - Screenshot capture

    /// macOS 14 and later capture only the game's window, even if it is covered.
    @available(macOS 14.0, *)
    private func captureGameWindowPNG() async -> Data? {
        guard CGPreflightScreenCaptureAccess() else {
            screenCaptureGranted = false
            return nil
        }
        screenCaptureGranted = true
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true)
            let gameWindow = content.windows.filter {
                $0.owningApplication?.bundleIdentifier.caseInsensitiveCompare("com.megacrit.SlayTheSpire2") == .orderedSame
                    && $0.frame.width > 0 && $0.frame.height > 0
            }.max {
                $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
            }
            guard let gameWindow else { return nil }

            let filter = SCContentFilter(desktopIndependentWindow: gameWindow)
            let pixelScale = CGFloat(filter.pointPixelScale)
            let width = filter.contentRect.width * pixelScale
            let height = filter.contentRect.height * pixelScale
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            let scale = min(1, 1280 / max(width, height))
            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int((width * scale).rounded()))
            cfg.height = max(1, Int((height * scale).rounded()))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: cfg
            )
            return scaledPNG(from: cgImage, maxDimension: 1280)
        } catch {
            screenCaptureGranted = CGPreflightScreenCaptureAccess()
            return nil
        }
    }

    private func captureGameScreenPNG(sendingStatus: String, generation: UUID) async -> Data? {
        let png: Data?
        if #available(macOS 14.0, *) {
            statusLine = "Capturing the game window…"
            png = await captureGameWindowPNG()
        } else {
            statusLine = "Capturing the selected display…"
            refreshScreenCaptureStatus()
            png = screenCaptureGranted ? captureActiveDisplayPNG(maxDimension: 1280, displayID: gameDisplayID) : nil
        }
        guard conversationGeneration == generation, !Task.isCancelled else { return nil }
        if png != nil {
            statusLine = sendingStatus
        } else if !screenCaptureGranted {
            statusLine = "Allow Screen Recording in System Settings. Continuing without a screenshot."
        } else if #available(macOS 14.0, *) {
            statusLine = "Couldn’t capture Slay the Spire 2. Keep its window open. Continuing without a screenshot."
        } else {
            statusLine = "Couldn’t capture the selected display. Continuing without a screenshot."
        }
        return png
    }

    /// Shared PNG encoder: downscales a CGImage to fit within `maxDimension`
    /// and encodes it as PNG. Used by both the SCKit and legacy paths.
    nonisolated func scaledPNG(from cgImage: CGImage, maxDimension: CGFloat = 1280) -> Data? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let scale = min(1, maxDimension / max(w, h))
        let targetW = Int((w * scale).rounded())
        let targetH = Int((h * scale).rounded())
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: targetW, height: targetH))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: targetW, height: targetH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        nsImage.draw(in: NSRect(x: 0, y: 0, width: targetW, height: targetH))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Display capture for macOS 13, before ScreenCaptureKit supported single screenshots.
    private nonisolated func captureActiveDisplayPNG(maxDimension: CGFloat,
                                                    displayID: CGDirectDisplayID) -> Data? {
        guard let cgImage = CGDisplayCreateImage(displayID) else { return nil }
        return scaledPNG(from: cgImage, maxDimension: maxDimension)
    }
}

// =========================================================================
// Errors
// =========================================================================

enum OverlayAIError: Error {
    case network(String)
    case malformed(String)
    case outputLimit
    case noKey
    var message: String {
        switch self {
        case .network(let s):   return s
        case .malformed(let s): return s
        case .outputLimit:      return "OpenAI reached its output limit before finishing the answer."
        case .noKey:            return "No API key configured."
        }
    }
}
import Foundation

@MainActor
final class OverlayChatStore {
    
    private static func chatFileURL(for seed: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
        let chatsDir = support
            .appendingPathComponent("AscensionCompanion", isDirectory: true)
            .appendingPathComponent("vault", isDirectory: true)
            .appendingPathComponent("chats", isDirectory: true)
        
        try? FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)
        
        // Strip out any weird characters from seed just in case
        let safeSeed = seed.components(separatedBy: .alphanumerics.inverted).joined()
        return chatsDir.appendingPathComponent("\(safeSeed).json")
    }
    
    static func save(messages: [OverlayAIService.Message], for seed: String) {
        let url = chatFileURL(for: seed)
        do {
            let data = try JSONEncoder().encode(messages)
            try data.write(to: url, options: .atomic)
        } catch {
            print("Failed to save chat for seed \(seed): \(error)")
        }
    }
    
    static func load(for seed: String) -> [OverlayAIService.Message] {
        let url = chatFileURL(for: seed)
        guard let data = try? Data(contentsOf: url),
              let messages = try? JSONDecoder().decode([OverlayAIService.Message].self, from: data) else {
            return []
        }
        return messages
    }
}
