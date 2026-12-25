import os
import SwiftUI

/// One character. `size` is points for each pixel: 24 across, 28 down, or 20 down for a bust.
public struct BuddyView: View {
    let buddy: Buddy, act: Act, size: CGFloat, bust: Bool, still: Bool, closed: Bool

    /// - bust: head and shoulders, for lists.
    /// - still: moves only when `act` changes to something worth a look.
    /// - closed: an outline under the feet, for standing on nothing.
    public init(_ buddy: Buddy, _ act: Act, size: CGFloat = 3, bust: Bool = false, still: Bool = false, closed: Bool = false) {
        (self.buddy, self.act, self.size, self.bust, self.still, self.closed) = (buddy, act, size, bust, still, closed)
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var tick = Self.held
    /// The act this one last began. What began out of sight still plays when it comes into view.
    @State private var begun: Act?
    @State private var owed = false
    @State private var scrolledIn = true

    /// Everyone's eyes are open and both hands are up.
    private static let held = 1

    private struct Moment: Equatable { let act: Act, motion: Motion, moving: Bool }

    public var body: some View {
        let motion = Motion(act, still: still)
        let moment = Moment(act: act, motion: motion, moving: motion != .never && !calm && scrolledIn && Sight.shared.clear)
        picture
            .frame(width: CGFloat(Pixels.width) * size, height: CGFloat(bust ? Pose.bustRows : Pose.rows) * size)
            .opacity(act == .sleep ? 0.72 : 1)
            .accessibilityElement()
            .accessibilityLabel(Self.label(buddy, act))
            .accessibilityAddTraits(.isImage)
            .onScrollVisibilityChange(threshold: 0.01) { scrolledIn = $0 }
            .task(id: moment) { await play(moment) }
    }

    @ViewBuilder private var picture: some View {
        let pose = Pose(
            buddy: buddy, act: act, tick: act == .sleep ? 0 : tick, bust: bust, closed: closed, dark: scheme == .dark,
            zoom: max(Int((size * scale).rounded(.up)), 1))
        if let picture = pose.picture {
            Image(decorative: picture, scale: 1).interpolation(.none).resizable()
        } else {
            Color.clear
        }
    }

    private func play(_ moment: Moment) async {
        if tick != Self.held { tick = Self.held }
        if begun != moment.act {
            begun = moment.act
            owed = moment.motion == .once
        }
        guard moment.moving else { return }
        do {
            switch moment.motion {
            case .once where owed:
                owed = false
                for _ in 0..<Motion.beats {
                    try await Task.sleep(for: Motion.beat)
                    tick += 1
                }
            case .now:
                while true {
                    try await Task.sleep(for: Motion.glance, tolerance: .milliseconds(400))
                    // Back to the start after a full round, so the pictures stay few.
                    tick = tick % 4 + 1
                }
            case .once, .never: break
            }
        } catch is CancellationError {
            // Something changed, and the next moment has begun.
            return
        } catch {
            Logger(subsystem: "app.bellboard.Bellboard", category: "buddies").error("moving a buddy failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    static func label(_ buddy: Buddy, _ act: Act) -> String {
        let doing = switch act {
        case .rest: "resting"
        case .work: "working"
        case .wave: "waving, needs you"
        case .cheer: "finished"
        case .sad: "stopped, something failed"
        case .listen: "listening"
        case .sleep: "asleep"
        }
        return "\(buddy.rawValue), \(doing)"
    }
}
