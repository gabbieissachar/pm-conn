// Photos in a message (a port of `attach.js`, the reader page's `attach`): what may be picked, the photos waiting to go for each conversation, the
// one sentence for the files a pick left out, and the upload of the photos that have no id yet. A photo is picked (the picker, a paste or a drop),
// shown as a thumbnail with a remove button, and uploaded to the reader only when the Undo window ends; the send then names the saved files and
// the reader adds their paths to the text. The bytes are held in memory only: never written to disk, never logged. Foundation only: macOS and iOS.
import Foundation

/// A file as a pick, a paste or a drop hands it over. `data` is nil when the bytes were not read (a file too big to be worth reading, or one that
/// could not be read); the rules then refuse it from its size.
public struct PickedFile: Sendable {
    public var name: String
    public var size: Int
    /// The type the system gave it (`image/png`), or "" when it gave none (a HEIC often has none).
    public var type: String
    public var data: Data?
    public init(name: String, size: Int, type: String = "", data: Data? = nil) { self.name = name; self.size = size; self.type = type; self.data = data }
    public init(name: String, type: String = "", data: Data) { self.init(name: name, size: data.count, type: type, data: data) }
}

/// A photo waiting to go. `id` is what the reader called the file once it was uploaded, `savedOn` the machine that saved it (nil: this Mac),
/// `error` the reader's words when it refused it.
public struct Photo: Equatable, Sendable {
    public var key: Int
    public var name: String
    public var size: Int
    public var data: Data
    public var id: String?
    public var savedOn: String? = nil
    public var error: String
    public var pending: Bool { id == nil }
}

public struct PhotoRefusal: Equatable, Sendable {
    public var name: String
    public var why: String
}

public enum PhotoRules {
    // The reader decides what it takes; these are the same numbers, so the app can say no before uploading.
    public static let maxPhotos = 6
    public static let maxPhotoBytes = 12 * 1024 * 1024
    public static let maxPhotosBytes = 30 * 1024 * 1024
    /// What the app holds for photos waiting in all conversations together (the page held them per tab and nothing capped the tabs).
    public static let maxHeldBytes = 90 * 1024 * 1024
    /// The reader's body cap for the upload route: the photo as base64 in JSON, with room for the name (`api.js` `MAX_UPLOAD_BODY_BYTES`).
    public static let maxUploadBody = Int((Double(maxPhotoBytes) * 4 / 3).rounded(.up)) + 4096

    /// The size in MB as a person reads it: one decimal below 10 MB, none from there.
    public static func mb(_ bytes: Int) -> String { String(format: bytes < 10_485_760 ? "%.1f MB" : "%.0f MB", Double(bytes) / 1_048_576) }

    /// A file's size as a person reads it: bytes, KB or MB (the limits above are always in MB).
    public static func size(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1_048_576 { return "\(Int((Double(bytes) / 1024).rounded())) KB" }
        return mb(bytes)
    }

    public static func photos(_ n: Int) -> String { "\(n) \(n == 1 ? "photo" : "photos")" }

