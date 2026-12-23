# Adding to Conn without changing it

Conn can carry code that is not for everybody: a company's own service, a private tool. Such code is a **part**. A part is only added files, so a copy of this repository with a part merges every update of this one without a conflict, and a build without the part has nothing of it.

## The switch

`CONN_PARTS` names the parts a build has, several with commas. Not set, a build has none.

```
CONN_PARTS=Desk ./build.sh
CONN_PARTS=Desk ./test.sh
```

`Package.swift` reads the variable and leaves out every part folder it does not name. A name that is no part stops the build. `build.sh` writes the names into the app (`Contents/Resources/parts.txt`), which is where Conn reads at launch what it was built with.

**A part built on another part** names it in `tools/parts/<Name>/needs`, one name a line. The needed part then comes along by itself, so `CONN_PARTS=Desk` is enough, and two parts can share code that a build without either does not have.

## The files of a part

Only the first is required. `Desk` stands for the part's name: letters and digits, the same everywhere.

| Path | What |
|---|---|
| `Sources/Conn/Parts/Desk/` | The part's extension class and its views, compiled into the app |
| `Sources/ConnCore/Parts/Desk/` | Its code without a user interface, compiled into ConnCore |
| `Tests/ConnCoreTests/Parts/Desk/` | Its tests, run only with the part |
| `Sources/FakeDeskKit/`, `Sources/FakeDesk/` | A stand-in service for fixtures and tests (a library and its program), built only with the part |
| `tools/parts/Desk/needs` | The parts it is built on |
| `tools/parts/Desk/fixture.sh` | Read by `run.sh --fixture`: starts the stand-in, adds its process to `EXTRA_PIDS` and its options to `ARGS` |
| `tools/parts/Desk/resources/` | Files the part brings into the app, as `Contents/Resources/parts/Desk/` |
| `tools/parts/Desk/resources/bin/conn-WORD` | A command of the part: `conn WORD ...` in a terminal runs it, in a build that has the part |
| `setup/transcript-reader/store/rstore/parts/desk.py` | Its rules for the reader's store (the format is in `parts/__init__.py`), used when `CONN_PARTS` or the store's own `parts` setting names it |

The folders are in the same modules as the code around them, so a part sees what is `internal` there.

## The class

Each part has one subclass of `ConnExtension`, named for the Objective-C runtime `ConnExtension_` and the part's name. A part that shows nothing in the window has an empty one, so a build can say what is in it.

```swift
@objc(ConnExtension_Desk) @MainActor final class DeskExtension: ConnExtension {
    override func start(_ app: AppModel) { ... }
    override var sidebarSection: AnyView? { AnyView(DeskSection()) }
}
```

Conn looks the class of each part up at launch. A build without parts uses the base class, whose hooks do nothing. The part's own files reach the running object with `app.ext.part(DeskExtension.self)`.

**Several parts in one build** share the hooks (`Sources/Conn/Extension/ExtensionGroup.swift`), in the order of their names. Where Conn has room for several, every part gets its place: menus (four at most), status items, Settings sections, sheets, sidebar sections, starred chips, quick switcher rows, Cmd+J, links, options. Where there is room for one, the part it belongs to answers: a Watch column by its key, a link by its rule, the centre by `ownsCentre`. A part that is about to take the centre calls `app.ext.leaveCentre()` first, so another part's view makes room.

`Sources/Conn/Extension/ConnExtension.swift` lists the hooks, each with what it is for: launch options, start and stop, the centre view, the Reader column, the title, the status bar, a menu, Settings, sheets, the sidebar, Cmd+J, the starred row, the quick switcher, Watch columns and links, and its own `--ui-check` steps. Call `changed()` when what the starred row or the agents' header shows has changed.

**When a hook is missing**, add it to `ConnExtension` with a body that does nothing, call it from the shared code, and name it for a place in Conn, never for the part. That change belongs in this repository, not in a copy of it.

## Rules

- A part adds files. It never edits a shared one; that is what keeps merges free of conflicts.
- Shared code, tests, texts and fixtures never name a part.
- Options a part reads are declared in `flags`, so Conn knows them and which of them make a launch a scripted one. Conn ignores the options of a part the build does not have.
- What must be unique starts with the part's name, so two parts never meet: options, ids of chips and rows, keys of Watch columns, preference keys.
- Keys a part gives Watch columns must be told apart from a session id: give the rule to `WatchSetup.allowKeys` in the class's `init`. A remembered column whose key nothing in the build knows is free at the next launch.

## The checks

- `tools/parts-check.sh` builds without parts, with each, with all, and without again, and looks in the app for anything of a part that was not chosen: the names of its types, its files and its stand-in. `tools/parts-check.sh --built` looks at the build that is there.
- `CONN_UI_CHECK_ONLY=parts ./run.sh --fixture --ui-check` asks the running app: a build without parts shows nothing in any place a part can use, and a build with parts found the class of each.
