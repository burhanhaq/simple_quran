import Foundation

/// Hearing the latest take back. Nothing is in progress until it first plays; from then the take
/// keeps its place through pauses, and the text stays in view, so the user can stop on a slip, look,
/// and carry on. Recording again or moving on puts it away.
nonisolated struct TakePlayback: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        /// Not heard back yet, or put away.
        case idle
        case playing
        case paused
        /// Played to the end. Play starts it again from the beginning.
        case finished
    }

    /// How far one tap on "back" goes.
    static let skipInterval: TimeInterval = 5

    private(set) var status: Status = .idle
    /// Where it paused, was moved to, or ended. While it plays, the player's clock runs ahead of this.
    private(set) var position: TimeInterval = 0
    /// The take's length, once its player is loaded.
    var duration: TimeInterval = 0

    /// From the first play until the take is put away. The text stays in view for all of it.
    var isActive: Bool { status != .idle }

    var isPlaying: Bool { status == .playing }

    /// Where Play starts: where it paused or was moved to, or the beginning once it finished.
    var resumePosition: TimeInterval { status == .finished ? 0 : position }

    mutating func play() {
        position = resumePosition
        status = .playing
    }

    mutating func pause(at time: TimeInterval) {
        position = clamped(time)
        status = .paused
    }

    mutating func finish() {
        position = duration
        status = .finished
    }

    /// Moving keeps it playing if it was; otherwise it waits, paused, at the new place.
    mutating func seek(to time: TimeInterval) {
        position = clamped(time)
        if status != .playing { status = .paused }
    }

    private func clamped(_ time: TimeInterval) -> TimeInterval {
        min(max(time, 0), max(duration, 0))
    }
}
