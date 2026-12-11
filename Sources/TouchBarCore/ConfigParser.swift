import Foundation

/// A whole bar: its items plus its gesture bindings. `gestures` is optional in the JSON, so
/// every v1 `{"items":[...]}` config still loads with the default gesture mapping.
public struct BarConfig: Equatable {
    public let items: [Item]
    public let gestures: GestureConfig

    public init(items: [Item], gestures: GestureConfig = .default) {
        self.items = items
        self.gestures = gestures
    }
}

private struct ConfigRoot: Decodable {
    let items: [Item]
    let gestures: GestureConfig?
}

/// Parses `{"items":[...], "gestures":{...}}`. Never traps: every failure is a thrown
/// `ConfigError`.
public func parseBarConfig(_ data: Data) throws -> BarConfig {
    guard let json = try? JSONSerialization.jsonObject(with: data) else {
        throw ConfigError.malformed("not valid JSON")
    }
    guard json is [String: Any] else {
        throw ConfigError.wrongRootShape("expected a JSON object with an \"items\" array at the root")
    }

    do {
        let root = try JSONDecoder().decode(ConfigRoot.self, from: data)
        return BarConfig(items: root.items, gestures: root.gestures ?? .default)
    } catch let DecodingError.keyNotFound(key, _) where key.stringValue == "items" {
        throw ConfigError.wrongRootShape("root object has no \"items\" array")
    } catch {
        throw ConfigError.malformed(String(describing: error))
    }
}

/// Items only. Retained because most callers don't care about gestures.
public func parseConfig(_ data: Data) throws -> [Item] {
    try parseBarConfig(data).items
}
