import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Slice Q3's geometry, the scan of laid-out fragments into rectangles, and the painter's pixels.
@Suite("Native reader cards: the look") struct CardLookTests {
    @Test func theMetricsArePagesNumbers() {
        let you = CardLook.metrics(.you), mate = CardLook.metrics(.mate), reply = CardLook.metrics(.reply), needs = CardLook.metrics(.replyNeeds)
        // The page's `.input`: margin-top 18, 2.2 rem on the left (Firstmate's and a peer's 1.2 rem on the right), padding 8 11, a 1 px border.
        #expect(you.marginTop == 18 && abs(you.marginLeft - 35.2) < 0.001 && you.marginRight == 0 && you.padX == 11 && you.padY == 8)
        #expect(mate.marginLeft == 0 && abs(mate.marginRight - 19.2) < 0.001 && CardLook.metrics(.peer) == mate)
        // The page's `.reply`: margin 6 on top, padding 9 12, a 1 px border and, while it needs you, a 4 px left border.
        #expect(reply.marginTop == 6 && reply.padX == 12 && reply.padY == 9 && reply.borderLeft == 1 && needs.borderLeft == 4)
        // The words start at the margin, the border and the padding; a paragraph's own indent is what the line fragment padding (12) leaves.
        #expect(abs(you.textLeft - 47.2) < 0.001 && abs(you.indent - 35.2) < 0.001 && you.tail == 0)
        #expect(reply.textLeft == 13 && reply.indent == 1 && reply.tail == 1 && needs.indent == 4)
        #expect(abs(mate.tail - 19.2) < 0.001)
        // The vertical room: the margin (the first paragraph only), the border and the padding.
        #expect(you.firstBefore == 27 && you.lastAfter == 9 && reply.firstBefore == 16 && reply.lastAfter == 10)
    }

