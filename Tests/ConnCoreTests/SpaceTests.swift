// The spacing scale and its lint (`tools/grid-lint.sh`): the scale is on the grid, the Swift rule and the script agree on every value, and the script
// reads what it says it reads and nothing else.
import Testing
import Foundation
import ConnCore

@Suite("The 4 pt spacing grid") struct SpaceTests {
    @Test func theScaleIsFourPointStepsFromFourToThirtyTwoAndOnTheGrid() {
        #expect(Space.scale == [4, 8, 12, 16, 20, 24, 32])
        #expect(Space.scale.allSatisfy { Space.isOnGrid(Double($0)) })
        #expect(Space.xs == 4 && Space.sm == 8 && Space.md == 12 && Space.lg == 16 && Space.xl == 20 && Space.xxl == 24 && Space.xxxl == 32)
    }

    @Test func zeroOneTwoAndMultiplesOfFourAreOnTheGridAndNothingElseIs() {
        for v in [0.0, 1, 2, 4, 8, 12, 16, 20, 24, 28, 32, 48, 1500, 920] { #expect(Space.isOnGrid(v), "\(v)") }
        for v in [0.5, 1.5, 2.5, 3, 5, 6, 7, 9, 10, 11, 14, 18, 30, 90] { #expect(!Space.isOnGrid(v), "\(v)") }
    }

    @Test func theNearestValueTiesGoDownFromFourUpAndUpBelowFour() {
        let expected: [(Double, Double)] = [(0.5, 1), (1.5, 2), (2.5, 2), (3, 4), (5, 4), (6, 4), (7, 8), (9, 8), (10, 8), (11, 12), (14, 12), (18, 16), (30, 28), (90, 88)]
        for (v, n) in expected { #expect(Space.nearest(v) == n, "\(v) -> \(Space.nearest(v)), expected \(n)") }
        for v in [0.0, 1, 2, 4, 8, 12] { #expect(Space.nearest(v) == v) }
    }
}

@Suite("The 4 pt spacing grid: the lint script") @BlockingTests struct GridLintTests {
    private static var script: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tools/grid-lint.sh")
    }

    private func run(_ args: [String]) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = Self.script
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin"]
        let o = Pipe()
        p.standardOutput = o; p.standardError = o
        try p.run(); p.waitUntilExit()
        return (p.terminationStatus, String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    }

    private func folder(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conn-grid-lint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        return root
    }

    private let sample = """
    VStack(spacing: 6) { Text("x").padding(.horizontal, 10).padding(.vertical, 5) }
    HStack(spacing: 8) { Image("a").frame(width: 28, height: 30) }
    Text("y").padding(.leading, indent ? 8 : 14)
    Text("z").padding(.top, 2).padding(3).padding(0.5)
    RoundedRectangle(cornerRadius: 9).offset(x: 3, y: 4).position(x: 5, y: 8)
    Text("padding(9) and spacing: 11 in a string").padding(12) // .padding(7) in a comment
    Spacer().frame(minWidth: 5, maxHeight: 7).padding(Space.sm).font(.system(size: 13))
    """

    @Test func itReadsPaddingSpacingWidthHeightCornerRadiusOffsetAndPositionAndNothingElse() throws {
        let dir = try folder(["Sample.swift": sample])
        let r = try run([dir.path])
        #expect(r.status == 0)
        let lines = r.out.split(separator: "\n").map(String.init).filter { $0.contains(": ") && $0.contains("(nearest") }.map { $0.replacingOccurrences(of: dir.path + "/", with: "") }
        // Per line, the parenthesised kinds (padding, offset, position) come before the keyword kinds (spacing, width, height, cornerRadius).
        #expect(lines == [
            "Sample.swift:1: padding 10 (nearest 8)",
            "Sample.swift:1: padding 5 (nearest 4)",
            "Sample.swift:1: spacing 6 (nearest 4)",
            "Sample.swift:2: height 30 (nearest 28)",
            "Sample.swift:3: padding 14 (nearest 12)",
            "Sample.swift:4: padding 3 (nearest 4)",
            "Sample.swift:4: padding 0.5 (nearest 1)",
            "Sample.swift:5: offset 3 (nearest 4)",
            "Sample.swift:5: position 5 (nearest 4)",
            "Sample.swift:5: cornerRadius 9 (nearest 8)",
        ], "got:\n\(r.out)")
        #expect(r.out.contains("padding") && r.out.contains("total"))
    }

    @Test func itsNearestAgreesWithTheSwiftRuleForEveryValueOffTheGrid() throws {
        let values = [0.5, 1.5, 2.5, 3, 5, 6, 7, 9, 10, 11, 13, 14, 15, 18, 22, 26, 30, 90]
        let dir = try folder(["V.swift": values.map { "Text(\"v\").padding(\(String(format: "%g", $0)))" }.joined(separator: "\n")])
        let r = try run([dir.path])
        for v in values {
            let n = Space.nearest(v)
            #expect(r.out.contains("padding \(String(format: "%g", v)) (nearest \(String(format: "%g", n)))"), "\(v) expected nearest \(n); output:\n\(r.out)")
        }
    }

    @Test func aFileOnTheGridIsCleanAndStrictOnlyFailsWhenSomethingIsOff() throws {
        let clean = try folder(["Clean.swift": "Text(\"a\").padding(.horizontal, 12).padding(.vertical, 4)\nHStack(spacing: 0) { }\n"])
        #expect(try run(["--strict", clean.path]).status == 0)
        let dirty = try folder(["Dirty.swift": "Text(\"a\").padding(10)\n"])
        #expect(try run([dirty.path]).status == 0)           // advisory
        #expect(try run(["--strict", dirty.path]).status == 1)
        #expect(try run(["--summary", dirty.path]).out.contains("(nearest") == false)
    }

    @Test func theChecksThePaneDrawingAndCaptureHelpersAreNotRead() throws {
        let off = "Text(\"a\").padding(10)\n"
        let dir = try folder(["Chrome.swift": off, "ThingCheck.swift": off, "GridTerminalView.swift": off, "Capture.swift": off, "Diagnostics.swift": off, "main.swift": off])
        let r = try run([dir.path])
        #expect(r.out.contains("Chrome.swift:1: padding 10") && !r.out.contains("ThingCheck") && !r.out.contains("GridTerminalView") && !r.out.contains("Capture.swift") && !r.out.contains("Diagnostics") && !r.out.contains("main.swift"))
    }

    @Test func aMissingPathAndAnUnknownOptionAreRefused() throws {
        #expect(try run(["/nonexistent/nowhere"]).status == 2)
        #expect(try run(["--fix"]).status == 2)
    }
}
