import Foundation

/// The two layouts the native coach recognizes for a live STS2 save.
public struct STS2LiveSaveShape {
    public let player: [String: Any]
    public let mapHistory: [[Any]]
    public let act: Int?

    public init?(object: [String: Any], isCurrentRunFile: Bool) {
        guard let players = object["players"] as? [[String: Any]], let player = players.first else {
            return nil
        }
        self.player = player
        if let history = object["map_point_history"] as? [[Any]] {
            mapHistory = history
            act = history.isEmpty ? nil : history.count
        } else {
            // Schema 22's active save holds the current act and the visited
            // coordinates within it, but not a total floor or the route log.
            guard isCurrentRunFile,
                  let schema = object["schema_version"] as? Int, schema >= 22,
                  let index = object["current_act_index"] as? Int, (0..<20).contains(index),
                  object["visited_map_coords"] is [[String: Any]],
                  player["deck"] is [[String: Any]]
            else { return nil }
            mapHistory = []
            act = index + 1
        }
    }
}
