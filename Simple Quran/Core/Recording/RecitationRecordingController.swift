import AVFoundation
import Foundation
import OSLog
import SwiftData

enum RecordingPhase: Equatable {
    case idle
    /// The mic button turns into the stop button before recording begins, so the start is visible.
    case starting
    case recording
    case finishing
    case comparing
}

@MainActor
@Observable
final class RecitationRecordingController: NSObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    private let logger = Log.recording
    private var recorder: AVAudioRecorder?
    /// Plays the latest take back. Kept between plays so a pause holds its place.
    private var takePlayer: AVAudioPlayer?
    private var context: ModelContext?
    /// Long enough for the start animation to finish before the first word is recorded.
    static let startDelay: Duration = .milliseconds(600)
    private var startToken: UUID?
    private var pendingRecording: (id: UUID, collectionID: UUID, url: URL)?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    var phase: RecordingPhase = .idle
    var userMessage: UserFacingMessage?
    private var latestURL: URL? {
        didSet { latestDuration = latestURL.flatMap { try? AVAudioPlayer(contentsOf: $0).duration } }
    }
    /// Hearing the latest take back.
    private(set) var take = TakePlayback()
    /// Whether the take, rather than the reciter, is what the mini player shows and controls.
    /// It is from the take's first play until the reciter starts or the take is put away.
    private(set) var isTakeInFront = false
    /// The passage the take belongs to, for the mini player.
    private(set) var takeTitle = ""
    /// Called before the take plays, so the reciter stops first.
    @ObservationIgnored var onWillPlayTake: (() -> Void)?
    /// When the current recording began, for the running timer.
    private(set) var recordingStartedAt: Date?
    /// How long the latest recording is.
    private(set) var latestDuration: TimeInterval?

    /// Whether the selected practice collection has a playable recording.
    var hasRecording: Bool { latestURL != nil }
    private var currentCollectionID: UUID?

    /// Where the take is now: the player's clock while it plays, else where it stopped.
    /// Not observed while playing; views read it on a timeline.
    var takePosition: TimeInterval {
        guard take.isPlaying, let takePlayer else { return take.position }
        return takePlayer.currentTime
    }

    override init() {
        super.init()
        observeAudioSession()
    }

    func attach(context: ModelContext) {
        self.context = context
    }

    func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appending(path: "Recordings", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = folder
            try mutable.setResourceValues(values)
        }
        return folder
    }

    func fileURL(id: UUID) throws -> URL {
        try directory().appending(path: "\(id.uuidString).m4a")
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func startRecording(collectionID: UUID) async {
        userMessage = nil
        // A new attempt hides the text again, so the last take is put away first.
        endTake()
        currentCollectionID = collectionID
        let token = UUID()
        startToken = token
        let granted = await requestPermission()
        guard startToken == token else { return }
        guard granted else {
            startToken = nil
            userMessage = UserFacingMessage.from(.microphoneDenied)
            return
        }
        phase = .starting
        try? await Task.sleep(for: Self.startDelay)
        guard startToken == token else { return }
        do {
            try AudioSessionController.shared.configure(.recording)
            let id = UUID()
            let url = try fileURL(id: id)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            pendingRecording = (id, collectionID, url)
            guard recorder.record() else { throw AppError.recordingFailed }
            self.recorder = recorder
            startToken = nil
            recordingStartedAt = .now
            phase = .recording
        } catch {
            if let url = pendingRecording?.url { try? FileManager.default.removeItem(at: url) }
            startToken = nil
            pendingRecording = nil
            recorder = nil
            phase = .idle
            userMessage = UserFacingMessage.from(.recordingFailed)
            logger.error("Recording failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopRecording() {
        startToken = nil
        switch phase {
        case .starting:
            phase = latestURL == nil ? .idle : .comparing
        case .recording:
            recordingStartedAt = nil
            phase = .finishing
            recorder?.stop()
        default:
            break
        }
    }

    // MARK: - Hearing the take back

    /// Plays the take from where it paused, or from the beginning once it finished.
    func playTake() {
        guard let latestURL else { return }
        onWillPlayTake?()
        do {
            try AudioSessionController.shared.configure(.playback)
            let player = try takePlayer ?? loadTakePlayer(latestURL)
            player.currentTime = take.resumePosition
            guard player.play() else { throw AppError.recordingFailed }
            take.play()
            isTakeInFront = true
        } catch {
            userMessage = UserFacingMessage.from(.recordingFailed)
            logger.error("Take playback failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Holds the take where it is, so Play carries on from there.
    func pauseTake() {
        guard take.isPlaying else { return }
        takePlayer?.pause()
        take.pause(at: takePlayer?.currentTime ?? take.position)
    }

    func toggleTake() {
        if take.isPlaying { pauseTake() } else { playTake() }
    }

    /// Moves within the take, keeping it playing or paused as it was.
    func seekTake(to time: TimeInterval) {
        guard let player = takePlayer else { return }
        take.seek(to: time)
        player.currentTime = take.position
    }

    /// Back a few seconds, to hear a slip again.
    func skipTakeBack() {
        seekTake(to: takePosition - TakePlayback.skipInterval)
    }

    /// Puts the take away: it stops, the mini player lets go of it, and the text can hide again.
    func endTake() {
        takePlayer?.stop()
        takePlayer = nil
        take = TakePlayback()
        isTakeInFront = false
    }

    /// The reciter is starting: the take pauses where it is and the mini player goes back to the reciter.
    func yieldToReciter() {
        pauseTake()
        isTakeInFront = false
    }

    private func loadTakePlayer(_ url: URL) throws -> AVAudioPlayer {
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.prepareToPlay()
        takePlayer = player
        take.duration = player.duration
        return player
    }

    /// A call or Siri pauses the player behind its back, and a lost route (headphones unplugged)
    /// would carry on through the speaker, so both pause the take.
    private func observeAudioSession() {
        let center = NotificationCenter.default
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.pauseTake() }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard rawReason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.pauseTake() }
        })
    }

    // MARK: - Recordings

    /// A different passage puts the take away; coming back to the same one (from the mini player)
    /// keeps it where it was.
    func selectCollection(_ collectionID: UUID, title: String) {
        if collectionID != currentCollectionID { endTake() }
        currentCollectionID = collectionID
        takeTitle = title
        guard phase != .recording, phase != .finishing, phase != .starting else { return }
        let url = latestURL(for: collectionID)
        if url != latestURL {
            endTake()
            latestURL = url
        }
        phase = latestURL == nil ? .idle : .comparing
    }

    func deleteLatest() {
        guard let currentCollectionID,
              let record = latestRecord(for: currentCollectionID)
        else { return }
        if let url = try? fileURL(id: record.id) {
            try? FileManager.default.removeItem(at: url)
        }
        endTake()
        context?.delete(record)
        try? context?.save()
        latestURL = nil
        phase = .idle
    }

    func deleteAll() {
        endTake()
        let records = (try? context?.fetch(FetchDescriptor<RecitationRecordingRecord>())) ?? []
        for record in records {
            if let url = try? fileURL(id: record.id) {
                try? FileManager.default.removeItem(at: url)
            }
            context?.delete(record)
        }
        try? context?.save()
        latestURL = nil
        phase = .idle
    }

    func deleteRecordings(for collectionID: UUID) {
        let records = ((try? context?.fetch(FetchDescriptor<RecitationRecordingRecord>())) ?? [])
            .filter { $0.collectionID == collectionID }
        for record in records {
            if let url = try? fileURL(id: record.id) {
                try? FileManager.default.removeItem(at: url)
            }
            context?.delete(record)
        }
        try? context?.save()

        guard currentCollectionID == collectionID else { return }
        endTake()
        latestURL = nil
        phase = .idle
    }

    func pinLatest() {
        guard let currentCollectionID,
              let record = latestRecord(for: currentCollectionID)
        else { return }
        record.isPinned = true
        try? context?.save()
    }

    func latestURL(for collectionID: UUID) -> URL? {
        guard let record = latestRecord(for: collectionID),
              let url = try? fileURL(id: record.id),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            self.recorder = nil
            self.startToken = nil
            guard flag, let pending = self.pendingRecording else {
                if let url = self.pendingRecording?.url { try? FileManager.default.removeItem(at: url) }
                self.pendingRecording = nil
                self.userMessage = UserFacingMessage.from(.recordingFailed)
                self.phase = .idle
                return
            }
            do {
                try self.persist(id: pending.id, collectionID: pending.collectionID, relativePath: pending.url.lastPathComponent)
                self.latestURL = self.currentCollectionID == pending.collectionID
                    ? pending.url
                    : self.currentCollectionID.flatMap(self.latestURL(for:))
                self.pendingRecording = nil
                self.phase = self.latestURL == nil ? .idle : .comparing
                try AudioSessionController.shared.configure(.playback)
            } catch {
                try? FileManager.default.removeItem(at: pending.url)
                self.pendingRecording = nil
                self.phase = .idle
                self.userMessage = UserFacingMessage.from(.persistenceFailure)
                self.logger.error("Recording metadata could not be saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            // A take put away or replaced since has nothing left to finish.
            guard let takePlayer = self.takePlayer, ObjectIdentifier(takePlayer) == finished else { return }
            if flag {
                self.take.finish()
            } else {
                self.take.pause(at: 0)
                self.userMessage = UserFacingMessage.from(.recordingFailed)
            }
        }
    }

    private func persist(id: UUID, collectionID: UUID, relativePath: String) throws {
        guard let context else { throw AppError.persistenceFailure }
        let records = try context.fetch(FetchDescriptor<RecitationRecordingRecord>())
            .filter { $0.collectionID == collectionID && $0.isLatest }
        var obsoleteFiles: [URL] = []
        for record in records {
            if record.isPinned {
                record.isLatest = false
            } else {
                if let url = try? fileURL(id: record.id) { obsoleteFiles.append(url) }
                context.delete(record)
            }
        }
        let created = RecitationRecordingRecord(
            id: id,
            collectionID: collectionID,
            relativePath: relativePath,
            isLatest: true
        )
        context.insert(created)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw AppError.persistenceFailure
        }
        for url in obsoleteFiles { try? FileManager.default.removeItem(at: url) }
    }

    private func latestRecord(for collectionID: UUID) -> RecitationRecordingRecord? {
        let records = (try? context?.fetch(FetchDescriptor<RecitationRecordingRecord>())) ?? []
        return records
            .filter { $0.collectionID == collectionID && $0.isLatest }
            .max { $0.createdAt < $1.createdAt }
    }
}
