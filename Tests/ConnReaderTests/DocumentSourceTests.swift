import Testing
import Foundation
@testable import ConnReader

/// Slice Q10's requests against the stand-in reader: what each one sends, and how it takes the answers.
@Suite("Native reader: the file routes") struct DocumentSourceTests {
    func makeServer() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-documents-\(UUID().uuidString)"))
    }

    @Test func aReadCarriesTheTokenTheOriginAndItsBody() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("md-open", status: 200, body: ##"{"status":"ok","text":"# Plan","name":"plan.md","size":6,"mtime":1}"##)
        let contents = try await HTTPReaderSource(base: server.base).markdown(id: "0123456789")
        #expect(contents.text == "# Plan")
        let post = try #require(server.posts.first)
        #expect(post.path == "/api/transcript-reader/md-open" && post.tokenOK && post.originOK && post.contentType == "application/json")
        #expect(post.machines == nil, "no file of another machine is asked for")
        #expect(server.postBodies.first.map { String(decoding: $0, as: UTF8.self) } == #"{"id":"0123456789"}"#)
    }

    @Test func aRefusalKeepsTheReadersWordsAndIsNotSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("dir-list", status: 403, body: #"{"status":"error","code":"outside","message":"That folder is outside your home folder."}"#)
        await #expect(throws: DocumentRefusal(code: "outside", message: "That folder is outside your home folder.")) {
            _ = try await HTTPReaderSource(base: server.base).list(path: "/")
        }
        #expect(server.posts.count == 1)
    }

    @Test func aRestartedReaderIsAskedForItsNewTokenOnce() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("dir-find", status: 200, body: #"{"status":"ok","path":"/h","q":"plan","results":[],"truncated":false,"partial":false}"#)
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.find(path: "/h", query: "plan")
        server.restart()
        let again = try await source.find(path: "/h", query: "plan")
        #expect(again.query == "plan")
        #expect(server.posts.map(\.status) == [200, 403, 200])
    }

    @Test func thePinnedFoldersAreAGetAndAChangeIsNotTheSourcesToSend() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes = ["/api/transcript-reader/folder-pins": Data(#"{"status":"ok","rev":1,"pins":[{"path":"/h/a","name":"a","shown":"~/a","state":"ok"}]}"#.utf8)]
        let source = HTTPReaderSource(base: server.base)
        let pins = try await source.pins()
        #expect(pins.rev == 1 && pins.pins.map(\.name) == ["a"])
        #expect(server.seen.last(where: { $0.path.hasSuffix("folder-pins") })?.machines == "1", "linked machines' pinned folders are asked for")
        await #expect(throws: (any Error).self) { _ = try await source.read(.changePin(add: true, path: "/h/a", machine: nil)) }
        #expect(server.posts.isEmpty)
    }

    @Test func aPictureIsReadFromTheAddressTheReaderGave() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let path = "/api/transcript-reader/html/AbCdEfGhIjKlMnOpQrStUv/my%20shot.png"
        server.answerPost("image-open", status: 200, body: #"{"status":"ok","url":"\#(path)","name":"my shot.png","size":3,"mtime":1}"#)
        server.routes = [path: Data([1, 2, 3])]
        let picture = try await HTTPReaderSource(base: server.base).picture(id: "0123456789")
        #expect(picture.address.name == "my shot.png" && picture.bytes == Data([1, 2, 3]))
    }

    @Test func nothingIsSentOffThisMac() async {
        let source = HTTPReaderSource(base: URL(string: "http://example.invalid:8768/setup/transcript-reader/out/live/")!)
        await #expect(throws: ReaderSourceError.notLoopback) { _ = try await source.read(.list(path: "/h", machine: nil)) }
    }
}
