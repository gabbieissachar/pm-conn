// swift-tools-version:5.9
// Conn builds with the Command Line Tools and SwiftPM only (no Xcode). `./build.sh` wraps this into build/Conn.app.
//
// Optional parts (README "Optional parts", docs/EXTENDING.md). A part is a folder `Parts/<Name>` inside a target below, and it is left out of every build unless the environment variable
// CONN_PARTS names it (several with commas): `CONN_PARTS=Name ./build.sh`. A part that is built on another names it in `tools/parts/<Name>/needs`, one a line, and it comes along. Nothing here
// names a part: the folders say which there are.
import Foundation
import PackageDescription

func names(_ text: String) -> [String] { text.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
func needs(_ part: String) -> [String] { names((try? String(contentsOfFile: Context.packageDirectory + "/tools/parts/" + part + "/needs", encoding: .utf8)) ?? "") }

var wanted = Set<String>(), look = names(Context.environment["CONN_PARTS"] ?? "")
while let part = look.popLast() { if wanted.insert(part).inserted { look += needs(part) } }
let partsWanted = wanted.sorted()

func entries(_ folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: Context.packageDirectory + "/" + folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

/// The part folders of a target that this build leaves out.
func leftOut(_ target: String) -> [String] { entries(target + "/Parts").filter { !partsWanted.contains($0) }.map { "Parts/" + $0 } }

let partsThere = Set(["Sources/Conn", "Sources/ConnCore"].flatMap { entries($0 + "/Parts") })
for name in partsWanted where !partsThere.contains(name) {
    fatalError("CONN_PARTS (or the needs of a part) names '\(name)', and there is no such part. Parts here: \(partsThere.isEmpty ? "none" : partsThere.sorted().joined(separator: ", "))")
}

/// A part may bring a stand-in service for fixtures and tests: `Sources/Fake<Name>Kit` (a library) and `Sources/Fake<Name>` (its program).
let standIns = partsWanted.filter { !entries("Sources/Fake\($0)Kit").isEmpty && !entries("Sources/Fake\($0)").isEmpty }
let standInKits: [Target.Dependency] = standIns.map { .target(name: "Fake\($0)Kit") }

let package = Package(
    name: "Conn",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ConnCore", targets: ["ConnCore"]),
        .library(name: "ConnReader", targets: ["ConnReader"]),
        .library(name: "ConnDictation", targets: ["ConnDictation"]),
        .executable(name: "Conn", targets: ["Conn"]),
    ],
    dependencies: [],
    targets: [
        // Everything that is not UI: Herdr protocol client, models, terminal protocol, grid decoder, editor documents.
        .target(name: "ConnCore", exclude: leftOut("Sources/ConnCore")),
        // The native reader (ROADMAP L2): one TextKit 2 text view per conversation in SwiftUI, shared by the Mac app and the iPhone app
        // (`phone/`, built by tools/phone/build.sh with swiftc). Its only dependency is ConnDictation (the bar's dictation rules speak the engine's wire types), which also compiles for iOS; AppKit and UIKit differ in
        // branches. The package names no iOS platform: with one, the vendored SwiftTerm stops building for the Mac.
        .target(name: "ConnReader", dependencies: ["ConnDictation"]),
        // Dictation (ROADMAP L66): the engine behind the reader's message box and, later, the native reader's. Foundation, AVFoundation, Speech, FoundationModels and Security only: no AppKit, UIKit or WebKit,
        // no web-page specifics, no dependency, so it also compiles for iOS with swiftc. The macOS 26 types sit in gated internals, so the public API is the same on macOS 14.
        .target(name: "ConnDictation"),
        // SwiftTerm upstream (migueldeicaza/SwiftTerm v1.99.2), pinned by tools/deps.lock, fetched into .deps/ by
        // tools/fetch-deps.sh and compiled here as a plain target (see tools/fetch-deps.sh for why it is not a SwiftPM
        // dependency). Decision B2: the terminal engine lives behind ConnCore's TerminalEngine protocol, so only
        // ConnTerminal names it.
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTermVendored",
            exclude: ["Upstream/Mac/README.md", "Upstream/Apple/Metal/Shaders.metal"]
        ),
        // SwiftTerm adapters (engine + AppKit view) behind ConnCore's terminal protocol.
        .target(name: "ConnTerminal", dependencies: ["ConnCore", "SwiftTerm"]),
        // The Mac app.
        .executableTarget(name: "Conn", dependencies: ["ConnCore", "ConnDictation", "ConnReader", "ConnTerminal", "SwiftTerm"], exclude: leftOut("Sources/Conn")),
        // A stand-in Herdr (JSON socket server, pane stream, `herdr` CLI subset) for fixtures, tests and measurements.
        // A real Herdr lab session needs a running `default` session (the lab helper's tripwire), so everything that writes to a pane runs against this; the key path also has a lab-only proof (tools/herdr-key-lab).
        .target(name: "FakeHerdrKit", dependencies: ["ConnCore"]),
        .executableTarget(name: "FakeHerdr", dependencies: ["FakeHerdrKit", "ConnCore"]),
        // The Herdr stream test (decision D2): latency, reconnect, CPU, compatibility.
        .executableTarget(name: "ConnStreamTest", dependencies: ["ConnCore"]),
        // Fixtures/ holds recorded Herdr traffic (ROADMAP L20): data the tests read by path, not resources of the target.
        .testTarget(name: "ConnCoreTests", dependencies: ["ConnCore", "FakeHerdrKit"] + standInKits, exclude: ["Fixtures"] + leftOut("Tests/ConnCoreTests")),
        .testTarget(name: "ConnTerminalTests", dependencies: ["ConnCore", "ConnTerminal"]),
        .testTarget(name: "ConnReaderTests", dependencies: ["ConnReader", "ConnDictation"]),
        .testTarget(name: "ConnDictationTests", dependencies: ["ConnDictation", "ConnCore"]),
        // What the app itself draws and measures, hosted without a window (the plan usage item of the title bar).
        .testTarget(name: "ConnTests", dependencies: ["Conn", "ConnCore", "ConnReader"]),
    ]
)

for part in standIns {
    package.targets.append(.target(name: "Fake\(part)Kit", dependencies: ["ConnCore"]))
    package.targets.append(.executableTarget(name: "Fake\(part)", dependencies: [.target(name: "Fake\(part)Kit")]))
}
