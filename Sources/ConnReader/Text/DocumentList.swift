// What the Documents view draws that comes from its files alone (ROADMAP N275), worked out once each time they change. A leader's home holds tens of
// thousands of files, and the view reads the groups, the counts and the file on screen for every head and row it draws, so each of those reads costs
// the same however many files there are. The rules and words are `DocBrowse`'s. Pure: Foundation only, macOS and iOS.
import Foundation

/// What a list is made from. Two equal ones make the same list, so an update that changed none of them makes nothing.
public struct DocumentListInputs: Equatable, Sendable {
    /// The files the conversation's messages and replies name.
    public var named: [DocFiles.Entry]
    /// The object's `documents` map, and the leader's record when the conversation is a leader's.
    public var documents: [String: DocumentRef]
    public var leader: Leader?
    /// Files opened from a folder, in the order they were opened.
    public var opened: [DocumentRef]
    /// The linked machine the conversation is on.
    public var machine: String?
    public var byTask: Bool

    public init(named: [DocFiles.Entry] = [], documents: [String: DocumentRef] = [:], leader: Leader? = nil, opened: [DocumentRef] = [], machine: String? = nil, byTask: Bool = false) {
        self.named = named; self.documents = documents; self.leader = leader; self.opened = opened; self.machine = machine; self.byTask = byTask
    }
}

public final class DocumentList: Sendable {
    /// Every listed file, each with its place as its order.
    public let entries: [DocFiles.Entry]
    public let leader: Leader?
    public let machine: String?
    public let byTask: Bool
    public let groups: [DocBrowse.Group]
    public let typeButtons: [DocBrowse.TypeButton]
    /// The types some listed file has.
    public let types: Set<FileType>
    /// The line over the list while nothing narrows it.
    public let countLine: String
    private let positions: [String: Int]
    private let homes: [String: String]

    public init(_ inputs: DocumentListInputs = DocumentListInputs()) {
        let tasks = inputs.byTask ? inputs.leader : nil
        var list = inputs.named
        if let tasks { list = DocBrowse.taskDocuments(named: list, documents: inputs.documents, leader: tasks, machine: inputs.machine) }
        if !inputs.opened.isEmpty {
            var seen = Set(list.map(\.id))
            for doc in inputs.opened where seen.insert(doc.id).inserted { list.append(DocFiles.Entry(doc: doc, at: doc.mtime, by: "opened")) }
        }
        list = DocBrowse.numbered(list)
        entries = list
        leader = inputs.leader
        machine = inputs.machine
        byTask = tasks != nil
        groups = tasks.map { DocBrowse.groupsByTask(list, leader: $0, machine: inputs.machine) } ?? DocBrowse.folderGroups(list)
        typeButtons = DocBrowse.typeButtons(list)
        types = Set(DocBrowse.counts(list).keys)
        countLine = DocBrowse.countLine(files: list.count, groups: groups, byTask: tasks != nil)
        positions = Dictionary(list.indices.map { (list[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var homes = [String: String](minimumCapacity: list.count)
        for group in groups { for file in group.files { homes[file.id] = group.key } }
        self.homes = homes
    }

    /// The listed file of this id.
    public func entry(_ id: String?) -> DocFiles.Entry? { id.flatMap { positions[$0] }.map { entries[$0] } }

    /// The key of the group this file is in.
    public func group(of id: String?) -> String? { id.flatMap { homes[$0] } }
}

/// What a find over one list works from: the files newest first and, once words are looked for, the words of each that are looked in. Made at the first
/// find over a list, or with the list, off the main thread, when a find is on as it is made.
struct DocumentFinder: Sendable {
    let list: DocumentList
    private let recent: [DocFiles.Entry]
    private var texts: [String]?

    init(_ list: DocumentList, words: Bool = false) {
        self.list = list
        recent = list.entries.sorted(by: DocBrowse.recent)
        if words { readTexts() }
    }

    private mutating func readTexts() {
        let tasks = list.byTask ? list.leader : nil, machine = list.machine
        texts = recent.map { e in DocBrowse.findText(e.doc, extra: tasks.map { DocBrowse.taskText(e.doc, leader: $0, machine: machine) }) }
    }

    /// The files a query and a type leave, newest first, as `DocBrowse.find` gives them. A type alone reads no file's words.
    mutating func matches(query: String, type: FileType?) -> [DocFiles.Entry] {
        let words = DocFiles.words(query)
        if !words.isEmpty, texts == nil { readTexts() }
        let texts = texts
        return recent.indices.compactMap { DocBrowse.matches(recent[$0].doc, text: texts?[$0] ?? "", words: words, type: type) ? recent[$0] : nil }
    }
}
