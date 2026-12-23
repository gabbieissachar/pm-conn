// Where the Documents view (parity slice Q10) gets file contents, folders and pinned folders: the reader's server, over the connection the reads and
// writes share. These requests only read (the server lists them with its read-only posts, so they work with writes off); changing a pinned folder is a
// write and goes through the `ReaderWriter`. A source that does not conform (the folder of files a check reads) has no Documents view. Foundation only: macOS and iOS.
import Foundation

public protocol ReaderDocumentSource: Sendable {
    /// The reader's reply to a request that only reads, whatever it says: a refusal is in the body. A request that writes is refused here.
    func read(_ request: DocumentRequest) async throws -> Data
    /// The bytes of a file at an address the reader gave.
    func served(_ address: FileAddress) async throws -> Data
}

public extension ReaderDocumentSource {
    /// A markdown file as it is on disk now.
    func markdown(id: String) async throws -> FileContents { try DocumentReplies.contents(try await read(.markdown(id: id)), markdown: true) }

    /// A code or text file chosen in a folder, judged again now; or the note saying why it is not shown.
    func sourceText(id: String) async throws -> FileContents { try DocumentReplies.contents(try await read(.sourceText(id: id)), markdown: false) }

    /// A picture: its address and its bytes.
    func picture(id: String) async throws -> (address: FileAddress, bytes: Data) {
        let address = try DocumentReplies.address(try await read(.picture(id: id)))
        return (address, try await served(address))
    }

    /// The record of a file chosen in a folder; the reader then knows its id.
    func openFile(path: String, machine: String? = nil) async throws -> DocumentRef {
        try DocumentReplies.openedFile(try await read(.openFile(path: path, machine: machine)))
    }

    func list(path: String, machine: String? = nil) async throws -> FolderListing { try DocumentReplies.listing(try await read(.list(path: path, machine: machine))) }

    func find(path: String, query: String, machine: String? = nil) async throws -> FolderSearch {
        try DocumentReplies.search(try await read(.find(path: path, query: query, machine: machine)))
    }

    func pins() async throws -> FolderPins { try DocumentReplies.pins(try await read(.pins)) }
}

extension HTTPReaderSource: ReaderDocumentSource {
    /// A POST with the token and the server's own `Origin` (a GET for the pinned folders). Loopback only; sent once more only when the guard
    /// refused the token and a new one could be read.
    public func read(_ request: DocumentRequest) async throws -> Data {
        guard !request.writes else { throw ReaderSourceError.badPath(request.route) }
        guard connection.isLoopback, connection.base.scheme?.lowercased() == "http", connection.base.port != nil, let origin = connection.origin else {
            throw ReaderSourceError.notLoopback
        }
        let url = try connection.absolute(ReaderRoutePath.prefix + request.route)
        let body = try request.body.map { try ReaderWriteRules.encode($0, route: request.route, maxBytes: 4096) }
        do {
            return try await connection.exchange(isGuardRefusal: ReaderWriteRules.isGuardRefusal) { token in
                var req = ReaderConnection.authorised(url, method: body == nil ? "GET" : "POST", token: token)
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                // The pinned folders of linked machines go only to a caller that reads their `machine`. This list does, and a folder of another
                // machine is browsed on that machine, never opened from this Mac's disk. No other request asks for another machine's files.
                if case .pins = request { req.setValue("1", forHTTPHeaderField: "x-transcript-reader-machines") }
                if let body {
                    req.setValue(origin, forHTTPHeaderField: "Origin")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = body
                }
                req.timeoutInterval = 30
                return req
            }.data
        } catch let failure as ReaderConnection.RequestFailure { throw failure.underlying }
    }

    public func served(_ address: FileAddress) async throws -> Data {
        guard FileAddress.valid(address.path), let origin = connection.origin, let url = URL(string: origin + address.path) else {
            throw ReaderSourceError.badPath(address.path)
        }
        return try await connection.get(url)
    }
}
