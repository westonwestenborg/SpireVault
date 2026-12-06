import Foundation
import XCTest
@testable import VaultCore

final class STS2LiveSaveShapeTests: XCTestCase {
    func testSchema22CurrentRunSuppliesPlayerAndActWithoutInventingRouteHistory() throws {
        let json = Data("""
        {
          "schema_version": 22, "current_act_index": 1,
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
        XCTAssertTrue(shape.mapHistory.isEmpty)
        XCTAssertNil(STS2LiveSaveShape(object: object, isCurrentRunFile: false))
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
