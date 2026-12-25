import SwiftUI

/// A conversation of any length. Only what can be seen exists as views; the rest is a height, guessed until it was
/// measured once. Whatever changes above or below, the line being read stays where it is.
struct Conversation: NSViewRepresentable {
    let talk: Talk
    let size: CGFloat
    /// What Larger Text adds to the small text.
    let larger: CGFloat
    /// Kept free at the end, for the message box and who stands on it.
    let foot: CGFloat
    let read: ((String?) -> Void)?

    func makeNSView(context: Context) -> ConversationView { ConversationView() }

    func updateNSView(_ view: ConversationView, context: Context) {
        // Read here so that a change of any of these brings us back.
        _ = (talk.items.count, talk.mark, talk.placed, talk.steps)
        view.show(talk, size: size, larger: larger, foot: foot, calm: context.environment.accessibilityReduceMotion, read: read)
    }
}

final class ConversationView: NSScrollView {
    static let widest: CGFloat = 592
    private static let gap: CGFloat = 20, spare: CGFloat = 400

    private final class Page: NSView {
        override var isFlipped: Bool { true }
    }

    /// One row, and its height once it was measured.
    private final class Row: NSHostingView<ItemView> { var height: CGFloat? }

    private struct Height { var stamp: Int, value: CGFloat, measured: Bool }

