// The upload of one photo to the reader (`POST upload {name, data}`, the bytes as base64 in JSON), through W's writer so the reader's own guard, size
// check and answer stay the reader's. It answers `{id, bytes, type}`; the reader checks the bytes and converts a HEIC. A photo for a session of
// another machine adds `machine` and is saved there, under an id only that machine knows. A photo is uploaded once and its id is kept until the
// message is sent (`Photos.swift`). Nothing here logs a name or a byte. Foundation only: macOS and iOS.
import Foundation

public struct UploadedPhoto: Equatable, Sendable {
    public var id: String
    public var bytes: Int?
    public var type: String?
    public init(id: String, bytes: Int? = nil, type: String? = nil) { self.id = id; self.bytes = bytes; self.type = type }
}

/// Why a photo could not be uploaded, in words for the bar. `code` is the reader's own (`image_gone`, `too_big`, ...) or "" when it gave none.
public struct PhotoUploadError: Error, Equatable, Sendable {
    public var code: String
    public var words: String
    public init(code: String = "", words: String) { self.code = code; self.words = words }
}

public protocol PhotoUploading: Sendable {
    /// Saves one photo on this Mac (`machine` nil) or on the machine a far session runs on.
    func upload(name: String, data: Data, machine: String?) async throws -> UploadedPhoto
}

public struct HTTPPhotoUploader: PhotoUploading {
    /// How long an upload waits for the reader: it saves the file and may convert a HEIC.
    public static let timeout: TimeInterval = 60
    /// A far upload crosses the link, which gives up after 120 s (`peers.js`): the app waits longer.
    public static let farTimeout: TimeInterval = 130
    public let writer: ReaderWriter
    public init(writer: ReaderWriter) { self.writer = writer }

    public func upload(name: String, data: Data, machine: String?) async throws -> UploadedPhoto {
        var body: [String: Any] = ["name": name, "data": data.base64EncodedString()]
        if let machine {
            guard ObjectPath.validMachine(machine) else { throw PhotoUploadError(words: "\(name) was not uploaded: no machine is named for this conversation.") }
            body["machine"] = machine
        }
        do {
            let reply = try await writer.post("upload", json: body, maxBytes: PhotoRules.maxUploadBody, timeout: machine == nil ? Self.timeout : Self.farTimeout)
            return try Self.photo(of: reply, name: name)
        } catch let e as ReaderWriteError {
            switch e {
            case .rejected(_, let code, let message): throw PhotoUploadError(code: code, words: message.isEmpty ? "\(name) could not be saved by the reader." : message)
            case .tooLarge: throw PhotoUploadError(code: "too_big", words: "\(name) is too large to upload.")
            default: throw PhotoUploadError(words: e.plain)
            }
        }
    }

    static func photo(of reply: ReaderReply, name: String) throws -> UploadedPhoto {
        let o = reply.json ?? [:]
        guard let id = o["id"] as? String, !id.isEmpty else { throw PhotoUploadError(words: "The reader did not name the saved copy of \(name).") }
        return UploadedPhoto(id: id, bytes: (o["bytes"] as? NSNumber)?.intValue, type: o["type"] as? String)
    }
}

/// An uploader that saves nothing: it answers an id made from the name and records the names it saw and the machine each was for (never the
/// bytes). A fixture launch, the iPhone check and the tests use it.
public actor FixtureUploader: PhotoUploading {
    public private(set) var uploads: [String] = []
    /// The machine of each upload, in the same order (nil: this Mac).
    public private(set) var machines: [String?] = []
    private let answer: @Sendable (String, Int) throws -> UploadedPhoto
    public init(answer: @escaping @Sendable (String, Int) throws -> UploadedPhoto = { name, size in UploadedPhoto(id: "saved-" + name, bytes: size, type: "image/png") }) { self.answer = answer }
    public func upload(name: String, data: Data, machine: String?) async throws -> UploadedPhoto {
        uploads.append(name)
        machines.append(machine)
        return try answer(name, data.count)
    }
}

extension PhotoStore {
    /// Uploads the given photos that are not saved on `machine` yet (nil: this Mac), one at a time (`step(n, of)` says which, and `step(0, of)` that
    /// the last one is up), and answers every id in order. A photo keeps its id once it has one, so a send that failed after the upload does not
    /// upload again, but an id means something only on the machine that saved it. One the reader refuses keeps its words in `error` and stops the
    /// rest, and nothing is sent.
    func uploadAll(_ sid: String, keys: [Int], machine: String?, using uploader: PhotoUploading, step: (Int, Int) -> Void) async throws -> [String] {
        let todo = keys.compactMap { photo(key: $0) }.filter { $0.id == nil || $0.savedOn != machine }
        for (i, photo) in todo.enumerated() {
            step(i + 1, todo.count)
            setError(sid, key: photo.key, "")
            do {
                let saved = try await uploader.upload(name: photo.name, data: photo.data, machine: machine)
                setID(sid, key: photo.key, saved.id, machine: machine)
            } catch let e as PhotoUploadError {
                setError(sid, key: photo.key, e.words)
                throw e
            }
        }
        if !todo.isEmpty { step(0, todo.count) }
        // Every photo the message names must have its id on that machine: a message never goes out without its photos.
        let ids = keys.compactMap { key in photo(key: key).flatMap { $0.savedOn == machine ? $0.id : nil } }
        guard ids.count == keys.count else { throw PhotoUploadError(words: "A photo went missing before the message could be sent. Nothing was sent.") }
        return ids
    }
}
