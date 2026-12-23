// Slice D5's phone steps (ROADMAP N139) and slice Q10's: the file chips of a turn and the Documents view a chip opens. Made-up data only (the Files
// conversation of `FakeReaderData`).
import Foundation

extension PhoneCheck {
    func filesSteps() async {
        let r = store.reader, c = r.controller
        let id = FakeReaderData.filesSession
        func u(_ n: Int) -> String { FakeReaderData.uid(id, n) }
        r.show(session: id)
        await until(15) { r.phase == .ready && r.whole && r.session == id && r.turnCount == 6 }
        c.settle(); await wait(0.5)
        let docLinks = { (n: Int) in c.linkCount(prefix: "conn-reader:turn?a=doc", inTurn: u(n)) }
        let t0 = c.turnText(u(0)), t2 = c.turnText(u(2)), t4 = c.turnText(u(4))
        report("file chips are links on the phone too: the line, the names and a link for each",
               t0.contains("Files\t\u{00A0}\u{25A4}\u{00A0}plan.md\u{00A0}") && t2.contains("my plan v2.md") && t4.contains("and 3 more") && docLinks(0) == 2 && docLinks(2) == 2,
               "links=\((0..<6).map { docLinks($0) })")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        shot("phone-files-chips")
        let clicked = c.offset(ofLink: "conn-reader:turn?a=doc&v=\(FakeReaderData.FileID.plan)", inTurn: u(0)).map { c.activate(link: "conn-reader:turn?a=doc&v=\(FakeReaderData.FileID.plan)", atOffset: $0) } ?? false
        await until(10) { r.documentContent == .markdown }
        report("a chip opens its file in the Documents view", clicked && r.documentsOpen && r.currentDocument?.id == FakeReaderData.FileID.plan,
               "clicked=\(clicked) open=\(r.documentsOpen)")
        r.closeDocuments(); await wait(0.3)
        await documentsViewSteps()
    }

    private func documentsViewSteps() async {
        let r = store.reader
        r.open(tab: .documents)
        await until(10) { r.documentsOpen }
        await wait(0.5)
        shot("phone-docs-list")
        report("the Documents tab shows the list first, with every file named", r.documentsOpen && r.documentsView.showsList && r.listedDocuments.count == 10 + FakeReaderData.filesMany,
               "open=\(r.documentsOpen) list=\(r.documentsView.showsList) files=\(r.listedDocuments.count)")
        r.showDocument(FakeReaderData.FileID.plan)
        await until(10) { r.documentContent == .markdown }
        await wait(0.5)
        shot("phone-docs-markdown")
        report("a markdown file is drawn with its contents list", r.documentContent == .markdown && r.documentController.turnCount == 1,
               "content=\(r.documentContent) turns=\(r.documentController.turnCount)")
        r.setFolderView(true); r.showDocumentList()
        await until(10) { r.folderView.listing != nil && r.folderView.pinsLoaded }
        await wait(0.5)
        shot("phone-docs-folder")
        report("Folder shows the open file's folder and the pinned folders", r.folderView.listing?.name == "notes" && r.pinnedHere.count == 2,
               "folder=\(r.folderView.listing?.path ?? "none") pins=\(r.pinnedHere.count)")
        r.setFolderView(false)
        r.open(tab: .conversation); await wait(0.3)
        report("Conversation closes the view", !r.documentsOpen, "open=\(r.documentsOpen)")
    }
}
