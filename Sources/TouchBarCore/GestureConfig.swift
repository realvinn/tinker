import Foundation

/// What a finger-count pan controls.
public enum GestureTarget: String, Equatable, CaseIterable {
    case brightness
    case volume
    case keyboardBrightness
    case none
}

/// Which control each finger count drives. Unset finger counts use these defaults:
/// 1→brightness, 2→volume, 3→keyboard brightness — matching the requested AquaTouch layout.
public struct GestureConfig: Equatable {
    public var oneFinger: GestureTarget
    public var twoFinger: GestureTarget
    public var threeFinger: GestureTarget

    public init(
        oneFinger: GestureTarget = .brightness,
        twoFinger: GestureTarget = .volume,
        threeFinger: GestureTarget = .keyboardBrightness
    ) {
        self.oneFinger = oneFinger
        self.twoFinger = twoFinger
        self.threeFinger = threeFinger
    }

    public static let `default` = GestureConfig()

    public func target(forFingers fingers: Int) -> GestureTarget {
        switch fingers {
        case 1: return oneFinger
        case 2: return twoFinger
        case 3: return threeFinger
        default: return .none
        }
    }
}

extension GestureConfig: Decodable {
    private enum CodingKeys: String, CodingKey {
        case oneFinger, twoFinger, threeFinger
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // An unrecognised target degrades to .none rather than failing the whole config.
        func target(_ key: CodingKeys, default fallback: GestureTarget) -> GestureTarget {
            guard let raw = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil else {
                return fallback
            }
            return GestureTarget(rawValue: raw) ?? .none
        }
        self.init(
            oneFinger: target(.oneFinger, default: .brightness),
            twoFinger: target(.twoFinger, default: .volume),
            threeFinger: target(.threeFinger, default: .keyboardBrightness)
        )
    }
}

extension GestureConfig: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(oneFinger.rawValue, forKey: .oneFinger)
        try container.encode(twoFinger.rawValue, forKey: .twoFinger)
        try container.encode(threeFinger.rawValue, forKey: .threeFinger)
    }
}
