import Foundation

public struct ConfigLoader {
    public let directory: URL

    public init(directory: URL = ConfigLoader.defaultDirectory) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("mytouchbar", isDirectory: true)
    }

    public var fileURL: URL {
        directory.appendingPathComponent("items.json")
    }

    /// Writes `contents` to items.json only if no config exists yet. Never overwrites user edits.
    public func seedIfMissing(_ contents: Data) throws {
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try contents.write(to: fileURL)
    }

    public func load() -> Result<[Item], ConfigError> {
        loadBarConfig().map(\.items)
    }

    public func loadBarConfig() -> Result<BarConfig, ConfigError> {
        guard let data = try? Data(contentsOf: fileURL) else {
            return .failure(.malformed("could not read \(fileURL.path)"))
        }
        do {
            return .success(try parseBarConfig(data))
        } catch let error as ConfigError {
            return .failure(error)
        } catch {
            return .failure(.malformed(String(describing: error)))
        }
    }
}

/// The bar we show when the user's config cannot be loaded: an escape key so the machine
/// stays usable, and a button that opens the offending file.
public func fallbackItems(configPath: String) -> [Item] {
    [
        Item(type: .escape, align: .left),
        Item(
            type: .button(title: "⚠️ config error — tap to open"),
            align: .center,
            tap: .openUrl(URL(fileURLWithPath: configPath).absoluteString)
        ),
    ]
}
