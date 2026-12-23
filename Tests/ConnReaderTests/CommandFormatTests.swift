import Testing
import Foundation
@testable import ConnReader

/// The page's Format button (`setup/transcript-reader/steps.test.js`, "format:" cases), case for case on the Swift port. Every command is invented.
@Suite("Native reader: a command laid out for reading") struct CommandFormatTests {
    func fmt(_ s: String) -> String { CommandFormat.format(s) }

    @Test func oneStatementPerLineSplitAtSemicolonsAndACommandThatGoesOnBreaksAfterTheOperator() {
        let real = "cat /w/.claude/projects/-w-firstmate/memory/usage.md; cd /w/treehouse/1/firstmate && grep -rn -i \"backup\" data/captain.md config 2>/dev/null | cut -c1-300 | head -20; fm-who list 2>&1 | head -20; fm-session list 2>&1 | head"
        #expect(fmt(real) == ["cat /w/.claude/projects/-w-firstmate/memory/usage.md", "cd /w/treehouse/1/firstmate &&", "  grep -rn -i \"backup\" data/captain.md config 2>/dev/null |",
                              "  cut -c1-300 |", "  head -20", "fm-who list 2>&1 |", "  head -20", "fm-session list 2>&1 |", "  head"].joined(separator: "\n"))
        #expect(fmt("make build || echo failed; echo done") == "make build ||\n  echo failed\necho done")
        #expect(fmt("a |& b") == "a |&\n  b", "a pipe of stderr too")
    }

    @Test func redirectionsBackgroundAndAnEscapedSemicolonAreNotOperators() {
        #expect(fmt("ls 2>&1 >/dev/null | wc -l") == "ls 2>&1 >/dev/null |\n  wc -l")
        #expect(fmt("echo hi >| out.txt; cat out.txt") == "echo hi >| out.txt\ncat out.txt")
        #expect(fmt("cmd &>log.txt && tail log.txt") == "cmd &>log.txt &&\n  tail log.txt")
        #expect(fmt("sleep 1 & echo started") == "sleep 1 & echo started")
        #expect(fmt("find . -name \"*.md\" -exec grep -l foo {} \\; | sort") == "find . -name \"*.md\" -exec grep -l foo {} \\; |\n  sort")
        #expect(fmt("a && b; c") == "a &&\n  b\nc")
    }

    @Test func aSemicolonOrOperatorInsideQuotesBracketsOrBackticksDoesNotSplit() {
        #expect(fmt("echo \"a;b | c && d\" && echo 'x || y' | sed 's/x/z/' || true") == "echo \"a;b | c && d\" &&\n  echo 'x || y' |\n  sed 's/x/z/' ||\n  true")
        #expect(fmt("(cd /r && make build) | tee build.log; echo $(ls /r | wc -l) files") == "(cd /r && make build) |\n  tee build.log\necho $(ls /r | wc -l) files")
        #expect(fmt("echo \"$(date; uptime) | ok\" | cat") == "echo \"$(date; uptime) | ok\" |\n  cat")
        #expect(fmt("echo `date; uptime` | cat; echo ${a:-x|y} | cat") == "echo `date; uptime` |\n  cat\necho ${a:-x|y} |\n  cat")
        #expect(fmt("if [[ -f a && -d b || -e c ]]; then echo ok; fi") == "if [[ -f a && -d b || -e c ]]\nthen echo ok\nfi")
        #expect(fmt("{ echo a; echo b; } | sort; f() { echo hi; }; f") == "{ echo a; echo b; } |\n  sort\nf() { echo hi; }\nf")
        #expect(fmt("echo $((1 + 2)) | cat; echo $'a;b' | cat") == "echo $((1 + 2)) |\n  cat\necho $'a;b' |\n  cat")
        #expect(fmt("git log --format=\"%h %s\" -n 5 | grep -v \"wip; do not use\" | head") == "git log --format=\"%h %s\" -n 5 |\n  grep -v \"wip; do not use\" |\n  head")
        #expect(fmt("echo \"he said \\\"a;b\\\"\" | cat") == "echo \"he said \\\"a;b\\\"\" |\n  cat", "an escaped quote does not end the string")
    }

    @Test func aHeredocKeepsItsBodyAndDelimiterAndTheRestOfItsOwnLineStaysOnThatLine() {
        let heredoc = "cat > /r/notes.txt <<'EOF'\nfirst line; with | pipe && more\n  indented  \nEOF\ncat /r/notes.txt | wc -l"
        #expect(fmt(heredoc) == "cat > /r/notes.txt <<'EOF'\nfirst line; with | pipe && more\n  indented  \nEOF\ncat /r/notes.txt |\n  wc -l")
        #expect(fmt("cd /r && cat <<EOF | grep x && echo hi\nbody; here\nEOF\necho after; ls") == "cd /r &&\n  cat <<EOF | grep x && echo hi\nbody; here\nEOF\necho after\nls")
        #expect(fmt("cat <<-DONE\n\ttabbed; body\n\tDONE\nls | wc") == "cat <<-DONE\n\ttabbed; body\n\tDONE\nls |\n  wc")
        let inside = "git commit -m \"$(cat <<'EOF'\nmessage; body\nEOF\n)\""
        #expect(fmt(inside) == inside, "a heredoc inside a $( ) is left as it is")
        #expect(fmt("grep x <<< \"a;b\" | wc -l") == "grep x <<< \"a;b\" |\n  wc -l", "a here-string is not a heredoc")
        #expect(fmt("cat <<EOF\nno end to it") == "cat <<EOF\nno end to it", "a heredoc that never ends leaves the command as it is")
    }

    @Test func commentsLineContinuationsBlankLinesAndACommandAlreadyLaidOut() {
        #expect(fmt("echo a # not | a pipe; at all\necho b | cat") == "echo a # not | a pipe; at all\necho b |\n  cat")
        #expect(fmt("echo a#b | cat") == "echo a#b |\n  cat")
        #expect(fmt("cmd1 \\\n  && cmd2 \\\n  | cmd3") == "cmd1 &&\n  cmd2 |\n  cmd3", "the author's backslash before an operator is replaced by the layout")
        #expect(fmt("cp a b \\\n  c d; ls") == "cp a b \\\n  c d\nls", "a backslash inside a statement stays")
        #expect(fmt("a; b\n\nc; d") == "a\nb\n\nc\nd", "one blank line stays between groups")
        #expect(fmt("a;\nb") == "a\nb", "a ; at the end of a line makes no blank line")
        let laid = fmt("cd /r && make | tee log; ls")
        #expect(fmt(laid) == laid, "laying out a laid out command changes nothing")
    }

    @Test func aCommandItCannotReadWithCertaintyComesBackUnchanged() {
        for odd in ["echo \"unclosed; a | b", "echo 'unclosed; a | b", "echo (a; b", "echo a); b", "echo $(a; b", "case $x in a|b) echo hi;; esac", "if x; then case $y in z) echo;; esac; fi", "&& leading", "a ;; b", "a || | b"] {
            #expect(fmt(odd) == odd, "\(odd)")
        }
        #expect(fmt("") == "")
        #expect(fmt("ls -la /r") == "ls -la /r", "a command with nothing to lay out is as it was")
        #expect(fmt("echo case x in y | cat") == "echo case x in y |\n  cat", "the word case in an argument is only a word")
    }

    @Test func onlyTheLayoutChangesRemovingItGivesBackTheSameWords() {
        let samples = ["cd /r && grep -rn \"a b\" src | cut -c1-80 | head -5; echo $?", "python3 -c 'print(1); print(2)' | tee /tmp/o.txt && wc -l /tmp/o.txt", "for f in a b c; do echo \"$f\"; done | sort -r",
                       "test -f /r/x || { echo missing; exit 1; }; echo ok", "ssh host \"ls /r; echo done\" | head -3 && echo fine"]
        func undo(_ t: String) -> String {
            var s = t
            for op in ["&&", "||", "|&", "|"] { s = s.replacingOccurrences(of: " \(op)\n  ", with: " \(op) ") }
            return s.replacingOccurrences(of: "\n", with: "; ")
        }
        func alike(_ t: String) -> String {
            var s = t.replacingOccurrences(of: "\\s*;\\s*", with: "; ", options: .regularExpression).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            if s.hasSuffix("; ") { s.removeLast(2) }
            return s.trimmingCharacters(in: .whitespaces)
        }
        for t in samples {
            let laid = fmt(t)
            #expect(laid != t, "\(t)")
            #expect(alike(undo(laid)) == alike(t), "\(t)")
        }
    }

    @Test func nonAsciiCharactersAreCopiedAsTheyAre() {
        #expect(fmt("echo \"café; ü\" && echo naïve | cat") == "echo \"café; ü\" &&\n  echo naïve |\n  cat")
    }
}
