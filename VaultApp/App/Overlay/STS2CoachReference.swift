import AppKit
import Foundation
import Vision
import struct VaultCore.CoachGameCatalog
import enum VaultCore.CoachCharacterGuidance
import enum VaultCore.CoachTextRecognitionDeadline

@MainActor
final class STS2CoachReference {
    private struct CachedCatalog {
        let release: CoachGameCatalog.GameRelease
        let modifiedAt: Date?
        let catalog: CoachGameCatalog?
    }

    private var cache: CachedCatalog?

    func promptBlocks(
        release: CoachGameCatalog.GameRelease?, snapshot: STS2LiveSaveReader.LiveRunSnapshot?,
        question: String, visibleTitles: [String]
    ) -> (stable: String, decision: String) {
        guard let release else {
            return ("[game-reference] Installed game build unknown. No verified definitions.", "")
        }
        let build = "[game-reference] Installed Slay the Spire 2 \(release.version), game commit \(release.commit)."
        guard let catalog = catalog(for: release) else {
            return (build + " No matching local catalog. Verify effects against visible game text.", "")
        }

        let active = snapshot.flatMap { $0.inProgress ? $0 : nil }
        let facts = catalog.referenceBlocks(
            deck: active?.deck ?? [], relics: active?.relics ?? [], potions: active?.potions ?? [],
            character: active?.character, mode: active?.gameMode == "normal" ? "standard" : active?.gameMode,
            ascension: active?.ascension, question: question, visibleTitles: visibleTitles
        )
        let provenance = " Definitions: Spire Codex archive \(catalog.sourceCommit.prefix(12))."
        var stableParts = [build + provenance, facts.stable]
        if let guidance = CoachCharacterGuidance.promptBlock(release: release, character: active?.character) {
            stableParts.append("[character-strategy]\n" + guidance)
        }
        let stable = stableParts.filter { !$0.isEmpty }.joined(separator: "\n")
        return (stable, facts.decision)
    }

    /// Vision works locally on the same frame already captured for the coach.
    /// The returned lines are used only for catalog matching, never sent as raw OCR.
    nonisolated static func visibleTitles(in screenshot: Data?) async -> [String] {
        guard let screenshot else { return [] }
        let recognition = VisionTitleRecognition()
        return await CoachTextRecognitionDeadline.recognize(timeout: 2) {
            recognition.titles(in: screenshot)
        } cancel: {
            recognition.cancel()
        }
    }

    func installedRelease() -> CoachGameCatalog.GameRelease? {
        let running = NSWorkspace.shared.runningApplications.first {
            let name = ($0.localizedName ?? "").lowercased()
            let id = ($0.bundleIdentifier ?? "").lowercased()
            return name.contains("slay the spire 2") || id.contains("slaythespire2") || id.contains("slay_the_spire_2")
        }
        let app = running?.bundleURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam/steamapps/common/Slay the Spire 2/SlayTheSpire2.app")
        let info = app.appendingPathComponent("Contents/Resources/release_info.json")
        guard let data = try? Data(contentsOf: info),
              let release = try? JSONDecoder().decode(CoachGameCatalog.GameRelease.self, from: data),
              release.version.range(of: #"^v[0-9]+(?:\.[0-9]+)+$"#, options: .regularExpression) != nil
        else { return nil }
        return release
    }

    private func catalog(for release: CoachGameCatalog.GameRelease) -> CoachGameCatalog? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let url = support.appendingPathComponent("AscensionCompanion/vault/coach-catalogs")
            .appendingPathComponent(release.version + ".json")
        let modifiedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cache, cache.release == release, cache.modifiedAt == modifiedAt {
            return cache.catalog
        }
        let catalog = (try? Data(contentsOf: url)).flatMap { CoachGameCatalog(data: $0, release: release) }
        cache = CachedCatalog(release: release, modifiedAt: modifiedAt, catalog: catalog)
        return catalog
    }
}

/// A timed-out Vision worker may continue if the framework does not cooperate.
/// Keep at most one hardware request in flight. Later calls still use screenshots.
private final class VisionTitleRecognition: @unchecked Sendable {
    private static let slot = DispatchSemaphore(value: 1)
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var cancelled = false

    func titles(in screenshot: Data) -> [String] {
        guard Self.slot.wait(timeout: .now()) == .success else { return [] }
        defer { Self.slot.signal() }
        guard lock.withLock({ !cancelled }) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.012
        let shouldPerform = lock.withLock {
            guard !cancelled else { return false }
            self.request = request
            return true
        }
        guard shouldPerform else { return [] }
        defer { lock.withLock { self.request = nil } }
        do {
            try VNImageRequestHandler(data: screenshot).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        } catch {
            return []
        }
    }

    func cancel() {
        let request = lock.withLock {
            cancelled = true
            return self.request
        }
        request?.cancel()
    }
}
