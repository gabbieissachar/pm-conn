// The phone check's step groups, in the order they run (slice P0's seam). A slice adds a file `Checks/<Slice>.swift` with
// `extension PhoneCheck { func <slice>Steps() async { ... } }` and one line here, in the slice map's order. A step may use `report`, `until`, `wait`,
// `shot`, `line` and `store` of `PhoneCheck` and must not define them again: the phone build compiles every file under `phone/ConnReaderPhone` and
// `Sources/ConnReader` as one module, so a new file here needs no change to the build script.
import Foundation

extension PhoneCheck {
    static let groups: [(name: String, steps: (PhoneCheck) -> () async -> Void)] = [
        ("reading", PhoneCheck.readingSteps),
        ("chrome", PhoneCheck.chromeSteps),
        ("links", PhoneCheck.linksSteps),
        ("long", PhoneCheck.longSteps),
        ("folds", PhoneCheck.foldsSteps),
        ("bar", PhoneCheck.barSteps),
        ("barextras", PhoneCheck.barExtrasSteps),  // D2
        ("files", PhoneCheck.filesSteps),  // D5
        ("asksbox", PhoneCheck.asksBoxSteps),   // C4
        ("header", PhoneCheck.headerSteps),   // C2
        ("marks", PhoneCheck.marksSteps),
        ("sheet", PhoneCheck.sheetSteps),   // D4
        ("writes", PhoneCheck.writesSteps),   // Q1
        ("cards", PhoneCheck.cardsSteps),   // Q3
        ("wakes", PhoneCheck.wakesSteps),   // Q6
        ("search", PhoneCheck.searchSteps),   // Q5 part B
        ("machines", PhoneCheck.machinesSteps),   // multi-machine X1
    ]
}
