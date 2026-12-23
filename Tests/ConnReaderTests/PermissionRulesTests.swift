import Testing
import Foundation
@testable import ConnReader

/// Slice Q11's words and places, held to what the web page answers for the same made-up asks (`PermissionParityData`, written by `tools/permission-parity.js`),
/// and the reading of the list.
@Suite("Native reader permissions: the rules") struct PermissionRulesTests {
    struct Page: Decodable {
        struct Held: Decodable { let id: String; let decision: String; let left: Int }
        struct Context: Decodable { var write: Bool?; var held: Held?; var sending: [String]?; var problem: String?; var machines: [MachineStatus]? }
        struct Button: Decodable, Equatable { let kind: String; let label: String; let help: String; let enabled: Bool }
        struct Chip: Decodable, Equatable { let label: String; let help: String }
        struct Field: Decodable, Equatable { let key: String; let text: String; let block: Bool; let code: Bool }
        struct Card: Decodable, Equatable {
            let settled: Bool, away: Bool
            let tag: String, title: String, time: String
            let chip: Chip?
            let `where`: String?
            let fields: [Field]
            let buttons: [Button]
            let say: String
            let problem: Bool
            let note: String?
        }
        struct Case: Decodable { let name: String; let record: String; let context: Context; let card: Card }
        struct Place: Decodable { let turns: [Double?]; let at: Double; let place: Int }
        struct Order: Decodable {
            struct Ask: Decodable { let id: String; let session: String; let at: Double }
            let asks: [Ask]; let ids: [String]; let order: [String]
        }
        struct Blocked: Decodable { let label: String; let open: Bool; let say: String }
        let undoSeconds: Double
        let cases: [Case]
        let places: [Place]
        let orders: [Order]
        let blocked: [Blocked]
    }

    static func page() throws -> Page { try JSONDecoder().decode(Page.self, from: Data(PermissionParityData.json.utf8)) }

    /// The page's data is made in UTC.
    static func utc(_ seconds: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: seconds))
    }

    static func ask(_ json: String) throws -> PermissionAsk { try #require(PermissionAsk(try PermissionJSON.parse(Data(json.utf8)))) }

    static func shown(_ c: PermissionCard) -> Page.Card {
        Page.Card(settled: c.settled, away: c.away, tag: c.tag, title: c.title, time: c.time, chip: c.chip.map { Page.Chip(label: $0.label, help: $0.help) }, where: c.folder,
                  fields: c.fields.map { Page.Field(key: $0.key, text: $0.text, block: $0.block, code: $0.code) },
                  buttons: c.buttons.map { Page.Button(kind: $0.kind, label: $0.label, help: $0.help, enabled: $0.enabled) }, say: c.say, problem: c.problem, note: c.note)
    }

    @Test func everyCardSaysWhatThePagesCardSays() throws {
        let page = try Self.page()
        #expect(!page.cases.isEmpty)
        for c in page.cases {
            let ask = try Self.ask(c.record)
            var context = PermissionContext()
            context.write = c.context.write ?? true
            context.held = c.context.held.map { (id: $0.id, decision: $0.decision, left: $0.left) }
            context.sending = Set(c.context.sending ?? [])
            context.problems = c.context.problem.map { [ask.id: $0] } ?? [:]
            context.machines = c.context.machines ?? []
            context.clock = Self.utc
            #expect(Self.shown(PermissionRules.card(ask, context)) == c.card, "\(c.name)")
        }
    }

    @Test func theUndoWindowPlacesOrderAndBlockedWordsAreThePages() throws {
        let page = try Self.page()
        #expect(PermissionRules.undoSeconds == page.undoSeconds)
        for p in page.places { #expect(PermissionRules.place(p.turns, p.at) == p.place, "at \(p.at)") }
        for o in page.orders {
            let asks = try o.asks.map { try Self.ask("{\"id\":\"\($0.id)\",\"session\":\"\($0.session)\",\"state\":\"open\",\"at\":\($0.at)}") }
            #expect(PermissionRules.asks(asks, of: o.ids).map(\.id) == o.order, "\(o.ids)")
        }
        for b in page.blocked {
            #expect(SendNames.askBlockedReason(b.label, open: b.open) == b.say)
        }
    }

    @Test func theNativeWritesSettingOffShowsTheAskWithNoButtons() throws {
        let ask = try Self.ask(#"{"id":"p1","session":"s","state":"open","tool":"Bash","input":{"command":"ls"}}"#)
        var context = PermissionContext()
        context.writesOn = false
        let card = PermissionRules.card(ask, context)
        #expect(card.buttons.isEmpty && card.say == PermissionRules.writesOffText)
    }

    @Test func anOpenAskGoesAfterTheLastTurnAndAnAnsweredOneAfterTheTurnItCameIn() throws {
        func ask(_ id: String, _ state: String, _ at: Int) throws -> PermissionAsk { try Self.ask("{\"id\":\"\(id)\",\"session\":\"s\",\"state\":\"\(state)\",\"at\":\(at)}") }
        let asks = [try ask("before", "allowed", 50), try ask("between", "denied", 250), try ask("open", "open", 150)]
        let turns: [(uid: String, at: Double?)] = [("a", 100), ("b", 200), ("c", 300)]
        let whole = PermissionRules.placements(asks, turns: turns, whole: true)
        #expect(whole["a"]?.before.map(\.id) == ["before"] && whole["b"]?.after.map(\.id) == ["between"] && whole["c"]?.after.map(\.id) == ["open"])
        // While only the newest turns are in the text, one older than all of them belongs to a turn that is not drawn.
        let newest = PermissionRules.placements(asks, turns: Array(turns.suffix(2)), whole: false)
        #expect(newest["b"]?.before.isEmpty == true && newest["b"]?.after.map(\.id) == ["between"])
        #expect(PermissionRules.placements(asks, turns: [], whole: true).isEmpty)
    }

    @Test func theListKeepsTheOrderOfTheKeysAndWritesValuesAsThePageDoes() throws {
        let v = try PermissionJSON.parse(Data(#"{"b":1.50,"a":{"z":[1,true,null],"y":"q\"u\nv"},"é":"é"}"#.utf8))
        #expect(v.members?.map(\.key) == ["b", "a", "é"])
        #expect(v["a"]?["y"]?.string == "q\"u\nv")
        #expect(v["a"]?.pretty() == "{\n  \"z\": [\n    1,\n    true,\n    null\n  ],\n  \"y\": \"q\\\"u\\nv\"\n}")
        #expect(PermissionValue.array([]).pretty() == "[]" && PermissionValue.object([]).pretty() == "{}")
    }

    @Test func abodyThatIsNotAListIsRefusedAndOneBadRecordIsLeftOut() throws {
        for bad in ["", "{", #"{"status":"ok"}"#, #"{"asks":[1,}"#, String(repeating: "[", count: 400) + String(repeating: "]", count: 400)] {
            #expect(throws: (any Error).self) { try PermissionList.parse(Data(bad.utf8)) }
        }
        let list = try PermissionList.parse(Data(#"{"asks":[{"tool":"Bash"},{"id":"p1","session":"s","state":"open","machine":""}],"write":"yes"}"#.utf8))
        #expect(list.asks.map(\.id) == ["p1"] && list.asks.first?.machine == nil && !list.write)
    }
}
