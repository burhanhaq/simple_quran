import Foundation
import Testing
@testable import Simple_Quran

struct TakePlaybackTests {
    private func take(duration: TimeInterval = 112) -> TakePlayback {
        var take = TakePlayback()
        take.duration = duration
        return take
    }

    @Test @MainActor func nothingIsInProgressUntilTheFirstPlay() {
        var take = take()
        #expect(take.status == .idle)
        #expect(!take.isActive)
        take.play()
        #expect(take.isPlaying)
        #expect(take.isActive)
        #expect(take.position == 0)
    }

    /// The reason for all of this: pausing on a slip and carrying on from the same place.
    @Test @MainActor func pausingHoldsThePlaceAndPlayCarriesOnFromIt() {
        var take = take()
        take.play()
        take.pause(at: 41)
        #expect(take.status == .paused)
        #expect(take.isActive)
        #expect(take.resumePosition == 41)
        take.play()
        #expect(take.isPlaying)
        #expect(take.position == 41)
    }

    @Test @MainActor func aFinishedTakePlaysAgainFromTheBeginning() {
        var take = take()
        take.play()
        take.finish()
        #expect(take.status == .finished)
        #expect(take.isActive)
        #expect(take.position == 112)
        #expect(take.resumePosition == 0)
        take.play()
        #expect(take.position == 0)
    }

    @Test @MainActor func movingKeepsItPlayingOrWaitsWhereItLands() {
        var take = take()
        take.play()
        take.seek(to: 30)
        #expect(take.isPlaying)
        #expect(take.position == 30)

        take.pause(at: 50)
        take.seek(to: 10)
        #expect(take.status == .paused)
        #expect(take.position == 10)

        take.finish()
        take.seek(to: 100)
        #expect(take.status == .paused)
        #expect(take.resumePosition == 100)
    }

    @Test @MainActor func positionsStayInsideTheTake() {
        var take = take()
        take.play()
        take.seek(to: -TakePlayback.skipInterval)
        #expect(take.position == 0)
        take.seek(to: 500)
        #expect(take.position == 112)
        take.pause(at: -3)
        #expect(take.position == 0)
    }

    @Test @MainActor func timesReadInWholeSecondsSoTheEndMeetsTheLength() {
        #expect(TakeTime.label(41.9) == "0:41")
        #expect(TakeTime.progress(23.4, of: 112.7) == "0:23 / 1:52")
        var finished = take(duration: 112.7)
        finished.play()
        finished.finish()
        #expect(TakeTime.summary(finished, position: finished.position, duration: finished.duration, playingPrefix: "")
                == "Finished · 1:52")
        var paused = take()
        paused.play()
        paused.pause(at: 41)
        #expect(TakeTime.summary(paused, position: 41, duration: 112, playingPrefix: "") == "Paused · 0:41 / 1:52")
        var playing = take()
        playing.play()
        #expect(TakeTime.summary(playing, position: 58, duration: 112, playingPrefix: "Al-A'laa 1–8")
                == "Al-A'laa 1–8 · 0:58 / 1:52")
    }

    /// The take holds the mini player from its first play until the reciter starts or it's put away.
    @Test @MainActor func theMiniPlayerFollowsWhicheverVoiceIsInFront() {
        #expect(MiniPlayerSubject.current(takeInFront: true, reciterAyah: 5949) == .take)
        #expect(MiniPlayerSubject.current(takeInFront: true, reciterAyah: nil) == .take)
        #expect(MiniPlayerSubject.current(takeInFront: false, reciterAyah: 5949) == .reciter)
        #expect(MiniPlayerSubject.current(takeInFront: false, reciterAyah: nil) == nil)
    }

    /// Returning from the take's mini player opens the Recite step it was played from.
    @Test @MainActor func aSessionCanOpenOnTheReciteStep() {
        let range = VerseRange.clamped(start: 5949, end: 5956)
        let returning = MemorizeFocus(route: SessionRoute(range: range, step: .recite))
        #expect(returning.step == .recite)
        #expect(returning.hiddenAyahs == Set(range.globalAyahs))
        #expect(MemorizeFocus(route: SessionRoute(range: range)).step == .listen)
        #expect(MemorizeFocus(route: SessionRoute(range: range, kind: .review)).step == .recite)
    }
}
