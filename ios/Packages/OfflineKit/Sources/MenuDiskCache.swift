import Foundation
import CoreKit

/// On-disk cache of the active menu catalog, so the order builder works
/// when the restaurant Wi-Fi drops. File-backed JSON in an injectable
/// directory (tests use temp dirs; no database, no network).
public struct MenuDiskCache: Sendable {
    private let directory: URL
    private let fileURL: URL

    public init(directory: URL) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("menu-cache.json")
    }

    public func load() throws -> [MenuItemDTO]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([MenuItemDTO].self, from: data)
    }

    public func save(_ items: [MenuItemDTO]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        try data.write(to: fileURL, options: .atomic)
    }

    public func clear() throws {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
