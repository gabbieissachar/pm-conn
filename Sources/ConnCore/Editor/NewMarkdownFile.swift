// Creating a markdown file from the Editor: what the file is called, a free default name, and the one write that makes it. Pure rules and one
// file operation, so unit tests cover them without a window: the app supplies the place and the name a person chose.
import Foundation

public enum NewMarkdownFile {
    /// The extensions the editor draws as markdown (`TextFile.isMarkdown`). A name that has one keeps it.
    public static let extensions: Set<String> = ["md", "markdown", "mdown"]
    /// The extension a name without one gets.
    public static let defaultExtension = "md"
    /// The name offered first, before the extension.
    public static let defaultStem = "Untitled"

    public enum Outcome: Equatable, Sendable {
        /// An empty file was made at the URL.
        case created(URL)
        /// A file with that name was already there; it was not touched.
        case existed(URL)
    }

    /// `url` as a markdown file's address: a name that already ends in a markdown extension (in any case) is kept, every other name gets `.md`
    /// after it, so "notes" is `notes.md` and "todo.txt" is `todo.txt.md`: asked for a markdown file, a person gets one.
    public static func normalized(_ url: URL) -> URL {
        extensions.contains(url.pathExtension.lowercased()) ? url : url.appendingPathExtension(defaultExtension)
    }

    /// The first free name in `directory`: "Untitled.md", then "Untitled 2.md", "Untitled 3.md" and so on. `exists` says whether a name is taken (the disk by default).
    public static func suggestedName(in directory: URL, exists: ((URL) -> Bool)? = nil) -> String {
        let taken = exists ?? { FileManager.default.fileExists(atPath: $0.path) }
        var n = 1
        while true {
            let name = (n == 1 ? defaultStem : "\(defaultStem) \(n)") + "." + defaultExtension
            if !taken(directory.appendingPathComponent(name)) { return name }
            n += 1
        }
    }

    /// Makes the empty markdown file `typed` names (see `normalized`). Never replaces anything: a file already there is reported as `existed` and left as it is.
    /// Throws when the folder is not there, when the name is a folder, or when the file cannot be written.
    public static func create(at typed: URL) throws -> Outcome {
        let url = normalized(typed)
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw TextFileError.io("Conn could not create \(url.lastPathComponent): the folder “\(parent.lastPathComponent)” is not there.")
        }
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue { throw TextFileError.io("Conn could not create \(url.lastPathComponent): a folder with that name is already there.") }
            return .existed(url)
        }
        do {
            try Data().write(to: url, options: .withoutOverwriting)
        } catch let e as CocoaError where e.code == .fileWriteFileExists {
            return .existed(url)       // made by someone else between the check and the write
        } catch {
            throw TextFileError.io("Conn could not create \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return .created(url)
    }
}
