// The bar's photos (slice D2, ROADMAP N137): a button, a paste and a drop attach images (at most 6, 12 MB each, 30 MB in all, the types the page lists);
// each shows as a thumbnail with a remove button. They are uploaded only when the Undo window ends, one at a time (`PhotoStore.uploadAll`): a photo
// the reader refuses names itself and stops the send, and the text goes back in the box with every photo still there. A photo keeps its id once it is
// uploaded, so a retry does not upload it again, unless the reader says a saved photo has gone. The bytes stay in memory: never written to disk, never
// logged. A message with photos may have no words; a command cannot carry photos. The photos are part of the conversation's box: the bars that share a
// hold share one store, so each shows them and none sends the words without them (slice D2b-limits).
import SwiftUI
import Combine
import ImageIO
import UniformTypeIdentifiers

@MainActor public final class PhotosExtension: ObservableObject, BarExtension {
    public private(set) var store = PhotoStore()
    /// Counts what the views redraw for.
    @Published public private(set) var version = 0
    /// The file picker is open.
    @Published public var importing = false

    private weak var bar: MessageBarModel?
    private var carried: [String: [Int]] = [:]
    /// The photos the held message had when Send was pressed, until its Undo window ends.
    private var composedFrom: [String: [Int]] = [:]
    private var lastConversation: String?
    private var thumbs: [Int: CGImage] = [:]
    /// The photos whose picture has been asked for, so a change in the store does not decode one twice.
    private var asked: Set<Int> = []

    public init() {}

    public func attach(to bar: MessageBarModel) {
        self.bar = bar
        store = bar.hold.photos
        store.watch(self) { [weak self] in self?.photosChanged() }
        redrawSub = objectWillChange.sink { [weak bar] _ in bar?.redraw() }
    }
    private var redrawSub: AnyCancellable?

    /// The store changed, here or in another bar on a conversation.
    private func photosChanged() {
        version += 1
        makeThumbnails(photos)
    }

    /// The photos of the conversation on screen.
    public var photos: [Photo] { bar?.home.map { store.list($0) } ?? [] }

    /// Photos can be added now: the bar can send (writes on) and nothing is held or on its way.
    public var canAdd: Bool { bar.map { $0.uploader != nil && $0.sender != nil && $0.boxEnabled && !$0.flight && !$0.sendingHere && $0.entry != nil && machineReason($0) == nil } ?? false }   // a sender too: with writes off the box takes a draft (slice Q1) but no photo can be added

    /// What the button's help says when it is off.
    public var offReason: String? {
        guard let bar else { return nil }
        if !writesOff(bar), bar.heldHere || bar.flight || bar.sendingHere { return "A message is on its way. Add photos once it has gone." }
        return refusal(bar)
    }

    private func writesOff(_ bar: MessageBarModel) -> Bool { bar.sender == nil || bar.uploader == nil }

    /// Why no photo can be taken at all, message on its way or not.
    private func refusal(_ bar: MessageBarModel) -> String? { writesOff(bar) ? WritesWords.controlOff : machineReason(bar) }

    /// Why the conversation's machine takes no photo, or nil.
    private func machineReason(_ bar: MessageBarModel) -> String? { bar.farMachine.flatMap { FarRules.uploadReason($0, in: bar.machines) } }

    // MARK: Adding and removing

    /// Adds files to a conversation (the one on screen unless a pick or drop that started elsewhere names its own: photos stay with the conversation
    /// they were picked for). Files that name theirs were picked before now, so a message on its way does not refuse them: they wait for the next one.
    @discardableResult public func add(_ files: [PickedFile], to conversation: String? = nil) -> Bool {
        guard let bar, let picked = conversation ?? bar.home, let c = bar.hold.home(of: [picked]), !files.isEmpty else { return false }
        if let why = conversation == nil ? offReason : refusal(bar) { bar.notify(why, isError: true); return false }
        let r = store.add(c, files)
        let sentence = [r.added > 0 ? "Added \(PhotoRules.photos(r.added))." : "", PhotoRules.refusal(r.refused)].filter { !$0.isEmpty }.joined(separator: " ")
        bar.notify(sentence + (c != bar.home && r.added > 0 ? " They wait in the conversation you picked them for." : ""), isError: !r.refused.isEmpty)
        makeThumbnails(store.list(c))
        version += 1
        return r.added > 0
    }

