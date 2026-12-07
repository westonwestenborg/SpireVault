import Foundation
import XCTest
@testable import VaultCore

final class CoachLessonStoreTests: XCTestCase {
    func testSaveEditDuplicateAndDeletePersistAcrossInstances() throws {
        let file = try temporaryFile()
        let store = CoachLessonStore(file: file)
        let installed = try release()
        XCTAssertTrue(try store.load().isEmpty)
        try store.save(text: "Take Frost against long fights", source: " Run review ",
                       release: installed, character: "Defect")
        try store.save(text: "Take Frost against long fights", source: "Run review",
                       release: installed, character: "defect")
        let written = try CoachLessonStore(file: file).load()
        XCTAssertEqual(written.count, 1)
        let lesson = try XCTUnwrap(written.first)
        XCTAssertEqual(lesson.character, "defect")
        XCTAssertEqual(lesson.source, "Run review")
        try store.save(text: "Prioritize Frost in slow fights", source: "", release: nil, character: nil, editing: lesson.id)
        let edited = try XCTUnwrap(try CoachLessonStore(file: file).load().first)
        XCTAssertEqual(edited.id, lesson.id)
        XCTAssertEqual(edited.createdAt, lesson.createdAt)
        XCTAssertEqual(edited.character, "defect")
        XCTAssertEqual(edited.commit, "a7b9a9c0")
        XCTAssertEqual(edited.text, "Prioritize Frost in slow fights")
        XCTAssertNil(edited.source)
        try store.save(text: "A different lesson", source: "", release: installed, character: "defect")
        XCTAssertThrowsError(try store.save(text: "A different lesson", source: "", release: nil,
                                              character: nil, editing: lesson.id))
        XCTAssertEqual(try store.load().first(where: { $0.id == lesson.id })?.text, edited.text)
        for lesson in try store.load() { try store.delete(id: lesson.id) }
        XCTAssertTrue(try CoachLessonStore(file: file).load().isEmpty)
    }

    func testRetrievalUsesCurrentVersionCommitCharacterAndTerms() throws {
        let store = try CoachLessonStore(file: temporaryFile())
        let installed = try release()
        try store.save(text: "Frost helps with scaling", source: "", release: installed, character: nil)
        try store.save(text: "General routing note", source: "", release: installed, character: nil)
        try store.save(text: "Frost from another build", source: "", release: try release(commit: "old"), character: "defect")
        try store.save(text: "Frost from another version", source: "", release: try release(version: "v0.113.0"), character: "defect")
        try store.save(text: "Frost on another character", source: "", release: installed, character: "silent")
        try store.save(text: "Know your starting relic", source: "", release: installed, character: "defect")
        try store.save(text: "Frost gets stronger with focus", source: "", release: installed, character: "defect")
        let saved = try store.load()
        XCTAssertEqual(CoachLessonStore.relevant(saved, release: installed, character: "DEFECT", terms: ["gain_frost+"]).map(\.text),
                       ["Frost gets stronger with focus", "Frost helps with scaling", "Know your starting relic"])
        XCTAssertEqual(CoachLessonStore.relevant(saved, release: installed, character: nil, terms: ["frost"]).count, 1)
    }

    func testMalformedFileSurvivesAttemptedSave() throws {
        let file = try temporaryFile()
        let corrupt = Data("this is not json".utf8)
        try corrupt.write(to: file)
        let store = CoachLessonStore(file: file)
        let installed = try release()
        XCTAssertThrowsError(try store.save(text: "Test", source: "", release: installed, character: nil))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }

    private func temporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("coach-lessons.json")
    }

    private func release(version: String = "v0.114.0", commit: String = "a7b9a9c0") throws -> CoachGameCatalog.GameRelease {
        try JSONDecoder().decode(CoachGameCatalog.GameRelease.self,
                                 from: Data(#"{"version":"\#(version)","commit":"\#(commit)"}"#.utf8))
    }
}
