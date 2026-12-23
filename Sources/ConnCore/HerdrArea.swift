// The toolbar's one button for the Herdr area. The middle of the window is either the Herdr client (Herdr's own screen, one session) or Watch
// (several conversations side by side), and the two used to have a button each: a "Herdr client" segment of the View picker and a Watch toggle
// beside it. They are one button now, and a click switches between the two. The Agent view (behind its flag) and the Editor keep a button of
// their own. This file is the rule only, as plain values, so unit tests cover it without a window: the app supplies the facts (the centre
// view, whether Watch is on, and which of the two the area was last in) and does what `press` says.
import Foundation

/// The two ways the Herdr area shows the sessions.
public enum HerdrAreaView: String, CaseIterable, Sendable {
    case client = "Herdr client", watch = "Watch"

    /// The icon of the view: the one the button wears while the area is in it.
    public var symbol: String {
        switch self {
        case .client: return CenterMode.herdr.symbol
        case .watch: return "rectangle.split.3x1"
        }
    }

    public var other: HerdrAreaView { self == .client ? .watch : .client }

    /// The key that shows it, as the Layout menu writes it: Layout > Herdr client is Opt+Cmd+1, Layout > Watch Several Sessions is Shift+Cmd+W.
    public var shortcut: String { self == .client ? CenterMode.herdr.shortcut : "⇧⌘W" }

    /// What the view is called when the button says where the window is.
    public var title: String { self == .client ? "Herdr client view" : "Watch view" }

    /// What the view is called when the button says where a click goes.
    fileprivate var destination: String { self == .client ? "the Herdr client view" : "Watch, several sessions side by side" }
}

/// What a click on the button does, for the app to carry out.
public enum HerdrAreaPress: Equatable, Sendable {
    /// Show the Herdr client view (which also leaves Watch).
    case showClient
    /// Turn Watch on.
    case showWatch
}

public struct HerdrAreaSwitch: Equatable, Sendable {
    /// The centre view the window is on (Watch, when it is on, stands over it).
    public var mode: CenterMode
    public var watchOn: Bool
    /// Which of the two the Herdr area was last in: what a click on the button shows when the window is on the Agent view or the Editor.
    public var remembered: HerdrAreaView

    public init(mode: CenterMode, watchOn: Bool, remembered: HerdrAreaView) {
        self.mode = mode; self.watchOn = watchOn; self.remembered = remembered
    }

    /// The view the Herdr area is showing now: Watch while it is on (over any centre view), else the Herdr client when that is the centre
    /// view, else nil (the window is on the Agent view or the Editor).
    public var showing: HerdrAreaView? {
        if watchOn { return .watch }
        return mode == .herdr ? .client : nil
    }

    public var isShowing: Bool { showing != nil }

    /// The view the button stands for. While the area is showing it is the view the window is in, and the icon says so; otherwise it is the
    /// one a click shows (the view the area was last in), as an unpressed button always says what it opens.
    public var view: HerdrAreaView { showing ?? remembered }

    public var symbol: String { view.symbol }

    /// The view a click shows: the other one while the area is showing, else the view the area was last in.
    public var target: HerdrAreaView { isShowing ? view.other : remembered }

    public var press: HerdrAreaPress { target == .client ? .showClient : .showWatch }

    /// Which button reads as pressed. The Herdr area's button is pressed while Watch or the Herdr client is showing; the others only while their
    /// own view is, so with Watch on over the Editor the Editor's button is not pressed.
    public func shows(_ centre: CenterMode) -> Bool {
        centre == .herdr ? isShowing : (!watchOn && mode == centre)
    }

    /// The tooltip: where the window is, and what a click switches to.
    public var tooltip: String {
        let here = showing?.title ?? "\(mode.rawValue) view"
        return "\(here). Click to switch to \(target.destination) (\(target.shortcut))"
    }

    /// The tooltip is the accessibility label as well, so a screen reader hears the same two facts.
    public var accessibilityLabel: String { tooltip }

    /// Which of the two the area was last in, after the window or Watch changed. Turning Watch on or showing the Herdr client sets it; going to
    /// the Agent view or the Editor leaves it, so the button takes the window back to what it was in.
    public static func remembered(previous: HerdrAreaView, mode: CenterMode, watchOn: Bool) -> HerdrAreaView {
        if watchOn { return .watch }
        return mode == .herdr ? .client : previous
    }
}
