import Testing
import Foundation
import ConnCore

@Suite("The option Enter would pick") struct CursorChoiceTests {
    // The folder-trust dialog, its two choices unnumbered, with the cursor on the second.
    private let trust = """
    ────────────────────────────────────────────────────────────
     Accessing workspace:

     ~/example/project

     Quick safety check: Is this a project you created or one you trust?

       No, exit
     ❯ Yes, I trust this folder

     Enter to confirm · Esc to cancel
    """

    @Test func theFolderTrustDialogNamesTheMarkedChoice() {
        #expect(CursorChoice.words(in: trust) == "Yes, I trust this folder")
        let first = trust.replacingOccurrences(of: "   No, exit", with: " ❯ No, exit").replacingOccurrences(of: " ❯ Yes", with: "   Yes")
        #expect(CursorChoice.words(in: first) == "No, exit")
        // The blank rows a fresh terminal has under it change nothing.
        #expect(CursorChoice.words(in: trust + String(repeating: "\n", count: 30)) == "Yes, I trust this folder")
    }

    @Test func aNumberedPermissionPromptNamesTheAnswerWithItsNumber() {
        let prompt = """
        ╭──────────────────────────────────────────────────────────────╮
        │ Do you want to allow Claude to fetch this content?           │
        │ ❯ 1. Yes                                                     │
        │   2. Yes, and don't ask again for example.invalid            │
        │   3. No, and tell Claude what to do differently (esc)        │
        ╰──────────────────────────────────────────────────────────────╯
        """
        #expect(CursorChoice.words(in: prompt) == "1. Yes")
        let third = prompt.replacingOccurrences(of: "❯ 1.", with: "  1.").replacingOccurrences(of: "  3.", with: "❯ 3.")
        #expect(CursorChoice.words(in: third) == "3. No, and tell Claude what to do differently (esc)")
    }

    @Test func aWrappedAnswerOfAPermissionPromptIsReadWhole() {
        let prompt = """
         Do you want to proceed?
           1. Yes
         ❯ 2. Yes, and always allow access to
              ~/lab-cwd from
              this project
           3. No

         tab to amend · ctrl+x r to report
         unwanted prompt · esc to cancel
        """
        #expect(CursorChoice.words(in: prompt) == "2. Yes, and always allow access to ~/lab-cwd from this project")
    }

    @Test func aPlainArrowListIsReadWithEitherMark() {
        #expect(CursorChoice.words(in: "Select a model\n\n  Opus\n❯ Sonnet\n  Haiku") == "Sonnet")
        #expect(CursorChoice.words(in: "? Pick a branch\n  main\n> release\n  (Use arrow keys)") == "release")
    }

    @Test func aQuestionWithDescriptionsNamesTheOptionAndNotItsDescription() {
        let question = """
        ──────────────────────────────────────
         ☐ Scope

        Which scope should this cover?

          1. Only this file
             Change the one file
        ❯ 2. The whole folder
             Change every file in it
          3. Type something.
        ──────────────────────────────────────
          4. Chat about this

        Enter to select · ↑/↓ to navigate · Esc to cancel
        """
        #expect(CursorChoice.words(in: question) == "2. The whole folder · Change every file in it")
        let chat = question.replacingOccurrences(of: "❯ 2.", with: "  2.").replacingOccurrences(of: "  4. Chat", with: "❯ 4. Chat")
        #expect(CursorChoice.words(in: chat) == "4. Chat about this")
    }

