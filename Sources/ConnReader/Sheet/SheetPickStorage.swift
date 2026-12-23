// Where the answer sheet keeps its picks between launches: the app's preferences, in a namespace of their own (`conn.reader.sheet:`), so a sheet's picks and the message
// bar's drafts (`conn.reader.draft:`) each have their own 50 entries and their own 7 days (`DraftStore` prunes only what its storage lists). `DraftStore` writes its keys with
// its own prefix; this storage swaps that prefix for its own on the way in and out. Foundation only: macOS and iOS.
import Foundation

public final class SheetPickStorage: DraftStorage {
    static let prefix = "conn.reader.sheet:"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func real(_ key: String) -> String { key.hasPrefix(DraftStore.prefix) ? Self.prefix + key.dropFirst(DraftStore.prefix.count) : key }

    public func get(_ key: String) -> Data? { defaults.data(forKey: real(key)) }
    public func set(_ key: String, _ value: Data) throws { defaults.set(value, forKey: real(key)) }
    public func remove(_ key: String) { defaults.removeObject(forKey: real(key)) }
    public func keys() -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.prefix) }.map { DraftStore.prefix + $0.dropFirst(Self.prefix.count) }
    }
}