    public func remove(key: Int) {
        guard let bar, let c = bar.home, !bar.isHeld, !bar.flight, !bar.sendingHere else { return }
        store.remove(c, key: key)
        thumbs[key] = nil
        bar.putOutcomeAway()
        version += 1
    }

    /// Reads the files a picker or a drop named (off the main thread, never more than the limits allow) and adds them.
    public func add(urls: [URL]) { pick { urls } }

    /// The conversation is the one on screen now, however long its files take to find and read.
    private func pick(_ urls: @escaping @MainActor () async -> [URL]) {
        if let why = offReason { bar?.notify(why, isError: true); return }
        let picked = bar?.home
        Task { [weak self] in
            let files = await PhotoFiles.load(await urls())
            self?.add(files, to: picked)
        }
    }

    /// The picture a tile draws, once it is made (it is made off the main thread when the photo is added), or nil: the tile then names its kind.
    public func thumbnail(for photo: Photo) -> CGImage? { thumbs[photo.key] }

    private struct Made: @unchecked Sendable { let key: Int; let image: CGImage? }

    private func makeThumbnails(_ added: [Photo]) {
        for p in added where asked.insert(p.key).inserted {
            let key = p.key, data = p.data
            Task { [weak self] in
                let made = await Task.detached(priority: .utility) { Made(key: key, image: PhotoThumb.make(data, maxPixel: 120)) }.value
                guard let self, let image = made.image, self.store.photo(key: made.key) != nil else { return }
                self.thumbs[made.key] = image
                self.version += 1
            }
        }
    }

    // MARK: BarExtension

    public func transform(_ message: OutgoingMessage, in bar: MessageBarModel) -> OutgoingMessage {
        var out = message
        out.photoCount = photos.count
        out.photoNames = photos.map { KeptSends.PhotoName(name: $0.name, size: $0.size) }
        return out
    }

    public func carriesContent(in bar: MessageBarModel) -> Bool { !photos.isEmpty }

    public func blockReason(in bar: MessageBarModel) -> String? {
        if photos.isEmpty { return nil }
        return SendRules.isCommand(bar.typed) ? "A command goes on its own: remove the photos first." : machineReason(bar)
    }

    public func conversationChanged(to entry: LiveIndex.Entry?, in bar: MessageBarModel) {
        guard let entry else { version += 1; return }
        guard let home = bar.home else { return }
        var moved = false
        for id in bar.hold.family(of: bar.idsHere) where id != home && !store.list(id).isEmpty { store.move(from: id, to: home); moved = true }
        for id in entry.ids where id != entry.id {
            if let k = carried.removeValue(forKey: id) { carried[entry.id] = k + (carried[entry.id] ?? []); moved = true }
            if let k = composedFrom.removeValue(forKey: id) { composedFrom[entry.id] = k }
        }
        if lastConversation != entry.id || moved { version += 1 }
        lastConversation = entry.id
        makeThumbnails(store.list(home))  // photos added while the bar was elsewhere, or by another bar
    }

    public func messageHeld(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) {
        composedFrom[conversation] = store.list(bar.home(for: conversation)).map(\.key)
    }

    public func sendStarted(conversation: String, in bar: MessageBarModel) {
        carried[conversation] = composedFrom.removeValue(forKey: conversation) ?? []
        version += 1
    }