    @Test func theColoursAreThePageTokens() {
        #if os(macOS)
        func hex(_ c: PColor, dark: Bool) -> UInt32 {
            var out: UInt32 = 0
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                let s = c.usingColorSpace(.sRGB)!
                out = UInt32((s.redComponent * 255).rounded()) << 16 | UInt32((s.greenComponent * 255).rounded()) << 8 | UInt32((s.blueComponent * 255).rounded())
            }
            return out
        }
        for dark in [false, true] {
            #expect(hex(CardLook.fill(.you), dark: dark) == PageTokens.hex("you-wash", dark: dark))
            #expect(hex(CardLook.fill(.mate), dark: dark) == PageTokens.hex("mate-wash", dark: dark))
            #expect(hex(CardLook.fill(.peer), dark: dark) == PageTokens.hex("wash", dark: dark))
            #expect(hex(CardLook.fill(.reply), dark: dark) == PageTokens.hex("paper", dark: dark))
            #expect(hex(CardLook.borderColor(.reply), dark: dark) == PageTokens.hex("line", dark: dark))
            #expect(hex(CardLook.borderColor(.reply, queued: true), dark: dark) == PageTokens.hex("you", dark: dark))
            #expect(hex(CardLook.edgeColor, dark: dark) == PageTokens.hex("ask-line", dark: dark))
        }
        #endif
    }

    // MARK: The scan

    func frag(_ kind: CardKind, _ y0: CGFloat, _ y1: CGFloat, start: Bool = false) -> CardFragment { CardFragment(code: kind.rawValue | (start ? CardCode.start : 0), minY: y0, maxY: y1) }

    @Test func aGroupIsOneRectangleBelowItsMargin() {
        let g = CardScan.groups([frag(.reply, 100, 140, start: true), frag(.reply, 140, 200), frag(.none, 200, 230)], reachedEnd: false)
        #expect(g.count == 1 && g[0].kind == .reply && g[0].top == 106 && g[0].bottom == 200 && g[0].capTop && g[0].capBottom, "\(g)")
    }

    @Test func twoBubblesInARowAreTwoRectanglesAndTheStartFlagSplitsThem() {
        let g = CardScan.groups([frag(.you, 0, 60, start: true), frag(.you, 60, 90), frag(.you, 90, 150, start: true)], reachedEnd: true)
        #expect(g.count == 2 && g[0].bottom == 90 && g[0].capBottom && g[1].top == 90 + 18 && g[1].bottom == 150 && g[1].capBottom, "\(g)")
    }

    @Test func aGroupOpenAtTheTopHasNoTopCapAndOneOpenAtTheBottomHasNoBottomCap() {
        let top = CardScan.groups([frag(.reply, 0, 40), frag(.reply, 40, 80), frag(.you, 80, 140, start: true)], reachedEnd: false)
        #expect(top.count == 2 && !top[0].capTop && top[0].top == 0 && top[0].capBottom && top[1].capTop && !top[1].capBottom, "\(top)")
        let bottom = CardScan.groups([frag(.reply, 0, 40, start: true), frag(.reply, 40, 80)], reachedEnd: false)
        #expect(bottom.count == 1 && bottom[0].capTop && !bottom[0].capBottom)
    }

    @Test func theEndOfTheDocumentClosesTheLastGroupAndAWakeUpBetweenCardsHasNone() {
        let end = CardScan.groups([frag(.reply, 0, 40, start: true)], reachedEnd: true)
        #expect(end.count == 1 && end[0].capBottom)
        let wake = CardScan.groups([frag(.reply, 0, 40, start: true), frag(.none, 40, 70), frag(.reply, 70, 120, start: true)], reachedEnd: true)
        #expect(wake.count == 2 && wake[0].bottom == 40 && wake[0].capBottom && wake[1].top == 76)
        #expect(CardScan.groups([], reachedEnd: true).isEmpty && CardScan.groups([frag(.none, 0, 10)], reachedEnd: true).isEmpty)
    }

    @Test func aQueuedFlagTravelsWithTheGroup() {
        let g = CardScan.groups([CardFragment(code: CardKind.reply.rawValue | CardCode.start | CardCode.queued, minY: 0, maxY: 50)], reachedEnd: true)
        #expect(g.count == 1 && g[0].queued)
    }

    // MARK: The painter

    #if os(macOS)
    /// A card drawn into a bitmap, 100 by 60 pt at one pixel a point, and its pixels as (r, g, b, a).
    struct Picture {
        let bytes: [UInt8]
        let width: Int
        func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
        }
        func near(_ x: Int, _ y: Int, _ hex: UInt32) -> Bool {
            let p = at(x, y)
            return p.a == 255 && abs(p.r - Int((hex >> 16) & 0xFF)) <= 2 && abs(p.g - Int((hex >> 8) & 0xFF)) <= 2 && abs(p.b - Int(hex & 0xFF)) <= 2
        }
    }

    func draw(_ card: CardRect, dark: Bool) -> Picture {
        let w = 100, h = 60
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)   // the canvas is flipped: y grows downward
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { CardLook.paint(card, in: ctx) }
        }
        return Picture(bytes: data, width: w)
    }

    func card(_ kind: CardKind, queued: Bool = false, capTop: Bool = true, capBottom: Bool = true) -> CardRect {
        CardRect(kind: kind, queued: queued, x: 10, width: 80, top: 10, bottom: 50, capTop: capTop, capBottom: capBottom)
    }

    @Test func aReplyCardIsPaperWithALineBorderAndRoundCorners() {
        for dark in [false, true] {
            let p = draw(card(.reply), dark: dark)
            #expect(p.near(50, 30, PageTokens.hex("paper", dark: dark)!), "fill inside, dark \(dark)")
            #expect(p.near(10, 30, PageTokens.hex("line", dark: dark)!) && p.near(89, 30, PageTokens.hex("line", dark: dark)!) && p.near(50, 10, PageTokens.hex("line", dark: dark)!), "a 1 px border all round, dark \(dark)")
            #expect(p.at(10, 10).a < 40 && p.at(89, 49).a < 40, "the corners are round: the page's 12 px radius leaves the corner pixel clear")
            #expect(p.at(5, 30).a == 0 && p.at(50, 5).a == 0, "nothing outside")
        }
    }

    @Test func aBubbleIsItsWashWithATranslucentBorder() {
        let p = draw(card(.you), dark: false)
        #expect(p.near(50, 30, PageTokens.hex("you-wash", dark: false)!))
        let edge = p.at(10, 30), fill = p.at(50, 30)
        #expect(edge.b > 150 && edge.r < fill.r, "the border is the blue at 30 %: darker than the wash, not the solid blue (\(edge))")
        #expect(draw(card(.mate), dark: false).near(50, 30, PageTokens.hex("mate-wash", dark: false)!) && draw(card(.peer), dark: true).near(50, 30, PageTokens.hex("wash", dark: true)!))
    }

    @Test func aNeedsYouCardHasTheYellowEdgeOnTheLeftOnly() {
        for dark in [false, true] {
            let p = draw(card(.replyNeeds), dark: dark)
            #expect(p.near(11, 30, PageTokens.hex("ask-line", dark: dark)!) && p.near(13, 30, PageTokens.hex("ask-line", dark: dark)!), "4 px of yellow at the left edge, dark \(dark)")
            #expect(p.near(89, 30, PageTokens.hex("line", dark: dark)!), "the right edge is the thin line")
            #expect(p.near(50, 30, PageTokens.hex("paper", dark: dark)!))
        }
    }

    @Test func aQueuedReplyHasABlueBorder() {
        let p = draw(card(.reply, queued: true), dark: false)
        #expect(p.near(89, 30, PageTokens.hex("you", dark: false)!) && p.near(50, 10, PageTokens.hex("you", dark: false)!))
    }

    @Test func anOpenEndHasNoCap() {
        // A group that began above the window: the top row is the fill, there is no border and no curve there.
        let open = draw(card(.reply, capTop: false), dark: false)
        #expect(open.near(50, 10, PageTokens.hex("paper", dark: false)!) && open.near(10, 10, PageTokens.hex("line", dark: false)!), "no top border across; the side border runs through")
        #expect(open.near(50, 49, PageTokens.hex("line", dark: false)!), "the bottom is still capped")
        let both = draw(card(.reply, capTop: false, capBottom: false), dark: false)
        #expect(both.near(50, 10, PageTokens.hex("paper", dark: false)!) && both.near(50, 49, PageTokens.hex("paper", dark: false)!))
    }

    @Test func aPillIsACapsuleAndAPressedOneIsBlue() {
        func pill(_ k: PillKind, dark: Bool = false) -> Picture {
            let w = 100, h = 60
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { raw in
                let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { CardLook.paint(PillRect(kind: k, rect: CGRect(x: 10, y: 20, width: 60, height: 18)), in: ctx) }
            }
            return Picture(bytes: data, width: w)
        }
        let plain = pill(.plain)
        #expect(plain.near(40, 29, PageTokens.hex("paper", dark: false)!) && plain.near(40, 20, PageTokens.hex("line", dark: false)!) && plain.at(10, 20).a < 60, "a paper capsule with a line border and a round end")
        #expect(pill(.pressed).near(40, 29, PageTokens.hex("you-wash", dark: false)!) && pill(.pressed).near(40, 20, PageTokens.hex("you", dark: false)!))
        #expect(pill(.filled).near(40, 29, PageTokens.hex("you", dark: false)!))
        let sheet = pill(.sheet)
        #expect(sheet.near(40, 20, PageTokens.hex("you", dark: false)!) && sheet.at(10, 20).a < 128 && plain.at(10, 20).a < 128, "the sheet button has 8 pt corners")
    }
    #endif
}
