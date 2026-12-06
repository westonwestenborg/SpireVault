import Foundation
import XCTest
@testable import VaultCore

final class STS2LiveSaveShapeTests: XCTestCase {
    func testSchema22CurrentRunSuppliesPlayerAndActWithoutInventingRouteHistory() throws {
        let json = Data("""
        {
          "schema_version": 22, "current_act_index": 1,
          "start_time": 12345, "rng": {"seed": "TEST-RUN"},
          "visited_map_coords": [{"col": 3, "row": 0}],
          "players": [{
            "character_id": "CHARACTER.IRONCLAD", "current_hp": 70,
            "deck": [{"id": "CARD.BASH", "current_upgrade_level": 1}],
            "relics": [{"id": "RELIC.BURNING_BLOOD"}]
          }]
        }
        """.utf8)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let shape = try XCTUnwrap(STS2LiveSaveShape(object: object, isCurrentRunFile: true))
        XCTAssertEqual(shape.player["character_id"] as? String, "CHARACTER.IRONCLAD")
        XCTAssertEqual((shape.player["deck"] as? [[String: Any]])?.first?["current_upgrade_level"] as? Int, 1)
        XCTAssertEqual(shape.act, 2)
        XCTAssertEqual(shape.startTime, 12345)
        XCTAssertEqual(shape.seed, "TEST-RUN")
        XCTAssertTrue(shape.mapHistory.isEmpty)
        XCTAssertNil(STS2LiveSaveShape(object: object, isCurrentRunFile: false))
    }

    func testIntegerSeedAndLegacySeedPrecedence() throws {
        let modern: [String: Any] = [
            "schema_version": 22, "current_act_index": 0, "visited_map_coords": [[String: Any]](),
            "players": [["deck": [[String: Any]]()]], "rng": ["seed": UInt64.max],
        ]
        let shape = try XCTUnwrap(STS2LiveSaveShape(object: modern, isCurrentRunFile: true))
        XCTAssertEqual(shape.seed, String(UInt64.max))
        var legacy = modern
        legacy["seed"] = "OLD-SEED"
        XCTAssertEqual(STS2LiveSaveShape(object: legacy, isCurrentRunFile: true)?.seed, "OLD-SEED")
    }

    func testLegacyHistoryStillRecognized() throws {
        let object: [String: Any] = [
            "players": [["character_id": "CHARACTER.DEFECT"]],
            "map_point_history": [[["map_point_type": "shop"]]],
        ]
        let shape = try XCTUnwrap(STS2LiveSaveShape(object: object, isCurrentRunFile: true))
        XCTAssertEqual(shape.act, 1)
        XCTAssertEqual(shape.mapHistory.count, 1)
    }
}
