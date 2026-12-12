import SwiftUI

/// Redraws its content with the take's position: a few times a second while it plays, and
/// whenever it pauses, moves or ends otherwise. Not for views that come and go as the sheet changes
/// height, such as the slim coach: see `TakeStatusText`.
struct TakeTimeline<Content: View>: View {
    /// How often the time and progress move while the take plays.
    static var tick: Double { 0.25 }

    let recorder: RecitationRecordingController
    @ViewBuilder var content: (TimeInterval) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: Self.tick, paused: !recorder.take.isPlaying)) { _ in
            content(recorder.takePosition)
        }
    }
}

/// Where the take stands, in one line that never redraws on a timeline: while the take plays, the
/// clock counts on its own. The slim coach appears and disappears as the sheet changes height, and a
/// timeline view arriving mid-change makes the sheet snap back to its old height while the selection
/// keeps the new one, so it takes this rather than `TakeTimeline`.
struct TakeStatusText: View {
    let recorder: RecitationRecordingController
    let playingPrefix: String

    var body: some View {
        let take = recorder.take
        Group {
            if take.isPlaying {
                let start = Date.now.addingTimeInterval(-recorder.takePosition)
                Text("\(playingPrefix) · \(Text(timerInterval: start...Date.distantFuture, countsDown: false)) / \(TakeTime.label(take.duration))")
            } else {
                Text(TakeTime.summary(take, position: take.position, duration: take.duration, playingPrefix: playingPrefix))
            }
        }
        .monospacedDigit()
    }
}

/// How the take's times read: whole seconds, so the position meets the length at the end.
enum TakeTime {
    static func label(_ time: TimeInterval) -> String {
        Duration.seconds(Int(max(time, 0))).formatted(.time(pattern: .minuteSecond))
    }

    /// "0:41 / 1:52".
    static func progress(_ position: TimeInterval, of duration: TimeInterval) -> String {
        "\(label(position)) / \(label(duration))"
    }

    /// One line on where the take stands, after `playingPrefix` while it plays.
    static func summary(_ take: TakePlayback, position: TimeInterval, duration: TimeInterval, playingPrefix: String) -> String {
        switch take.status {
        case .idle: String(localized: "\(label(duration)) · Not played yet")
        case .playing: "\(playingPrefix) · \(progress(position, of: duration))"
        case .paused: String(localized: "Paused · \(progress(position, of: duration))")
        case .finished: String(localized: "Finished · \(label(duration))")
        }
    }
}

extension TakePlayback.Status {
    /// What the Recite step asks once there's a take to hear back.
    var recitePrompt: String {
        switch self {
        case .idle: String(localized: "Play it back. The text shows while you listen.")
        case .playing: String(localized: "Tap any ayah you slipped on.")
        case .paused: String(localized: "Paused. Tap any ayah you slipped on.")
        case .finished: String(localized: "Play it again, or check how it went.")
        }
    }

    /// What the take's play button does now.
    var playLabel: String {
        switch self {
        case .idle: String(localized: "Play your recitation")
        case .playing: String(localized: "Pause your recitation")
        case .paused: String(localized: "Resume your recitation")
        case .finished: String(localized: "Play your recitation again")
        }
    }
}

/// The take's play and pause, in the gold of the reciter's.
struct TakePlayButton: View {
    let recorder: RecitationRecordingController
    var size: CGFloat = 48

    var body: some View {
        Button { recorder.toggleTake() } label: {
            PlayGlyph(systemName: recorder.take.isPlaying ? "pause.fill" : "play.fill", size: size)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder.take.status.playLabel)
        .accessibilityIdentifier("session.playRecording")
    }
}

/// Back a few seconds, to hear a slip again.
struct TakeBackButton: View {
    let recorder: RecitationRecordingController
    var identifier = "session.recordingBack"

    var body: some View {
        Button { recorder.skipTakeBack() } label: {
            Image(systemName: "gobackward.5").font(.body.weight(.medium)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain).foregroundStyle(Color.bronze)
        .accessibilityLabel("Back 5 seconds")
        .accessibilityIdentifier(identifier)
    }
}
