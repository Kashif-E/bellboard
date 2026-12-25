import CoreGraphics
import Foundation

/// What was done when, in film seconds and window points. The recording holds the window; this holds the rest.
struct Notes: Codable {
    struct Move: Codable { var at: Double, for_: Double, from: CGPoint, to: CGPoint }
    struct Cap: Codable { var at: Double, until: Double, keys: String, words: String }
    struct Shot: Codable { var at: Double, for_: Double, middle: CGPoint, zoom: Double }
    var moves: [Move] = []
    var presses: [[Double]] = []
    /// When the pointer is on show.
    var shown: [[Double]] = []
    var caps: [Cap] = []
    var shots: [Shot] = []
    /// The window changes all at once here, and the film goes over from one to the other.
    var fades: [Double] = []
    /// Film time of the first recorded frame.
    var start = 0.0
    /// How much later the night begins than the sky's hours say.
    var late = 0.0
}