    @Test func aPreviewBoxBesideTheOptionsIsNotReadIntoThem() {
        let first = """
        Which layout should this use?

        ❯ 1. Foo   ┌──────────┐
          2. Bar   │ code     │
                   │          │
                   │ more     │
                   └──────────┘

        Enter to select · ↑/↓ to navigate · Esc to cancel
        """
        #expect(CursorChoice.words(in: first) == "1. Foo")
        #expect(CursorChoice.words(in: "❯ 1. Foo ┌──────┐\n  2. Bar │ code │\n         └──────┘") == "1. Foo")
        let last = first.replacingOccurrences(of: "❯ 1.", with: "  1.").replacingOccurrences(of: "  2.", with: "❯ 2.")
        #expect(CursorChoice.words(in: last) == "2. Bar")
        // The option's own wrapped rest is still read, and a joint in the box is not.
        let described = """
          1. Foo       ┌──────┐
        ❯ 2. Bar       │ code │
             The rest  ├──────┤
                       │ more │
                       └──────┘
        """
        #expect(CursorChoice.words(in: described) == "2. Bar · The rest")
        // The same dialog inside a box of its own.
        let framed = """
        ╭──────────────────────────╮
        │   1. Foo       ┌──────┐  │
        │ ❯ 2. Bar       │ code │  │
        │                └──────┘  │
        ╰──────────────────────────╯
        """
        #expect(CursorChoice.words(in: framed) == "2. Bar")
        // A preview that draws a menu with a mark of its own.
        let menu = """
          1. Foo     ┌────────────┐
        ❯ 2. Bar     │   Menu     │
                     │            │
                     │ > Home     │
                     │   Settings │
                     └────────────┘

        Enter to select · Esc to cancel
        """
        #expect(CursorChoice.words(in: menu) == "2. Bar")
        let menuFirst = menu.replacingOccurrences(of: "  1.", with: "❯ 1.").replacingOccurrences(of: "❯ 2.", with: "  2.")
        #expect(CursorChoice.words(in: menuFirst) == "1. Foo")
    }

    @Test func aWrappedOptionOfAnyListIsNeverCutWithoutASign() {
        let plan = """
         Would you like to proceed?

         ❯ 1. Yes, and
              auto-accept edits
           2. Yes, and
              manually approve edits
           3. No, keep planning
        """
        #expect(CursorChoice.words(in: plan) == "1. Yes, and · auto-accept edits")
        // An unnumbered one wraps to the column of the options: the line says there is more, and takes no word of a row that may be another option.
        #expect(CursorChoice.words(in: "   No, exit\n ❯ Yes, I trust this\n   folder\n\n Enter to confirm") == "Yes, I trust this …")
        #expect(CursorChoice.words(in: "> release\n  hotfix") == "release")
    }

    @Test func theLowestListIsTheOneThatWaits() {
        #expect(CursorChoice.words(in: "> please clean the folder\n\n● Sure. First a question.\n\n  Keep it\n❯ Delete it\n\n esc to cancel") == "Delete it")
    }

    @Test func aVeryLongOptionIsCut() {
        let words = CursorChoice.words(in: "❯ " + String(repeating: "long ", count: 80) + "\n  No")
        #expect(words?.count == 200 && words?.hasSuffix("…") == true)
    }

    @Test func aScreenWithNoCursorInAListSaysNothing() {
        // No mark at all.
        #expect(CursorChoice.words(in: "Do you want to proceed?\n  1. Yes\n  2. No") == nil)
        #expect(CursorChoice.words(in: "") == nil)
        #expect(CursorChoice.words(in: "● Working on it.\n  Reading the files.") == nil)
        // A mark on a row that is no list.
        #expect(CursorChoice.words(in: "> please fix the bug") == nil)
        #expect(CursorChoice.words(in: "● Done.\n\n❯ run the tests again\n\n  ? for shortcuts") == nil)
        // A list the conversation has gone on from, or an old message above the dialog's place.
        #expect(CursorChoice.words(in: "  Keep it\n❯ Delete it\n\n● Deleted. Anything else?") == nil)
        // Claude's input box: empty, or holding typed words, with the rows of its footer.
        let line = String(repeating: "─", count: 60)
        #expect(CursorChoice.words(in: "● Done.\n\(line)\n❯ \n\(line)\n  ⏵⏵ accept edits on") == nil)
        #expect(CursorChoice.words(in: "● Done.\n\(line)\n❯ please also check\n  the second thing\n\(line)\n  ⏵⏵ accept edits on") == nil)
        #expect(CursorChoice.words(in: "● Done.\n\(line)\n❯ 1. check the first\n  2. then the second\n\(line)") == nil)
        #expect(CursorChoice.words(in: "╭──────────╮\n│ >        │\n╰──────────╯\n  ? for shortcuts") == nil)
        // The input box whose top line carries a label.
        #expect(CursorChoice.words(in: "● Done.\n──────── my-session ─\n❯ fix the other test\n\(line)\n  ⏵⏵ accept edits on (shift+tab to cycle)") == nil)
        // A quoted block: two marks in one list.
        #expect(CursorChoice.words(in: "> one\n> two") == nil)
        // An arrow in the middle of a row, and a mark with no space after it, are not a cursor.
        #expect(CursorChoice.words(in: "  a -> b\n  c -> d") == nil)
        #expect(CursorChoice.words(in: ">>> print(1)\n    1") == nil)
    }
}