    private let page = Page()
    private var talk: Talk?
    private var size: CGFloat = 17, larger: CGFloat = 0, foot: CGFloat = 0, column: CGFloat = 0, calm = false
    private var read: ((String?) -> Void)?
    private var heights: [Height] = []
    private var tops: [CGFloat] = []
    private var rows: [Int: Row] = [:]
    private var arranging = false, gliding = false
    private var latest = 0, turnPage = 0
    /// The size everything was last arranged for.
    private var arranged = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = page
        (drawsBackground, hasVerticalScroller, autohidesScrollers, scrollerStyle) = (false, true, true, .overlay)
        (verticalScrollElasticity, automaticallyAdjustsContentInsets) = (.allowed, false)
        scrollerInsets = NSEdgeInsets(top: 64, left: 0, bottom: 8, right: 0)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
        setAccessibilityLabel("Conversation")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ talk: Talk, size: CGFloat, larger: CGFloat, foot: CGFloat, calm: Bool, read: ((String?) -> Void)?) {
        if talk !== self.talk {
            rows.values.forEach { $0.removeFromSuperview() }
            (rows, heights, tops, gliding) = ([:], [], [], false)
            (self.talk, latest, turnPage) = (talk, talk.latest, talk.turnPage)
        }
        if size != self.size || larger != self.larger { heights = [] }
        (self.size, self.larger, self.foot, self.calm, self.read) = (size, larger, foot, calm, read)
        if talk.latest != latest {
            latest = talk.latest
            DispatchQueue.main.async { [weak self] in self?.glide() }
        }
        if talk.turnPage != turnPage {
            turnPage = talk.turnPage
            let pages = CGFloat(talk.pages)
            DispatchQueue.main.async { [weak self] in self.map { $0.move(to: $0.contentView.bounds.minY + pages * ($0.contentView.bounds.height - 180)) } }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        arrange()
    }

    // MARK: Where everything goes

    private func guess(_ item: Item) -> CGFloat {
        let letters = { (text: String, width: CGFloat, size: CGFloat) -> CGFloat in
            let line = max(width / (size * 0.48), 1)
            return text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ceil(CGFloat($1.utf8.count) / line)) }
        }
        return switch item {
        case .you(let text, _): letters(text, column * 0.84 - 32, size) * size * 1.55 + 32
        case .say(let text, _): letters(text, column, size) * size * 1.6
        case .steps(let steps): CGFloat(steps.count) * StepView.tall(larger) - 12
        case .note: 20 + larger
        case .problem(let text): letters(text, column - 28, 14 + larger) * (14 + larger) * 1.5 + 22
        }
    }

    private func bring(_ index: Int, _ talk: Talk) -> Row {
        let view = ItemView(
            item: talk.items[index], index: index, stamp: talk.stamps[index], width: column, size: size, larger: larger, isNew: talk.mark == index,
            open: talk.open(index), talk: talk, read: read)
        if let row = rows[index] {
            if row.rootView != view { row.rootView = view; row.height = nil }
            return row
        }
        let row = Row(rootView: view)
        row.sizingOptions = [.intrinsicContentSize]
        rows[index] = row
        page.addSubview(row)
        return row
    }

    /// A step is opened or closed: its own top stays put, even at the end.
    private func hold(_ talk: Talk) -> Bool {
        guard let index = rows.keys.sorted().first(where: { index in
            guard let row = rows[index], talk.items.indices.contains(index), row.rootView.stamp == talk.stamps[index] else { return false }
            return row.rootView.open != talk.open(index)
        }) else { return false }
        if talk.place == .end { talk.place = .item(index, below: tops[index] - contentView.bounds.minY) }
        return true
    }

    private func arrange() {
        guard !arranging, let talk, contentView.bounds.width > 48, contentView.bounds.height > 0 else { return }
        arranging = true
        defer { arranging = false }
        let view = contentView.bounds.size, width = min(view.width - 48, Self.widest)
        if width != column { (column, heights) = (width, []); rows.values.forEach { $0.height = nil } }

        let held = hold(talk), count = talk.items.count
        if heights.count > count { heights.removeLast(heights.count - count) }
        for at in 0..<count where at >= heights.count || heights[at].stamp != talk.stamps[at] {
            let new = Height(stamp: talk.stamps[at], value: at < heights.count ? heights[at].value : guess(talk.items[at]), measured: false)
            if at < heights.count { heights[at] = new } else { heights.append(new) }
        }
        for index in rows.keys where index >= count { rows.removeValue(forKey: index)?.removeFromSuperview() }

        // Measuring a row can bring others into view, so go round until nothing moves. Measured rows never change again.
        var shown = 0..<0, origin: CGFloat = 0, whole: CGFloat = 0
        for _ in 0..<40 {
            var y: CGFloat = 0
            tops = heights.map { height in defer { y += height.value + Self.gap }; return y }
            let content = max(0, y - Self.gap)
            let head = max(Talk.top, view.height - foot - content)
            for at in tops.indices { tops[at] += head }
            whole = head + content + foot
            origin = switch talk.place {
            case .end: whole - view.height
            case .item(let at, let below): tops.indices.contains(at) ? tops[at] - below : 0
            }
            if gliding { origin = contentView.bounds.minY }
            origin = min(max(origin, 0), max(whole - view.height, 0))
            shown = range(origin - Self.spare, origin + view.height + Self.spare)
            var moved = false
            // The ones in sight first: they decide where the rest go.
            for at in shown {
                let row = bring(at, talk)
                if let known = row.height, heights[at].measured, heights[at].value == known { continue }
                let value = ceil(row.fittingSize.height)
                row.height = value
                moved = moved || value != heights[at].value
                heights[at] = Height(stamp: talk.stamps[at], value: value, measured: true)
            }
            if !moved { break }
        }

        for (index, row) in rows where !shown.contains(index) {
            row.removeFromSuperview()
            rows[index] = nil
        }
        let left = ((view.width - width) / 2).rounded()
        for at in shown { rows[at]?.frame = NSRect(x: left, y: tops[at], width: width, height: heights[at].value) }
        let size = NSSize(width: view.width, height: max(whole, view.height))
        if page.frame.size != size { page.setFrameSize(size) }
        if abs(contentView.bounds.minY - origin) > 0.25 || contentView.bounds.minX != 0 {
            contentView.setBoundsOrigin(NSPoint(x: 0, y: origin))
            reflectScrolledClipView(contentView)
        }
        arranged = view
        if held, origin >= whole - view.height - 12 { set(.end, talk) }
        report(origin, whole - view.height)
    }

    private func range(_ from: CGFloat, _ to: CGFloat) -> Range<Int> {
        guard !tops.isEmpty else { return 0..<0 }
        var (low, high) = (0, tops.count)
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] + heights[middle].value < from { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < tops.count, tops[end] < to { end += 1 }
        return low..<end
    }

    // MARK: Moving

    @objc private func scrolled() {
        guard !arranging, let talk else { return }
        // The window changed size, nobody scrolled: the place stays what it was.
        guard contentView.bounds.size == arranged else { return needsLayout = true }
        let bounds = contentView.bounds, last = page.frame.height - bounds.height
        if !gliding {
            if bounds.minY >= last - 12 { set(.end, talk) } else if let at = range(bounds.minY, bounds.maxY).first {
                set(.item(at, below: tops[at] - max(bounds.minY, 0)), talk)
            }
        }
        // Past either end the page is only stretched; it comes back by itself.
        if bounds.minY >= 0, bounds.minY <= max(last, 0) { arrange() }
    }

    private func set(_ place: Place, _ talk: Talk) { if talk.place != place { talk.place = place } }

    /// What the rest of the pane needs to know about the reading.
    private func report(_ origin: CGFloat, _ last: CGFloat) {
        guard let talk else { return }
        let away = last - origin > 12
        var above: String?
        if origin > 150 {
            let first = range(origin + 64, origin + 65).lowerBound
            above = talk.items[..<min(first, talk.items.count)].last { if case .you(let text, _) = $0 { !text.isEmpty } else { false } }.flatMap {
                if case .you(let text, _) = $0 { text } else { nil }
            }
        }
        guard away != talk.away || above != talk.above else { return }
        // Not in the middle of laying out.
        DispatchQueue.main.async {
            if talk.away != away { talk.away = away }
            if talk.above != above { talk.above = above }
        }
    }

    private func move(to y: CGFloat) {
        contentView.setBoundsOrigin(NSPoint(x: 0, y: min(max(y, 0), max(page.frame.height - contentView.bounds.height, 0))))
        reflectScrolledClipView(contentView)
    }

    /// To the latest. Close by it glides; from far away it starts nearer, so nothing whole rushes past.
    private func glide() {
        guard let talk else { return }
        let last = page.frame.height - contentView.bounds.height, view = contentView.bounds.height
        guard !calm, last - contentView.bounds.minY > 12, window != nil else {
            set(.end, talk)
            needsLayout = true
            return
        }
        if last - contentView.bounds.minY > view * 1.5 { move(to: last - view * 1.5) }
        gliding = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: page.frame.height - view))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.gliding else { return }
                self.gliding = false
                self.talk.map { self.set(.end, $0) }
                self.needsLayout = true
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        gliding = false
        super.scrollWheel(with: event)
    }

    // MARK: For tests

    var shownRows: Int { rows.count }
    func top(of index: Int) -> CGFloat? { tops.indices.contains(index) ? tops[index] - contentView.bounds.minY : nil }
    var bottom: CGFloat { page.frame.height - contentView.bounds.maxY }
    func scroll(by y: CGFloat) { move(to: contentView.bounds.minY + y) }
}
