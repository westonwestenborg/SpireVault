import Foundation

/// The two layouts the native coach recognizes for a live STS2 save.
public struct STS2LiveSaveShape {
    public let player: [String: Any]
    public let mapHistory: [[Any]]
    public let act: Int?
    /// Used locally to distinguish runs even when the floor is unknown.
    public let startTime: Int?
    /// Used as the existing per-run chat storage key, never sent to the model.
    public let seed: String?

    public init?(object: [String: Any], isCurrentRunFile: Bool) {
        guard let players = object["players"] as? [[String: Any]], let player = players.first else {
            return nil
        }
        self.player = player
        startTime = (object["start_time"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let rng = object["rng"] as? [String: Any]
        seed = Self.seedString(object["seed"]) ?? Self.seedString(rng?["seed"])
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

    private static func seedString(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? Int64 { return String(number) }
        if let number = value as? UInt64 { return String(number) }
        return nil
    }
}