    private static let typePattern = try! NSRegularExpression(pattern: #"^image/(?:png|jpe?g|gif|webp|heic|heif)$"#, options: .caseInsensitive)
    private static let namePattern = try! NSRegularExpression(pattern: #"\.(?:png|jpe?g|gif|webp|heic|heif)$"#, options: .caseInsensitive)
    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    /// By its type, or by its name when the system gives it none. The reader checks the bytes.
    public static func looksLikePhoto(name: String, type: String) -> Bool { matches(typePattern, type) || (type.isEmpty && matches(namePattern, name)) }

    /// What a tile with no picture says: the file's extension in capitals, or `PHOTO`.
    public static func kind(of name: String) -> String {
        guard let r = name.range(of: #"\.([A-Za-z0-9]{2,5})$"#, options: .regularExpression) else { return "PHOTO" }
        return String(name[r].dropFirst()).uppercased()
    }

    /// One sentence for the files a pick left out (`a.pdf is not a PNG, JPEG, GIF, WebP or HEIC photo.`), the first two named.
    public static func refusal(_ refused: [PhotoRefusal]) -> String {
        if refused.isEmpty { return "" }
        let first = refused.prefix(2).map { "\($0.name) \($0.why)" }.joined(separator: "; ")
        return first + (refused.count > 2 ? "; and \(refused.count - 2) more were left out" : "") + "."
    }
}

/// The photos waiting to go, for each conversation (memory only).
@MainActor public final class PhotoStore {
    private var lists: [String: [Photo]] = [:] { didSet { for w in watchers where w.owner != nil { w.changed() } } }
    private var seq = 0
    private struct Watcher { weak var owner: AnyObject?; let changed: @MainActor () -> Void }
    private var watchers: [Watcher] = []
    public init() {}

    /// Calls `changed` after every change to a list, for as long as `owner` lives: the bars that share this store draw the same photos.
    public func watch(_ owner: AnyObject, _ changed: @escaping @MainActor () -> Void) {
        watchers.removeAll { $0.owner == nil || $0.owner === owner }
        watchers.append(Watcher(owner: owner, changed: changed))
    }

    public func list(_ sid: String) -> [Photo] { lists[sid] ?? [] }
    public func bytes(_ sid: String) -> Int { list(sid).reduce(0) { $0 + $1.size } }
    private func keep(_ sid: String, _ items: [Photo]) { if items.isEmpty { lists[sid] = nil } else { lists[sid] = items } }

    /// Takes what fits, in order, and says why for each file that does not.
    @discardableResult public func add(_ sid: String, _ files: [PickedFile]) -> (added: Int, refused: [PhotoRefusal]) {
        let before = list(sid)
        var items = before, refused: [PhotoRefusal] = []
        var held = bytes(sid)
        var everywhere = lists.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.size } }
        for file in files {
            let name = file.name.isEmpty ? "photo" : file.name
            if !PhotoRules.looksLikePhoto(name: file.name, type: file.type) { refused.append(PhotoRefusal(name: name, why: "is not a PNG, JPEG, GIF, WebP or HEIC photo")) }
            else if file.size == 0 { refused.append(PhotoRefusal(name: name, why: "is empty")) }
            else if file.size > PhotoRules.maxPhotoBytes { refused.append(PhotoRefusal(name: name, why: "is \(PhotoRules.mb(file.size)), and a photo can be at most \(PhotoRules.mb(PhotoRules.maxPhotoBytes))")) }
            else if items.count >= PhotoRules.maxPhotos { refused.append(PhotoRefusal(name: name, why: "does not fit: a message carries at most \(PhotoRules.maxPhotos) photos")) }
            else if held + file.size > PhotoRules.maxPhotosBytes { refused.append(PhotoRefusal(name: name, why: "does not fit: a message carries at most \(PhotoRules.mb(PhotoRules.maxPhotosBytes)) of photos")) }
            else if everywhere + file.size > PhotoRules.maxHeldBytes { refused.append(PhotoRefusal(name: name, why: "does not fit: the app holds at most \(PhotoRules.mb(PhotoRules.maxHeldBytes)) of waiting photos in all conversations. Send or remove some first")) }
            else if let data = file.data { held += file.size; everywhere += file.size; seq += 1; items.append(Photo(key: seq, name: name, size: file.size, data: data, id: nil, error: "")) }
            else { refused.append(PhotoRefusal(name: name, why: "could not be read")) }
        }
        keep(sid, items)
        return (items.count - before.count, refused)
    }

    public func remove(_ sid: String, key: Int) { keep(sid, list(sid).filter { $0.key != key }) }

    /// What a send carried is gone once it went; a photo added while it ran stays.
    public func drop(_ sid: String, keys: [Int]) { keep(sid, list(sid).filter { !keys.contains($0.key) }) }

    /// After a `/clear` the conversation goes on under the pane's newest session, and its photos with it.
    public func move(from: String, to: String) {
        guard from != to, !list(from).isEmpty else { return }
        keep(to, list(from) + list(to))
        lists[from] = nil
    }

    /// How many photos wait in any box.
    public var waiting: Int { lists.values.reduce(0) { $0 + $1.count } }

    public func setID(_ sid: String, key: Int, _ id: String?, machine: String?) { update(sid, key) { $0.id = id; $0.savedOn = id == nil ? nil : machine } }
    public func setError(_ sid: String, key: Int, _ words: String) { update(sid, key) { $0.error = words } }
    /// A saved photo the reader says has gone from its folder: every id is forgotten, so the next try uploads them again.
    public func forgetIDs(_ sid: String, keys: [Int]) { for k in keys { update(sid, k) { $0.id = nil; $0.savedOn = nil } } }
    /// A photo is found by its key wherever its conversation's list is now: a `/clear` during an upload moves the list to a newer id, and the upload's
    /// answer must still reach the photo it was for.
    private func update(_ sid: String, _ key: Int, _ change: (inout Photo) -> Void) {
        for id in [sid] + lists.keys.filter({ $0 != sid }) {
            guard var items = lists[id], let i = items.firstIndex(where: { $0.key == key }) else { continue }
            change(&items[i]); lists[id] = items
            return
        }
    }

    /// The photo with this key, wherever it is kept.
    public func photo(key: Int) -> Photo? { lists.values.lazy.compactMap { $0.first { $0.key == key } }.first }
}
