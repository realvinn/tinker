import Foundation
import TinkerCore

/// `UserDefaults`-backed persistence for the shell.
final class DefaultsStore: KeyValueStore {
    private let defaults = UserDefaults.standard

    func bool(forKey key: String) -> Bool? {
        defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
    }
    func setBool(_ value: Bool, forKey key: String) { defaults.set(value, forKey: key) }

    func float(forKey key: String) -> Float? {
        defaults.object(forKey: key) == nil ? nil : defaults.float(forKey: key)
    }
    func setFloat(_ value: Float, forKey key: String) { defaults.set(value, forKey: key) }

    func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    func setString(_ value: String?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
