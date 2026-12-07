import Foundation
import XCTest
@testable import VaultCore

final class CoachCharacterGuidanceTests: XCTestCase {
    func testReturnsOnlyActiveCharacterGuidance() throws {
        let release = try release()
        for (id, title, cue) in [
            ("ironclad", "The Ironclad", "Exhaust"),
            ("silent", "The Silent", "Sly"),
            ("regent", "The Regent", "Sovereign Blade"),
            ("necrobinder", "The Necrobinder", "Doom"),
            ("defect", "The Defect", "Evoke"),
            ("fool", "The Fool", "Melody"),
        ] {
            let block = try XCTUnwrap(CoachCharacterGuidance.promptBlock(release: release, character: id))
            XCTAssertTrue(block.hasPrefix("Character coaching notes for \(title)\n"))
            XCTAssertTrue(block.contains(cue))
            XCTAssertEqual(block.split(separator: "\n").filter { $0.hasPrefix("- ") }.count, 3)
            XCTAssertLessThanOrEqual(block.split(whereSeparator: \.isWhitespace).count, 150)
            XCTAssertEqual(block, CoachCharacterGuidance.promptBlock(release: release, character: id))
        }
    }

    func testMissingOrMismatchedReleaseAndUnknownCharactersOmitNotes() throws {
        XCTAssertNil(CoachCharacterGuidance.promptBlock(release: nil, character: "silent"))
        XCTAssertNil(CoachCharacterGuidance.promptBlock(release: try release(version: "v0.115.0"), character: "silent"))
        XCTAssertNil(CoachCharacterGuidance.promptBlock(release: try release(commit: "another"), character: "silent"))
        XCTAssertNil(CoachCharacterGuidance.promptBlock(release: try release(), character: nil))
        XCTAssertNil(CoachCharacterGuidance.promptBlock(release: try release(), character: "future_character"))
    }

    func testMechanicsMatchPinnedArchiveWhenCatalogIsAvailable() throws {
        guard let path = ProcessInfo.processInfo.environment["SPIREVAULT_TEST_CATALOG"] else {
            throw XCTSkip("Set SPIREVAULT_TEST_CATALOG to check the character notes against the pinned archive.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let release = try release()
        let catalog = try XCTUnwrap(CoachGameCatalog(data: data, release: release))
        XCTAssertEqual(catalog.sourceCommit, "f0ae87c82be5ddc27230d5b2098d715f51cd3136")
        for id in ["IRONCLAD", "SILENT", "REGENT", "NECROBINDER", "DEFECT", "FOOL"] {
            let character = try XCTUnwrap(catalog.definition(kind: "character", id: id))
            let block = try XCTUnwrap(CoachCharacterGuidance.promptBlock(release: release, character: id.lowercased()))
            XCTAssertTrue(block.contains(character.name))
        }

        let evidence: [(kind: String, id: String, effect: String)] = [
            ("keyword", "EXHAUST", "Removed until the end of combat"),
            ("power", "STRENGTH", "Increases attack damage"),
            ("power", "VULNERABLE", "more damage from Attacks"),
            ("relic", "BURNING_BLOOD", "At the end of combat, heal"),

            ("keyword", "SLY", "discarded from your Hand before the end of your turn, play it for free"),
            ("power", "POISON", "lose HP at the start of their turn"),
            ("card", "SHIV", "0 energy, Exhaust"),

            ("card", "VENERATE", "Gain [star:2]"),
            ("card", "FALLING_STAR", "0 energy, 2 Stars"),
            ("mechanic", "FORGE", "add Sovereign Blade into your Hand. Adds additional damage"),
            ("card", "SOVEREIGN_BLADE", "2 energy, Retain"),
            ("keyword", "RETAIN", "not discarded at the end of turn"),

            ("mechanic", "SUMMON", "If already summoned, raise his Max HP for this combat"),
            ("power", "DOOM", "At the end of the enemy turn"),
            ("power", "DOOM", "or less HP, it dies"),
            ("card", "SOUL", "Draw 2 cards"),

            ("mechanic", "CHANNELING", "no empty slots, your first Orb is automatically Evoked"),
            ("mechanic", "EVOKE", "use its Evoke effect"),
            ("power", "FOCUS", "Increases the effectiveness of Orbs"),
            ("card", "DARKNESS", "Trigger the passive ability of all Dark Orbs"),

            ("mechanic", "CHO_MELODY", "played a “Cho” card this turn"),
            ("mechanic", "KI_MELODY", "played a “Ki” card this turn"),
            ("mechanic", "WAH_MELODY", "played a “Wah” card this turn"),
            ("mechanic", "ARROW", "Impale a target"),
            ("power", "IMPALED", "Dislodged after you hit this enemy 3 more times"),
            ("card", "MOURNING_BLOW", "Transform this into Sadness and return it to your Hand"),
            ("card", "SADNESS", "Retain, Unplayable"),
            ("card", "OPTIMISM", "Exhaust ALL Sadness in your Hand"),
            ("card", "PUNCH_OF_JOY", "Transform 1 random Sadness in your Hand into Joy"),
            ("card", "JOY", "Gain [energy:1]. Draw 1 card"),
        ]
        for fact in evidence {
            let entry = try XCTUnwrap(catalog.definition(kind: fact.kind, id: fact.id))
            XCTAssertTrue(entry.description.contains(fact.effect), "\(fact.kind) \(fact.id) changed")
        }
    }

    private func release(version: String = "v0.114.0", commit: String = "a7b9a9c0") throws -> CoachGameCatalog.GameRelease {
        let data = try JSONSerialization.data(withJSONObject: ["version": version, "commit": commit])
        return try JSONDecoder().decode(CoachGameCatalog.GameRelease.self, from: data)
    }
}
