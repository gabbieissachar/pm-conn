// The area that holds the embedded Herdr client's terminal view (ROADMAP N5, the window-sized fleet).
//
// Herdr gives every agent of a session the size of its one client, so the terminal size of this view is the terminal size of the whole fleet, and SwiftTerm sends a new pty size on
// every frame change. A window drag would then resize every agent dozens of times. The host instead keeps the terminal view at its last committed grid while the area changes
// (the rules are `ClientFleetFit` and `ClientFitDebounce` in ConnCore) and commits the new grid once, after the area has been quiet. The view is pinned to the top left, clipped
// when the area shrank meanwhile, and left on the theme's background when the area is larger than the grid. Under the 65-column guard the view keeps its grid and `onFit` says why.
import AppKit
import ConnCore

@MainActor
public final class ClientScreenHost: NSView {
    private weak var controller: FallbackTerminalController?
    /// The fit rules and their state; replaced by a test that wants other delays.
    public var debounce: ClientFitDebounce
    /// The latest fit of the area (a grid, or why there is none); nil before the first layout.
    public private(set) var fit: ClientFleetFit.Fit?
    /// Called whenever the latest fit changes: the pane shows a notice for a fit that is not a grid.
    public var onFit: ((ClientFleetFit.Fit) -> Void)?
    /// How many times the grid was committed to the client (a test and lab hook).
    public private(set) var commits = 0
    /// A test hook: the time the rules see.
    var clock: () -> Date = Date.init
    private var timer: Timer?
    /// True once a real layout has given the host its area (the frame it starts with is a placeholder).
    private var sized = false

    public init(controller: FallbackTerminalController, debounce: ClientFitDebounce = ClientFitDebounce(delay: 0.25, maxWait: 2)) {
        self.controller = controller
        self.debounce = debounce
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        wantsLayer = true
        layer?.masksToBounds = true
        controller.view.removeFromSuperview()
        controller.view.frame.origin = .zero
        addSubview(controller.view)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Top left is the origin, so a grid that is smaller or larger than the area stays against the top left corner.
    public override var isFlipped: Bool { true }

    /// A new size is a new area: SwiftUI sets the frame, so this is where a window drag arrives, one call per step.
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, newSize.height > 0 { sized = true }
        areaChanged()
    }

    /// The host comes back into a window (the lens showing again) at the size it already has: fit it again.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { areaChanged() }
    }

    public override func layout() {
        super.layout()
        applyTheme()
    }

    /// The background behind and around the terminal view is the terminal's own (the theme is set when the client starts, after the host exists).
    public func applyTheme() {
        layer?.backgroundColor = controller?.view.nativeBackgroundColor.cgColor
    }

    /// A client is about to start: size the view to the area's grid first, so it starts at the fleet's size and the fleet sees one size, not the placeholder's and then the fit.
    /// Does nothing unless the host is in a window with a real layout (a host that left its window keeps the size it had, which may be stale): the client then starts at the view's
    /// last grid, and a later layout fits it.
    public func prepareForStart() {
        guard sized, window != nil, case .grid(let g)? = currentFit() else { return }
        debounce.reset()
        _ = debounce.fitNow(g, at: clock())
        commit(g)
    }

    deinit { timer?.invalidate() }

    // MARK: the fit

    /// The grid the area holds at the client's cell size, or why it holds none.
    func currentFit() -> ClientFleetFit.Fit? {
        guard let c = controller, bounds.width > 0, bounds.height > 0, let m = c.gridMetrics() else { return nil }
        return ClientFleetFit.fit(areaWidth: bounds.width - m.extraWidth, areaHeight: bounds.height, cellWidth: m.cellWidth, cellHeight: m.cellHeight)
    }

    /// The area changed (a layout pass): work out the grid and hand it to the debounce.
    public func areaChanged() {
        guard let c = controller, let f = currentFit() else { return }
        if f != fit { fit = f; onFit?(f) }
        switch f {
        case .grid(let g):
            // With no client running there is no fleet to protect: the view takes the new grid at once, and the next client starts on it.
            if !c.running { debounce.reset() }
            perform(debounce.observe(g, at: clock()))
        case .tooNarrow, .tooShort:
            // Never under the guard: the view keeps its grid. With none committed yet it takes the smallest grid Herdr draws its desktop screen on.
            if debounce.committed == nil, let m = c.gridMetrics() {
                let rows = max(ClientFleetFit.minimumRows, Int(((bounds.height + 0.5) / m.cellHeight).rounded(.down)))
                if let g = debounce.fitNow(ClientGrid(cols: ClientFleetFit.minimumColumns, rows: rows), at: clock()) { commit(g) }
            }
        }
    }

    private func perform(_ action: ClientFitDebounce.Action) {
        switch action {
        case .none: break
        case .apply(let g): timer?.invalidate(); timer = nil; commit(g)
        case .wait(let until):
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: max(0.01, until.timeIntervalSince(clock())), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.timerFired() }
            }
        }
    }

    private func timerFired() {
        timer = nil
        perform(debounce.tick(at: clock()))
    }

    private func commit(_ g: ClientGrid) {
        guard let c = controller else { return }
        if c.grid != g { commits += 1 }
        c.setGrid(g)
        c.view.frame.origin = .zero
    }

    /// Fit Fleet to Window: the area's grid now, without waiting for the debounce (a drag that has not gone quiet, or a window that was too narrow a moment ago). Lab run A (check 2):
    /// a second Herdr client sizes only the pane it shows, and neither sending the same size again nor a one-column nudge takes that pane back, so there is no re-assert here;
    /// the other client has to leave. Returns the grid, or nil when the area is too small for one.
    @discardableResult
    public func fitNow() -> ClientGrid? {
        guard case .grid(let g)? = currentFit() else { return nil }
        timer?.invalidate(); timer = nil
        _ = debounce.fitNow(g, at: clock())
        commit(g)
        return g
    }
}
