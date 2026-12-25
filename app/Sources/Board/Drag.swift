import CoreGraphics

/// A session being carried across the board.
struct Drag: Equatable {
    enum Landing: Equatable {
        case pane(SessionID, Panes.Zone)
        /// Between sessions in the sidebar: above this one, or last.
        case row(before: SessionID?)
    }

    let id: SessionID
    var at: CGPoint
    var landing: Landing?
}

extension BoardModel {
    /// `at` is on the whole board; the views keep `stage` and `rowFrames` in the same measure.
    func carry(_ id: SessionID, to at: CGPoint) {
        guard !calledOff else { return }
        drag = Drag(id: id, at: at, landing: landing(id, at))
    }

    func drop() {
        defer { (drag, calledOff) = (nil, false) }
        guard let drag else { return }
        switch drag.landing {
        case .pane(let target, .beside(let side)): place(drag.id, side, of: target)
        case .pane(let target, .swap): swap(target, for: drag.id)
        case .row(let before): move(drag.id, before: before)
        case nil: break
        }
    }

    private func landing(_ id: SessionID, _ at: CGPoint) -> Drag.Landing? {
        if stage.contains(at) {
            guard page == .sessions, roomy, !isReviewing else { return nil }
            let point = CGPoint(x: at.x - stage.minX, y: at.y - stage.minY)
            guard let pane = arrangement.measure(stage.size).panes.first(where: { $0.frame.contains(point) }), pane.id != id else { return nil }
            let zone = Panes.Zone(u: (point.x - pane.frame.minX) / pane.frame.width, v: (point.y - pane.frame.minY) / pane.frame.height)
            // Half of a small pane would say nothing.
            if case .beside(let side) = zone, !Panes.splits(pane.frame.size, side) { return .pane(pane.id, .swap) }
            return .pane(pane.id, zone)
        }
        let rows = order.compactMap { id in rowFrames[id].map { (id, $0) } }
        guard !searching, let first = rows.first?.1, first.minX...first.maxX ~= at.x else { return nil }
        let next = rows.first { at.y < $0.1.midY }?.0
        // Where it already is, nothing would move.
        guard next != id, let own = order.firstIndex(of: id), order.indices.contains(own + 1) ? next != order[own + 1] : next != nil else { return nil }
        return .row(before: next)
    }
}
