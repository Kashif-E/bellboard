import Buddies
import SwiftUI

/// The whole window.
public struct BoardView: View {
    let model: BoardModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityReduceMotion) private var calm

    public init(model: BoardModel) { self.model = model }

    public var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model).zIndex(1)
            stage
        }
        .overlay(alignment: .topLeading) { carried }
        .coordinateSpace(.named("board"))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
        .ignoresSafeArea()
        .background { Doorkeeper(model: model).ignoresSafeArea() }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { model.width = $0 }
        .onChange(of: scheme, initial: true) { model.dark(scheme == .dark) }
        .onChange(of: active, initial: true) { model.looking = active }
        .tint(.ink(Ink.ring))
        .alert(model.doubt?.title ?? "", isPresented: Binding(get: { model.doubt != nil }, set: { if !$0 { model.leaveIt() } }), presenting: model.doubt) { doubt in
            Button(doubt.yes, role: .destructive) { model.goAhead(doubt) }
            Button("Keep it running", role: .cancel) { model.leaveIt() }.keyboardShortcut(.defaultAction)
        } message: { Text($0.words) }
    }

    private var stage: some View {
        GeometryReader { area in
            ZStack(alignment: .topLeading) {
                switch model.page {
                case .catchUp: CatchUp(model: model)
                case .start: StartPage(model: model)
                case .resume: ResumePage(model: model)
                case .sessions: sessions(area.size)
                }
                slip
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
            .onChange(of: area.frame(in: .named("board")), initial: true) { model.stage = area.frame(in: .named("board")) }
        }
    }

    // MARK: Panes

    @ViewBuilder private func sessions(_ size: CGSize) -> some View {
        let talk = model.frontTalk
        let review = model.isReviewing ? model.review : nil
        // Too narrow for both, the changes take all of it.
        let beside = size.width >= 760
        let details = model.showsDetails ? talk : nil
        let left = review != nil ? (size.width / 2.35).rounded() : size.width - (details == nil ? 0 : BoardModel.aside)
        let (panes, dividers) = model.arrangement.measure(CGSize(width: left, height: size.height))
        if review == nil || beside {
            ForEach(panes) { pane in
                if let talk = model.talks[pane.id] {
                    Group {
                        if panes.count > 1, Panes.isSmall(pane.frame.size) { GlancePane(model: model, talk: talk, size: pane.frame.size) } else { PaneView(model: model, talk: talk, width: pane.frame.width, height: pane.frame.height) }
                    }
                        .frame(width: pane.frame.width, height: pane.frame.height)
                        .overlay { landing(pane.id) }
                        .offset(x: pane.frame.minX, y: pane.frame.minY)
                }
            }
            ForEach(dividers, id: \.place) { DividerView(model: model, divider: $0) }
        }
        if let review {
            ReviewPane(model: model, review: review, beside: beside)
                .frame(width: beside ? size.width - left : size.width, height: size.height)
                .offset(x: beside ? left : 0)
        }
        if let details {
            Details(model: model, talk: details).frame(width: BoardModel.aside, height: size.height).offset(x: left)
        }
    }

    /// Where a carried session would go in this pane.
    @ViewBuilder private func landing(_ id: SessionID) -> some View {
        if case .pane(id, let zone)? = model.drag?.landing {
            GeometryReader { area in
                let (w, h) = (area.size.width, area.size.height)
                let frame = switch zone {
                case .swap: CGRect(x: 0, y: 0, width: w, height: h)
                case .beside(.left): CGRect(x: 0, y: 0, width: w / 2, height: h)
                case .beside(.right): CGRect(x: w / 2, y: 0, width: w / 2, height: h)
                case .beside(.above): CGRect(x: 0, y: 0, width: w, height: h / 2)
                case .beside(.below): CGRect(x: 0, y: h / 2, width: w, height: h / 2)
                }
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.ink(Ink.ring).opacity(0.13))
                    .strokeBorder(Color.ink(Ink.ring), lineWidth: 1.5)
                    .padding(8)
                    .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                    .animation(calm ? nil : .easeOut(duration: 0.14), value: frame)
            }
            .allowsHitTesting(false)
        }
    }

    /// The session under the pointer.
    @ViewBuilder private var carried: some View {
        if let drag = model.drag, let session = model.talks[drag.id]?.session {
            HStack(spacing: 8) {
                BuddyView(session.buddy, .rest, size: 1, bust: true, still: true)
                Text(session.name).font(.bold14).foregroundStyle(.ink)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .modifier(Lifted(shape: Capsule(), fill: Ink.card))
            .fixedSize()
            .offset(x: drag.at.x + 12, y: drag.at.y + 8)
            .allowsHitTesting(false)
        }
    }

    // MARK: A word, and a way back

    private var slip: some View {
        ZStack {
            if let slip = model.slip {
                HStack(spacing: 4) {
                    Text(slip.words).font(.body14).foregroundStyle(.ink).lineLimit(3).padding(.vertical, 9)
                    if slip.undo != nil {
                        Button { model.undoSlip() } label: { Text("Undo").font(.bold14).foregroundStyle(.ink).padding(.horizontal, 12).frame(height: 32) }.buttonStyle(Quiet(radius: 16))
                    } else {
                        Sign(symbol: "xmark", name: "Close", size: 11, frame: 32, radius: 16) { model.endSlip() }
                    }
                }
                .padding(EdgeInsets(top: 2, leading: 18, bottom: 2, trailing: 4))
                .glassy(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.top, 13).padding(.horizontal, 24)
                .transition(calm ? .opacity : .opacity.combined(with: .offset(y: -10)))
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.18), value: model.slip?.words)
    }
}

extension Panes.Divider {
    fileprivate var place: [Int] { path + [index] }
}

/// The line between two panes. Drag it, or click it twice to share the room evenly.
private struct DividerView: View {
    let model: BoardModel, divider: Panes.Divider
    @State private var over = false

    var body: some View {
        let line = divider.line, thick: CGFloat = 9
        Rectangle().fill(Color.ink(over ? Ink.ring : Ink.line))
            .frame(width: divider.across ? 1 : line.width, height: divider.across ? line.height : 1)
            .frame(width: divider.across ? thick : line.width, height: divider.across ? line.height : thick)
            .contentShape(.rect)
            .onHover { over = $0 }
            .pointerStyle(.frameResize(position: divider.across ? .trailing : .bottom))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("board")).onChanged {
                model.drag(divider, to: divider.across ? $0.location.x - model.stage.minX : $0.location.y - model.stage.minY)
            }.onEnded { _ in model.dropDivider() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.evenOut(divider) })
            .offset(x: divider.across ? line.midX - thick / 2 : line.minX, y: divider.across ? line.minY : line.midY - thick / 2)
            .help("Drag to resize. Double-click to even out.")
            .accessibilityHidden(true)
    }
}
