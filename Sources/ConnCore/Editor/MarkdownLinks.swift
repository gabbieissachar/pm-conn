// The small pure rules around the Editor's rendered markdown view (README "Markdown files in the Editor"): which file a link or an image names, what Conn serves to the page for an image,
// how wide the window must be for the contents list to sit beside the page, and how a line of the file and a place in the page correspond. The page is a web view with no file or network access of its own;
// everything it shows from disk or the web goes through these checks first.
import Foundation

public enum MarkdownLinks {
    /// The file a link or an image names: `path` as the document wrote it (already percent-decoded), a relative one taken from the document's folder, `..` and `.` resolved.
    /// nil: the document has no folder yet (an unsaved file) and the path is relative, or the path holds a control character.
    public static func resolve(path: String, documentDirectory: URL?) -> URL? {
        guard !path.isEmpty, !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        if path.hasPrefix("~/") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }
        guard let base = documentDirectory else { return nil }
        return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
    }

    /// The image types Conn serves to the page, by extension. Anything else is refused whatever the file holds: a document can ask the page for a path, and this is what keeps that to pictures.
    public static let imageTypes: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml",
        "bmp": "image/bmp", "ico": "image/x-icon", "heic": "image/heic", "heif": "image/heif", "tif": "image/tiff", "tiff": "image/tiff", "avif": "image/avif",
    ]
    /// The biggest local image served (bytes).
    public static let maxImageBytes = 25 << 20
    /// The biggest remote image taken after a click (bytes).
    public static let maxRemoteImageBytes = 15 << 20

    public enum ImageVerdict: Equatable, Sendable {
        case serve(URL, mimeType: String)
        case refused(String)
    }

    /// Whether the local image `path` of a document may be served, and from where. A link is followed first, and every check (the picture type, that it is a regular file, its size) is made on the file
    /// it leads to, which is also what is served: a link named like a picture that leads to a text file, or to a file over the size limit, is refused. `lookup` and `size` stand in for `stat`
    /// in tests.
    public static func localImage(path: String, documentDirectory: URL?, lookup: (String) -> ReaderFileRef.Kind = ReaderFileRef.kindAt,
                                  size: (String) -> Int = MarkdownLinks.fileSize) -> ImageVerdict {
        guard let named = resolve(path: path, documentDirectory: documentDirectory) else { return .refused("not a path Conn can resolve") }
        let real = named.resolvingSymlinksInPath()
        guard imageTypes[named.pathExtension.lowercased()] != nil, let mime = imageTypes[real.pathExtension.lowercased()] else { return .refused("not a picture type Conn shows") }
        guard lookup(real.path) == .regularFile else { return .refused("not a file") }
        guard size(real.path) <= maxImageBytes else { return .refused("too big") }
        return .serve(real, mimeType: mime)
    }

    /// The bytes of a picture Conn serves, read no further than the limit: a file that grew after the check is refused, never read whole.
    public static func readImage(_ url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: maxImageBytes + 1), data.count <= maxImageBytes else { return nil }
        return data
    }

    public static func fileSize(_ path: String) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
    }

    /// An address of the page's own scheme, `conn-doc://<token>/file?p=<path>` (a local image) or `/remote?u=<address>` (a remote one the person asked for), taken apart.
    public enum DocAddress: Equatable, Sendable {
        case file(token: String, path: String)
        case remote(token: String, address: String)
    }

    public static let scheme = "conn-doc"

    public static func parse(_ url: URL) -> DocAddress? {
        guard url.scheme == scheme, let token = url.host, !token.isEmpty, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
        switch c.path {
        case "/file": return value("p").map { .file(token: token, path: $0) }
        case "/remote": return value("u").map { .remote(token: token, address: $0) }
        default: return nil
        }
    }

    /// A remote image address Conn will fetch after a click: http or https with a host, and nothing in front of the host that a person would not notice (no user name).
    public static func remoteImageURL(_ address: String) -> URL? {
        guard let u = URL(string: address), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host, !host.isEmpty, u.user == nil, u.password == nil else { return nil }
        return u
    }

    /// The address of a web link as Conn opens it in the browser: http or https with a host, or a mail address.
    public static func externalURL(_ address: String, kind: String) -> URL? {
        switch kind {
        case "web": return remoteImageURL(address)
        case "mail":
            guard let u = URL(string: address), u.scheme?.lowercased() == "mailto" else { return nil }
            return u
        default: return nil
        }
    }
}

/// How the Editor draws a markdown file: the rendered page beside a contents list, the page alone with the list in a popover, or the Source text. The width is the editor column's own.
public enum MarkdownLayout {
    /// The contents list is beside the page at or above this width of the editor column; below it the list opens in a popover instead.
    public static let sideBySideMinWidth = 660.0
    public static let contentsMinWidth = 200.0
    public static let contentsMaxWidth = 300.0

    public enum Placement: Equatable, Sendable {
        case side(width: Double)
        case popover
    }

    /// Where the contents list goes in an editor column `columnWidth` points wide. A quarter of the column, between 200 and 300 points, so the page keeps at least 440 points at the switch.
    public static func contents(columnWidth: Double) -> Placement {
        guard columnWidth >= sideBySideMinWidth else { return .popover }
        return .side(width: min(contentsMaxWidth, max(contentsMinWidth, (columnWidth * 0.25).rounded())))
    }

    /// The indent step of a heading in the list: levels count from the shallowest one in the file, and four steps are the most (deeper headings share the fourth).
    public static func indent(level: Int, shallowest: Int) -> Int { min(max(level - shallowest, 0), 3) }
}

/// The two ways of finding a line of a file in the Source text and the page's way back (headings and top-level blocks carry their line).
public enum MarkdownLines {
    /// The line (from 0) that holds the UTF-16 offset `offset` of `text`.
    public static func line(atUTF16Offset offset: Int, in text: String) -> Int {
        let utf16 = text.utf16
        let end = utf16.index(utf16.startIndex, offsetBy: min(max(offset, 0), utf16.count))
        var n = 0
        for u in utf16[..<end] where u == 0x0A { n += 1 }
        return n
    }

    /// The UTF-16 offset where line `line` (from 0) of `text` starts; the end of the text for a line past the last.
    public static func utf16Offset(ofLine line: Int, in text: String) -> Int {
        guard line > 0 else { return 0 }
        var n = 0, offset = 0
        for u in text.utf16 {
            offset += 1
            if u == 0x0A { n += 1; if n == line { return offset } }
        }
        return offset
    }

    /// The heading that holds `line`: the last one starting at or before it. nil before the first heading.
    public static func heading(atLine line: Int, in headings: [MarkdownHeading]) -> MarkdownHeading? {
        headings.last { $0.line <= line }
    }
}
