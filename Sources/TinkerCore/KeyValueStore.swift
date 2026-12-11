import Foundation

/// Minimal persistence seam so `TinkerCore` stays UI/dependency-free.
/// The app provides a `UserDefaults`-backed implementation; tests use an in-memory one.
public protocol KeyValueStore: AnyObject {
    func bool(forKey key: String) -> Bool?
    func setBool(_ value: Bool, forKey key: String)
    func float(forKey key: String) -> Float?
    func setFloat(_ value: Float, forKey key: String)
    func string(forKey key: String) -> String?
    func setString(_ value: String?, forKey key: String)
}