    public func prepare(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) async throws -> OutgoingMessage {
        let keys = carried[conversation] ?? []
        guard !keys.isEmpty else { return message }
        guard let uploader = bar.uploader else { throw BarSendStop("\(WritesWords.controlOff) Nothing was sent.") }
        var out = message
        let home = bar.home(for: conversation)
        // An earlier try of this message saved its photos on that machine: the same files go under the ids it saved them as, so the machine knows the message.
        if let machine = message.machine, message.keptImages.count == keys.count {
            for (key, id) in zip(keys, message.keptImages) where store.photo(key: key).map({ $0.id == nil || $0.savedOn != machine }) == true { store.setID(home, key: key, id, machine: machine) }
        }
        do {
            out.images = try await store.uploadAll(home, keys: keys, machine: message.machine, using: uploader, step: { [weak bar] n, of in
                bar?.flightNote = n == 0 ? nil : "Uploading \(of > 1 ? "photo \(n) of \(of)" : "the photo")\u{2026}"
            })
        } catch let e as PhotoUploadError {
            version += 1
            throw BarSendStop(e.words)
        } catch {
            throw BarSendStop("A photo could not be uploaded. Nothing was sent.")
        }
        bar.flightNote = nil
        return out
    }

    /// A photo added since the message started: the message's own are still in the store until `sendFinished`.
    public func holdsMore(than sent: OutgoingMessage, conversation: String, in bar: MessageBarModel) -> Bool {
        let own = Set(carried[conversation] ?? [])
        return store.list(bar.home(for: conversation)).contains { !own.contains($0.key) }
    }

    public func sendFinished(_ outcome: SendOutcome, putBack: Bool, conversation: String, in bar: MessageBarModel) {
        defer { version += 1 }
        let keys = carried.removeValue(forKey: conversation) ?? []
        guard !keys.isEmpty else { return }
        if putBack {
            // The text goes back with every photo still there. A saved photo the reader says is gone is uploaded again on the next try.
            if case .refused(let code, _) = outcome, code == "image_gone" { store.forgetIDs(bar.home(for: conversation), keys: keys) }
        } else {
            for k in keys { thumbs[k] = nil }
            store.drop(bar.home(for: conversation), keys: keys)
        }
    }

    public func paste(images: [PickedFile], in bar: MessageBarModel) -> Bool { add(images) || !images.isEmpty }

    public func drop(_ providers: [NSItemProvider], in bar: MessageBarModel) -> Bool {
        let fileType = UTType.fileURL.identifier
        let usable = providers.filter { $0.hasItemConformingToTypeIdentifier(fileType) }
        guard !usable.isEmpty else { return false }
        pick {
            var urls: [URL] = []
            for p in usable {
                if let url = await PhotoFiles.url(from: p) { urls.append(url) }
            }
            return urls
        }
        return true
    }

    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? {
        switch slot {
        case .leading: return AnyView(PhotoButton(photos: self, bar: bar))
        case .aboveBox: return photos.isEmpty ? nil : AnyView(PhotoStrip(photos: self, bar: bar))
        default: return nil
        }
    }
}

/// Reading what a picker or a drop names: the type from the file's extension, and the bytes only for a file the limits allow.
enum PhotoFiles {
    static func load(_ urls: [URL]) async -> [PickedFile] {
        await Task.detached(priority: .userInitiated) {
            urls.map { url in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let name = url.lastPathComponent
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ""
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                // A file over the limit is refused from its size alone: it is never read into memory.
                guard size > 0, size <= PhotoRules.maxPhotoBytes else { return PickedFile(name: name, size: size, type: type, data: nil) }
                return PickedFile(name: name, size: size, type: type, data: try? Data(contentsOf: url))
            }
        }.value
    }

    /// The file URL a dropped item carries.
    static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { cont in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in cont.resume(returning: url) }
        }
    }
}

enum PhotoThumb {
    /// A picture of at most `maxPixel` on its longest side, made from the bytes the person picked; nil for a format the system cannot decode (a HEIC with
    /// no decoder): the tile then names its kind.
    static func make(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCache: false]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
