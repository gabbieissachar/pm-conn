// A markdown file as the page the Editor shows (README "Markdown files in the Editor"). The renderer is markdown-it (the copy vendored for the reader, setup/transcript-reader/prototype/vendor)
// plus Conn's own rules (`Resources/markdown/markdown-view.js`), run in JavaScriptCore so that a unit test runs exactly what the app runs and the page never parses a document itself.
// What comes back is markup built from escaped text and classified addresses (see the header of markdown-view.js for what can and cannot happen to a document's links and images) and the list of
// headings, each with the id its heading carries in the markup, for the contents list.
import Foundation
import JavaScriptCore

public struct MarkdownHeading: Equatable, Hashable, Identifiable, Sendable {
    /// The id the heading has in the markup (GitHub's rule, so a link written for GitHub works).
    public let id: String
    /// 1 to 6.
    public let level: Int
    /// The heading as words: markers gone, code as written.
    public let text: String
    /// Where the heading starts in the file, counted from 0.
    public let line: Int

    public init(id: String, level: Int, text: String, line: Int) { self.id = id; self.level = level; self.text = text; self.line = line }
}

public struct RenderedMarkdown: Equatable, Sendable {
    public var html: String
    public var headings: [MarkdownHeading]
    /// Lines taken by a front matter block at the start (0 when there is none).
    public var frontMatterLines: Int
    /// The file is longer than `MarkdownRenderer.maxRenderBytes`: only its start is drawn.
    public var truncated: Bool
}

public enum MarkdownRenderError: Error, Equatable, CustomStringConvertible {
    case scriptsMissing(String)
    case script(String)

    public var description: String {
        switch self {
        case .scriptsMissing(let s): return "the markdown renderer's files are missing: \(s)"
        case .script(let s): return "the markdown renderer failed: \(s)"
        }
    }
}

public final class MarkdownRenderer: @unchecked Sendable {
    /// A file longer than this is drawn up to its last whole line below it (the rest stays in the Source view). Reading and drawing a whole 5 MB file would make the page wait for nothing a person reads.
    public static let maxRenderBytes = 2 << 20
    /// The name of the folder of the renderer's files, in the app's Resources and in the repository.
    public static let resourceFolder = "markdown"
    public static let markdownItFile = "markdown-it.min.js"
    public static let viewFile = "markdown-view.js"

    private let context: JSContext
    private let render: JSValue
    private let lock = NSLock()
    private var failure: String?

    /// Loads the two scripts from `directory`.
    public convenience init(directory: URL) throws {
        func read(_ name: String) throws -> String {
            let url = directory.appendingPathComponent(name)
            guard let s = try? String(contentsOf: url, encoding: .utf8) else { throw MarkdownRenderError.scriptsMissing(url.path) }
            return s
        }
        try self.init(markdownIt: read(Self.markdownItFile), view: read(Self.viewFile))
    }

    public init(markdownIt: String, view: String) throws {
        guard let ctx = JSContext() else { throw MarkdownRenderError.script("no JavaScript context") }
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        // The UMD wrapper of markdown-it assigns `markdownit` to the global object when there is no module system, which is the case here.
        ctx.evaluateScript(markdownIt)
        if let t = thrown { throw MarkdownRenderError.script("markdown-it did not load: \(t)") }
        ctx.evaluateScript(view)
        if let t = thrown { throw MarkdownRenderError.script("markdown-view.js did not load: \(t)") }
        guard let lib = ctx.objectForKeyedSubscript("connMarkdown"), let fn = lib.objectForKeyedSubscript("render"), fn.isObject else {
            throw MarkdownRenderError.script("markdown-view.js defines no connMarkdown.render")
        }
        context = ctx
        render = fn
        ctx.exceptionHandler = { [weak self] _, e in self?.failure = e?.toString() }
    }

    /// The directory the app (and `swift test`, through `locate`) finds the renderer's files in: the bundle's Resources first.
    public static func locate(bundle: Bundle = .main) -> URL? {
        guard let dir = bundle.resourceURL?.appendingPathComponent(resourceFolder, isDirectory: true),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent(viewFile).path) else { return nil }
        return dir
    }

    /// `text` as a page. `token` names the document's address space for its images (`conn-doc://<token>/...`). Safe to call from any thread; calls take turns.
    public func render(_ text: String, token: String) throws -> RenderedMarkdown {
        var source = text
        var truncated = false
        if source.utf8.count > Self.maxRenderBytes {
            truncated = true
            source = Self.prefix(source, bytes: Self.maxRenderBytes)
        }
        lock.lock(); defer { lock.unlock() }
        failure = nil
        let options: [String: Any] = ["token": token]
        let result = render.call(withArguments: [source, options])
        if let f = failure { throw MarkdownRenderError.script(f) }
        guard let json = result?.toString(), let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html = obj["html"] as? String else { throw MarkdownRenderError.script("the renderer returned no page") }
        let headings = (obj["headings"] as? [[String: Any]] ?? []).compactMap { h -> MarkdownHeading? in
            guard let id = h["id"] as? String, let level = h["level"] as? Int, let text = h["text"] as? String else { return nil }
            return MarkdownHeading(id: id, level: level, text: text, line: h["line"] as? Int ?? 0)
        }
        return RenderedMarkdown(html: html, headings: headings, frontMatterLines: obj["frontLines"] as? Int ?? 0, truncated: truncated)
    }

    /// The longest start of `s` within `bytes`, cut at a line end (or, for one huge line, at a character boundary).
    static func prefix(_ s: String, bytes: Int) -> String {
        let cut = String(decoding: Array(s.utf8.prefix(bytes)), as: UTF8.self)
        // A character cut in half at the end decodes to a replacement character; drop it.
        var out = cut.hasSuffix("\u{FFFD}") ? String(cut.dropLast()) : cut
        if let nl = out.lastIndex(of: "\n") { out = String(out[..<nl]) }
        return out
    }
}
