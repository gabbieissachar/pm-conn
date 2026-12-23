# Parity exceptions

Every control of the web page that the native reader does not have, or words differently. `tools/parity-manifest.js` lists the controls. One line for each, inside the fence:

`<manifest id> | pending <slice> | <row> | <note>` or `<manifest id> | decided <decision> | <row> | <note>`

- A control in `Sources/ConnReader/Parity/ParityWords.swift` has no line here: the native reader words it as the page does. A change that builds a control moves it from here to that list.
- `ParityManifestTests` fails for a control that is in neither place, and for a word that differs from the page's.
- `ParityGateTests` (by hand: `CONN_PARITY_GATE=1 ./test.sh --filter ConnReaderTests.ParityGateTests`) fails while a `pending` line remains.
- The slices, decisions and rows are ids of planning notes that are not published.

```text
header.transcript-reader | pending Q4 | 1 | native has no "Transcript reader" title
header.prototype | pending Q4 | 1 | native has no "prototype" tag
overlay.tasks-of-this-turn | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
header.crumb | pending Q4 | 43 | the folded native header has no line that says where you are
overlay.comment-on-this | pending Q9 | 53 | Q9 tasks 1 and 2, not on main yet
header.document | pending Q10 | 57 | native has no "Document" accessibility label
dock.keep | pending D2 | 22 | the batch's Keep, not the command's: native has the word, not the tooltip "Keep the batch"
header.star-this-session | pending Q1 | 3 | native has the page's tooltip but no accessibility label "Star this session"; this control is icon only, so the label is compared
header.session | pending Q4 | 1 | the native picker has no "Session" accessibility label
header.pins | pending Q4 | 17 | the folded icon has the page's tooltip and label; the view puts them together, so the registry cannot read them
header.queue | pending Q4 | 17 | the folded icon has the page's tooltip and label; the view puts them together, so the registry cannot read them
header.hidden | pending Q4 | 17 | the folded icon has the page's tooltip and label; the view puts them together, so the registry cannot read them
overlay.copy | pending Q4 | 27 | the page's floating Copy chip is not in the native reader
dock.close | pending Q7 | 21 | the words and tooltip match; the Esc key is named only inside the tooltip, which the registry cannot read
fillLine.button | pending Q7 | 21 | the tooltips match; the view puts the line's words together
dock.retry | decided E21 | 51 | the native bar has no Retry
dock.session-details | pending unowned | 83 | the session chip; the native message bar has none
dock.session-details.2 | pending unowned | 83 | the chip's card
dock.account | pending unowned | 83 | a term of the chip's card
dock.model | pending unowned | 83 | a term of the chip's card
dock.effort | pending unowned | 83 | a term of the chip's card
dock.context | pending unowned | 83 | a term of the chip's card
dock.roll-overs | pending unowned | 83 | a term of the chip's card
dock.restarts-with-a-handoff-note | pending unowned | 83 | the card's note under the roll-over count
dock.summaries | pending unowned | 83 | a term of the chip's card
dock.times-it-shortened-its-own-history | pending unowned | 83 | the card's note under the summary count
dock.add-photos | pending D2 | 22 | native's off states give the bar's own reasons, not the page's three
header.tasks | decided E15 | 35
header.files | pending Q10 | 57 | the native header has no such button; the Documents view has "‹ Files (N)" with another tooltip
dock.send | pending Q7 | 19 | native has the words and the served page's three tooltips; not the hosted copy's "Queue this for the laptop" tooltip
dock.message | pending Q7 | 18 | native box shows "Message <name>" but has no accessibility label
header.expand | pending Q10 | 57 | native has no expanded view
header.copy-path | pending Q10 | 57 | the folded header has no Copy path icon; the open file's Copy path has another tooltip
header.by-task | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
header.follow | decided E17 | 39 | the label matches; the tooltip says what the native switch does
header.offline-copy | pending Q4 | 38 | the hosted copy's link: not in the native reader
header.download-progress | pending unowned | - | the hosted phone copy only; no slice or decision names it
header.download-everything-now | pending unowned | - | the hosted phone copy only; no slice or decision names it
header.forget-this-device | pending unowned | - | the hosted phone copy only; no slice or decision names it
header.fleet-timeline | decided E15 | 55
header.tasks.tasks-the-board-of-this-session-s-open-items-and | decided E15 | 41
header.all-tasks | decided E15 | 41
header.show-all | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
refLink.open-in-the-reader | pending unowned | 12 | native has the page's tooltip (PR 74); no registry entry yet
linkKeyRefs.open-the-reply-that-asked | pending unowned | 12 | native has the page's tooltip (PR 74); no registry entry yet
fileRefLink.open-on-in-the-documents-view | pending Q10 | 57 | native has no such tooltip
verdictChip.asked | pending Q3 | 7 | native has the words, not this tooltip
verdictChip.answered-in-chat | pending Q3 | 7 | native has the words, not this tooltip
paintSheetFix.clear-mark | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
paintSheetFix.mark-this-sheet-is-wrong | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
paintSheetFix.re-render | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
paintSheetFix.a-marked-reply-is-kept-for-the-finder-s-tests-re | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
paintSheetFix.marked-as-a-wrong-sheet-it-has-an-answer-sheet-w | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
sheetFixControl.sheet | pending Q9 | 52 | Q9 tasks 1 and 2, not on main yet
typedChip.typed-ask | pending Q3 | 7 | native has the words, not this tooltip
replyCard.reminds-you-of-open-items | pending Q3 | 7 | native chip reads "Reminds you of open items" (capital R)
replyCard.reply | pending Q3 | 8 | native has the words, not this tooltip
copyButton.copy | pending Q8 | 10 | the step sheet's Copy never says "Copied" or "Copy failed"; a code block's does
sheetNode.step | pending unowned | 15 | native step sheet has the "Step" accessibility label (PR 74); no registry entry yet
sheetNode.ask-about-this | pending Q8 | 15 | native adds the tooltip "Reply to the agent about this step"; the page has none
paintSheet.open-this-conversation-to-read-the-output | pending unowned | - | the hosted phone copy only; no slice or decision names it
paintSheet.try-again | pending unowned | 15 | native draws "Try again" and "Downloading…" (PR 74); no registry entry yet
paintSheet.try-again.2 | pending unowned | - | the hosted phone copy only; no slice or decision names it
paintSheet.no-output-is-stored-on-this-device-for-this-step | pending unowned | 15 | native has "Could not load the output"; the other wording is the hosted phone copy's
paintSheet.no-output-is-stored-on-this-device-for-this-step.2 | pending unowned | 15 | native has "Could not load the output"; the other wording is the hosted phone copy's
paintSheet.downloading-the-outputs | pending unowned | - | the hosted phone copy only; no slice or decision names it
paintSheet.download-this-conversation-s-outputs | pending unowned | - | the hosted phone copy only; no slice or decision names it
docChips.open-slash-shown-rendered-in-a-sandbox | pending Q10 | 26 | native has no such tooltip
inputBlock.the-instruction-itself-was-not-found-in-its-inbo | pending Q3 | 46 | native has no such line
pickerRow.document | pending Q10 | 57 | native has no "Document" accessibility label
pickerRow.session | pending Q4 | 2 | the native picker has no "Session" accessibility label
renderReader.its-herdr-pane-has-closed-opening-again | pending Q9 | 30 | native shows no note while a closed pane's session opens
renderReader.open-one-again-under-closed-panes-or-add-one-wit | pending Q9 | 30 | native says its own line in place of the page's `reader.py` lines (`plan-q9.md`)
renderReader.no-conversation-to-show | pending Q9 | 30 | native has no such state (`plan-q9.md`)
renderReader.follow-herdr | decided E17 | 39 | the label matches; the tooltip says what the native switch does
renderReader.session | pending Q9 | 30 | the native origin line has most forms; not the page's placeholder, other-machine or hosted ones
renderReader.this-conversation-lives-on | pending Q9 | 30 | native has no such tooltip
renderReader.this-session-was-closed-here-it-is-under-closed | pending Q4 | 40 | native has no such note
renderReader.its-herdr-pane-has-closed-shown-as-it-was-at-sen | pending Q9 | 30 | native has no such note
renderReader.keep-it-on-the-reader | pending Q4 | 40 | native has no such button
earlierRow.show-earlier-turns | decided Q5B-12 | 29 | the native reader has no window of turns to widen
earlierRow.1-turn-before-this-is-not-loaded | decided Q5B-12 | 29 | the native reader has no window of turns to widen
earlierRow.show-1-earlier-turn | decided Q5B-12 | 29 | the native reader has no window of turns to widen
earlierRow.1-turn-before-this-is-not-shown | decided Q5B-12 | 29 | the native reader has no window of turns to widen
laterRow.show-1-later-turn | decided Q5B-12 | 29 | the native reader has no window of turns to widen
laterRow.go-to-the-latest-turn | decided Q5B-12 | 29 | the native reader has no window of turns to widen
laterRow.1-later-turn-is-not-shown | decided Q5B-12 | 29 | the native reader has no window of turns to widen
goTo.loading-the-earlier-turns | decided Q5B-12 | 29 | the native reader has no window of turns to widen
goTo.could-not-load-the-earlier-turns | decided Q5B-12 | 29 | the native reader has no window of turns to widen
wholeThen.loading-the-earlier-turns | decided Q5B-12 | 29 | the native reader has no window of turns to widen
wholeThen.could-not-load-the-earlier-turns | decided Q5B-12 | 29 | the native reader has no window of turns to widen
taskRow.only | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.tasks-in-this-conversation | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.tasks-in-this-conversation.2 | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.close | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.show-all | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.only | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.find-a-task | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.escape | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
paintTaskMenu.no-task-matches | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
taskButton.by-task-of | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
taskChip.task-open-the-tasks-of-this-turn | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
addPill.add-this-turn-to-a-task | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
addPill.+-task | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.tasks-of-this-turn | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.reply-of | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.close | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.on-this-turn | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.remove | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.add-to-a-task | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.find-a-task-to-add-this-turn-to | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintPicks.no-open-task-matches | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintPicks.add-this-turn-to | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.enter | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.arrowdown | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.escape | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.arrowup | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
paintTurnMenu.show-in-the-by-task-menu | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
changeTurn.putting-it-back | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
changeTurn.not-saved | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
changeTurn.put-back | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
turnMenuNode.escape | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
collapseTaskRun.switched-off-in-the-task-menu-press-to-read-them | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
collapseTaskRun.show | pending T | 35 | task chips, the turn menu and folded task rows are slice T (waiting for the owner's call O3)
taskmenu.escape | decided E15 | 35 | the By task menu stays on the web page (E15); the native pill and icon link to the page
starButton.star-this-session | pending Q1 | 3 | native has the page's tooltip but no accessibility label "Star this session"; this control is icon only, so the label is compared
pinButton.pinned | pending Q3 | 17 | native reads "Pin" or "Pinned" as the page does, without the tooltips
hideButton.show-again | pending Q3 | 17 | native has the words, not this tooltip
paintPins.button | pending Q5 | 17 | the words match; the view puts them together, so the registry cannot read them
paintPins.kept-in-a-file-on-this-laptop | pending Q5 | 17 | native has no such line
paintPins.go-to-this-message | pending Q5 | 17 | native adds no tooltip here
paintPins.session | pending Q5 | 17 | native starts the line with "Reply" or "Message" and names the session only under All conversations
paintPins.open-to-load-this-conversation-then-the-message | pending Q5 | 17 | native reads "Open it to read it"
queueButton.done | pending Q3 | 17 | native has the words, not this tooltip
paintQueueCard.queued-of | pending Q3 | 17 | native has the words, not this tooltip
paintQueuePanel.to-go-through-oldest-first | pending Q5 | 17 | native has the words, not this tooltip
paintQueuePanel.clear-all | pending Q5 | 17 | native has the words, not this tooltip
paintQueuePanel.this-reply-is-hidden-go-to-it-with-the-hidden-on | pending Q5 | 17 | native adds no tooltip here
paintQueuePanel.reply | pending Q5 | 17 | the words match; the view puts them together, so the registry cannot read them
paintQueuePanel.reply.2 | pending Q5 | 17 | the words match; the view puts them together, so the registry cannot read them
paintQueuePanel.no-longer-on-the-page-older-than-the-page-keeps | pending Q5 | 17 | native reads "No longer in this conversation: older than the reader keeps"
paintQueuePanel.done | pending Q5 | 17 | native has the words, not this tooltip
openFarHit.loading-that-conversation | decided Q5B-1 | 28 | the page asks other machines only on its hosted copy; the native reader reads one reader's conversations, so it has no such load
openFarHit.could-not-load-it | decided Q5B-1 | 28 | the page asks other machines only on its hosted copy; the native reader reads one reader's conversations, so it has no such load
openFarHit.that-match-is-no-longer-in-the-conversation | decided Q5B-1 | 28 | the page asks other machines only on its hosted copy; the native reader reads one reader's conversations, so it has no such load
paintSearch.searching | decided Q5B-1 | 28 | the page says it only while it asks other machines
olderOpenPanel.older-than-the-window-and-never-marked-settled-i | decided E15 | 55
olderOpenPanel.built-from-update-keys-alone-many-of-these-were | decided E15 | 55
olderOpenPanel.show-how-the-home-handled-it | decided E15 | 55
renderFleet.everyone | decided E15 | 55
renderFleet.hide-routine | decided E15 | 55
renderFleet.open-items-only | decided E15 | 55
renderFleet.of-events-last-hours-built | decided E15 | 55
renderFleet.nothing-matches-these-filters | decided E15 | 55
renderFleet.h-later | decided E15 | 55
renderFleet.show-how-the-home-handled-it | decided E15 | 55
waitingPanel.waiting-on-you-as-each-home-records-it | decided E15 | 55
eventRow.still-open | decided E15 | 55
eventRow.after-a-wake-up | decided E15 | 55
eventRow.no-handling-turn-found-in-the-loaded-sessions-ro | decided E15 | 55
eventRow.main | decided E15 | 55
eventRow.main.2 | decided E15 | 55
paint.on-live | pending D2 | 22 | the @ list: native has no words for a session on another machine
paint.live | pending D2 | 22 | the @ list: the words match; the view puts them together, so the registry cannot read them
paint.session | pending D2 | 22 | the @ list: the words match; the view puts them together, so the registry cannot read them
paint.registered-session-use-the-up-and-down-arrows-th | pending D2 | 22 | the @ list: native makes no such announcement
renderBatch.close | pending D2 | 22 | native adds the tooltip "Remove comment N"; the page has none
renderDock.sending-in-s-undo-takes-it-back | pending unowned | 19 | the native dock says "Sending in N s · Undo takes it back" and "To <name> · state" as the page does; the hosted copy's "Queues for" words have no native counterpart
askCard.permission-ask | pending Q11 | 54 | native's card has no such accessibility label
askCard.this-ask-is-on-the-answer-is-sent-there | pending Q11 | 54 | native draws the machine's chip with no tooltip
pendingNode.undo | pending Q7 | 23 | native has the words, not this tooltip
pendingNode.send-now | pending Q7 | 23 | native has the words, not this tooltip
pendingNode.edit | pending Q7 | 23 | native has no Edit on a sent message
copyPathNow.path-copied | pending Q10 | 57 | native says "Copied", never "Path copied" or "Copy failed"
copyPathButton.copied | pending Q10 | 57 | native reads "Copy path" or "Copied" with the tooltip "Copy <path>"; no "Copy failed"
dock-text.cmd+enter | pending D2 | 22 | the key works in the box; no literal and no function names it
copyOnModifier.meta | pending Q4 | 27 | pressing Cmd while a copy waits does not hurry it in the native reader
copyOnModifier.control | pending Q4 | 27 | pressing Ctrl while a copy waits does not hurry it in the native reader
htmlDocView.reload | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner)
htmlDocView.desktop-width | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner)
htmlDocView.full-screen | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner)
htmlDocView.open-alone | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner); its "Open alone" there has another tooltip
htmlDocView.opening | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner)
open.shown-in-a-sandbox | pending Q10 | 57 | native does not show HTML pages (row 57: waits for the owner)
imageDocView.reload | pending Q10 | 57 | native has the served page's tooltip, not the hosted copy's
imageDocView.open-alone | pending Q10 | 57 | native's tooltip differs
imageDocView.as-of-the-laptop-s-build-changed-kb | pending Q10 | 57 | native draws the served page's "As on disk now" line and "Opening…"; not the hosted copy's "As of the laptop's build" forms
fileNode.copy | pending Q10 | 57 | native's Copy never says "Copy failed"
fileNode.line | pending Q10 | 57 | the view puts the words together, so the registry cannot read them
fileNode.line.2 | pending Q10 | 57 | native has no such accessibility label
fileRow.slash | pending Q10 | 59 | the tooltip matches; the view puts it together, so the registry cannot read it
pinRow.button | pending Q10 | 58 | the view puts the words together, so the registry cannot read them
pinRow.button.unpin-this-folder | pending Q10 | 58 | native draws a symbol, not "×"
paintBrowse.button | pending Q10 | 58 | native draws a symbol, not "↻"
docShell.files | pending Q10 | 59 | native has no such accessibility label
docShell.button | pending Q10 | 59 | native draws a symbol, not "×", and gives it a tooltip
docShell.type-of-file | pending Q10 | 59 | native has no such accessibility label
docShell.document | pending Q10 | 59 | native has no such accessibility label
docShell.group-the-files | pending Q10 | 59 | native has no such accessibility label
docShell.how-to-browse-the-files | pending Q10 | 59 | native has no such accessibility label
docShell.button.clear-the-search | pending Q10 | 59 | native draws a symbol, not "×", and gives it a tooltip
docShell.files-and-contents | pending Q10 | 59 | native has no such accessibility label
docShell.what-the-panel-shows | pending Q10 | 59 | native has no such accessibility label
docShell.files.2 | pending Q10 | 59 | the native view has no side panel
docShell.contents | pending Q10 | 59 | the native view has no side panel
docShell.close | pending Q10 | 59 | the native view has no side panel
docShell.enter | pending Q10 | 57 | Enter opens the first match natively too, as the box's submit; the registry cannot read a key handled that way
arrangeDocShell.the-file-expanded | pending Q10 | 57 | native has no expanded view
paintSide.the-headings-of-this-file | pending Q10 | 57 | the native view has no side panel
renderDocViewIn.message-about-this-file | pending Q10 | 57 | native's tooltip for a code or text file drops the page's sentence "Select a passage..."
renderDocViewIn.message-about-this-file.2 | pending Q10 | 57 | a button name of the expanded view, which native does not have
renderDocViewIn.message | pending Q10 | 57 | a button name of the expanded view, which native does not have
renderDocViewIn.expand | pending Q10 | 57 | native has no expanded view
renderDocViewIn.panel | pending Q10 | 57 | native has no expanded view
renderDocViewIn.open-in-editor.2 | pending Q10 | 57 | a button name of the expanded view, which native does not have
renderDocViewIn.editor | pending Q10 | 57 | a button name of the expanded view, which native does not have
renderDocViewIn.close-close | pending Q10 | 57 | native has no expanded view
renderDocViewIn.slash | pending Q10 | 57 | native has no such tooltip
renderDocViewIn.contents | pending Q10 | 57 | native has no such accessibility label
renderLive.hosted | pending Q1 | 37 | native has no hosted copy or file-opened word or tooltip
paintOffline.this-address-cannot-keep-the-copy-for-offline-us | pending unowned | - | the hosted phone copy only; no slice or decision names it
paintSync.offline-copy-from-old | pending Q4 | 38 | native has "Not syncing since" and the "Built" tooltip; not the served page's "Not updating" and "Catching up" lines or the hosted copy's forms
stepUpDialog.enter-the-passcode-to | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.you-last-entered-it-more-than-15-minutes-ago-you | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.passcode | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.cancel | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.answer | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.escape | pending unowned | - | the hosted phone copy only; no slice or decision names it
stepUpDialog.could-not-reach-the-reader-check-that-this-phone | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.passphrase | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.open | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.opening | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.remember-on-this-device | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.this-copy-is-encrypted | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.enter-the-passphrase-the-laptop-s-sync-uses-it-o | pending unowned | - | the hosted phone copy only; no slice or decision names it
tryIt.loading | pending unowned | - | the hosted phone copy only; no slice or decision names it
askPassphrase.enter | pending unowned | - | the hosted phone copy only; no slice or decision names it
codeBox.copy | pending Q8 | 10 | a code box's Copy has no tooltip
tile.close | pending D2 | 22 | a photo in the bar: native draws a symbol, not "✕"
paintStrip.b | pending D2 | 22 | a photo in the bar: the view puts the tooltip together
pressed.cmd+enter | pending Q9 | 53 | Q9 tasks 1 and 2, not on main yet
dialogCard.plan-from-claude | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.needs-you | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.this-ask-is-on-the-answer-is-sent-there | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.in | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.offered | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.choose-one-or-more | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.something-else | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.your-own-answer-to | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.the-plan | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.plan-file | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.answer-it-on-the-laptop-s-own-page-or-in-the-pan | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.undo | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.in-s-nothing-has-been-answered-yet | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.sending-the-answer | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.send-answers | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.don-t-answer | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.what-should-change-in-the-plan | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.approve-ask-me-before-each-edit | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
dialogCard.keep-planning | pending unowned | - | added to the page by the phone answering work (PR 95): the card for a question or a plan from Claude; no slice or decision names it
replyCard.and-more-in-the-answer-sheet | pending unowned | 24 | the page says "and N more in the reply" when it offers no sheet; the native box always says "in the answer sheet"
paintSide.the-files-this-conversation-names | pending Q10 | 57 | the tooltip of the Files tab of the page's expanded Documents view; the native view has no side panel tabs (the Groups pill's tooltip, "The files this conversation names, grouped by folder", is the same on both)
paintSearch.type-at-least-two-characters | decided Q5B-11 | 28 | the note says "app" where the page says "page" (plan Q5 part B), so the native forms are not the page's; "Type at least two characters." is the same
```
