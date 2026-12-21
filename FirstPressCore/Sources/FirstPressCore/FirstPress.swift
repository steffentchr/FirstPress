import Foundation
import Observation

/// The headless core. The app renders `state` and forwards intents.
@MainActor
@Observable
public final class FirstPress {
    public internal(set) var state = FirstPressState() {
        didSet {
            // Cheap enough for every level meter update: most change none of these.
            if state.page != oldValue.page || state.session != oldValue.session || state.play != oldValue.play
                || state.rooms != oldValue.rooms || state.phoneOutput != oldValue.phoneOutput {
                menuMayHaveChanged()
            }
            // After the snapshot: followers hear how the Session ended
            // before this phone stops being found.
            if state.wantsToFollow != oldValue.wantsToFollow { followingMayHaveChanged() }
        }
    }
    /// Every Play kept on the phone, newest first, the current one included.
    /// Apart from `state` so the level meter's updates don't redraw History.
    public internal(set) var history: [Play] = [] {
        didSet { menuMayHaveChanged() }
    }

    /// History as Now Playing lists it under the current Track: the most
    /// recent Plays, newest first, each Track once (at its most recent Play)
    /// and not the current Track. Older Plays stay kept on the phone but
    /// aren't listed.
    public var recentPlays: [Play] {
        Self.recentPlays(in: history, excluding: state.play?.id)
    }

    /// The same rule, for a view that reads `history` but not `state`, so
    /// the level meter's updates don't redraw the list.
    public static func recentPlays(in history: [Play], excluding current: Play.ID?, limit: Int = recentPlaysLimit) -> [Play] {
        var listed: [Play] = []
        var seen = Set<String>()
        if let current, let playing = history.first(where: { $0.id == current }) {
            seen.insert(playing.track.sameness)
        }
        for play in history where play.id != current {
            guard seen.insert(play.track.sameness).inserted else { continue }
            listed.append(play)
            if listed.count == limit { break }
        }
        return listed
    }

    /// How many Plays Now Playing lists.
    public static let recentPlaysLimit = 50
    @ObservationIgnored let artwork: any ArtworkDownloader

    @ObservationIgnored private let audioInput: any AudioInput
    @ObservationIgnored let store: any Store
    @ObservationIgnored let streamSink: any StreamSink
    @ObservationIgnored let scheduler: any Scheduler
    @ObservationIgnored let sonos: any SonosNetwork
    @ObservationIgnored private let encoder: any MP3Encoder
    @ObservationIgnored let phoneOutput: any PhoneOutput
    @ObservationIgnored let menuServer: any MenuServer
    /// Follows another First Press while this one has no deck.
    @ObservationIgnored let follower: LinkFollower
    /// The First Press Menus connected now.
    @ObservationIgnored var menuConnections: Set<MenuConnectionID> = []
    @ObservationIgnored var isMenuServerStarted = false
    /// The last Track identified in the current Session, nil if none was
    /// yet: First Press Menu names it between sides.
    @ObservationIgnored var sessionLastTrack: Track?
    /// The snapshot First Press Menus were last sent.
    @ObservationIgnored var lastMenuSnapshot: MenuSnapshot?
    /// The Phone output was started and not stopped since.
    @ObservationIgnored var isPhoneOutputPlaying = false
    @ObservationIgnored var detector: Detector!
    @ObservationIgnored var identifier: Identifier!
    @ObservationIgnored let stream: StreamServer
    @ObservationIgnored private var resampler: Resampler?
    /// Where each Room's player answers SOAP, by RINCON id.
    @ObservationIgnored var roomHosts: [RoomState.ID: String] = [:]
    /// A topology read is under way, so further players found join it.
    @ObservationIgnored var isReadingTopology = false
    /// The Rooms First Press holds, and how it watches them.
    @ObservationIgnored var hold = Hold()
    /// The last Sonos command queued; the next waits for it.
    @ObservationIgnored var sonosQueue: Task<Void, Never>?
    @ObservationIgnored let lastFmPorts: LastFmPorts
    /// The Plays owed to Last.fm and how they are being sent.
    @ObservationIgnored var scrobbling = Scrobbling()

    /// The port the stream is served on. Fixed, so First Press recognises its
    /// own stream in a Room whatever the phone's IP address is now.
    public static let streamPort: UInt16 = 8020
    /// The stream's path. Distinctive, so no other app's radio URL matches it.
    public static let streamPath = "/firstpress/turntable.mp3"

    public init(
        audioInput: any AudioInput,
        store: any Store,
        scheduler: any Scheduler,
        sonos: any SonosNetwork,
        streamSink: any StreamSink,
        encoder: any MP3Encoder,
        phoneOutput: any PhoneOutput,
        recognizer: any Recognizer,
        artwork: any ArtworkDownloader,
        lastFm: LastFmPorts,
        menuServer: any MenuServer,
        link: any MenuLink
    ) {
        follower = LinkFollower(link: link, scheduler: scheduler)
        self.audioInput = audioInput
        self.menuServer = menuServer
        self.phoneOutput = phoneOutput
        lastFmPorts = lastFm
        self.artwork = artwork
        self.store = store
        self.scheduler = scheduler
        self.sonos = sonos
        self.streamSink = streamSink
        self.encoder = encoder
        stream = StreamServer(sink: streamSink, path: Self.streamPath, scheduler: scheduler)
        detector = Detector(scheduler: scheduler) { [weak self] event in
            self?.handle(event)
        }
        identifier = Identifier(recognizer: recognizer, scheduler: scheduler) { [weak self] event in
            self?.handle(event)
        }
    }

    /// Call once at launch. Until an input is chosen, only the screen,
    /// History and Last.fm start.
    public func start() {
        settings = store.loadSettings() ?? Settings()
        loadHistory()
        startLastFm()
        applyDetection()
        state.screen.blankAfter = settings.blankAfter
        state.screen.isKiosk = settings.kiosk
        state.screen.appearance = settings.appearance
        wakeScreen()
        showControls()
        applyPhoneOutputSwitch()
        startPhoneOutputRoute()
        state.input.chosenID = settings.inputID
        state.input.chosenName = settings.inputName
        state.input.available = audioInput.availableInputs
        audioInput.setEventHandler { [weak self] event in
            self?.handle(event)
        }
        // Before an input is chosen, nothing starts: the first launch asks
        // one thing at a time, and the local network prompt waits.
        if settings.inputID != nil { startServices() }
        startCapture()
        isStarted = true
        followingMayHaveChanged()
    }

    /// `start()` has run: until then nothing looks or advertises.
    @ObservationIgnored var isStarted = false

    @ObservationIgnored private var servicesStarted = false

    /// The stream server and Sonos discovery. Once started they keep running,
    /// even when the input disappears, so Rooms stay known.
    private func startServices() {
        guard !servicesStarted else { return }
        servicesStarted = true
        stream.onDownChanged = { [weak self] isDown in self?.state.isStreamDown = isDown }
        stream.start(port: Self.streamPort)
        startDiscovery()
    }

    private func handle(_ event: AudioInputEvent) {
        switch event {
        case .buffer(let buffer):
            receive(buffer)
        case .routeChanged:
            state.input.available = audioInput.availableInputs
            captureFailures = 0
            startCapture()
        case .interruptionBegan:
            state.input.status = .interrupted
            clearLevel()
            // Its end isn't always reported.
            retryCapture(after: Self.interruptionRetry)
        case .interruptionEnded, .mediaServicesReset:
            captureFailures = 0
            startCapture()
        }
    }

    /// Intent from Settings: capture from this input from now on.
    public func chooseInput(_ id: AudioInputDevice.ID) {
        settings.inputID = id
        store.saveSettings(settings)
        state.input.chosenID = id
        noiseFloor = NoiseFloor(threshold: settings.detection.threshold)
        state.input.noiseFloor = nil
        startServices()
        startCapture()
    }

    /// Intent from Settings: calibrate detection. Refuses a stop delay that
    /// isn't longer than the Flip threshold, so a Session can't end before
    /// the Record it contains. Takes effect from the next change in level.
    public func setDetection(_ detection: DetectionSettings) throws(DetectionSettingsError) {
        guard detection.stopDelay > detection.flipThreshold else {
            throw .stopDelayNotLongerThanFlipThreshold
        }
        settings.detection = detection
        store.saveSettings(settings)
        applyDetection()
    }

    /// Intent from Settings: blank the screen after this long, or never.
    public func setBlankAfter(_ blankAfter: BlankAfter) {
        settings.blankAfter = blankAfter
        store.saveSettings(settings)
        state.screen.blankAfter = blankAfter
        wakeScreen()
    }

    /// Intent from Settings: switch kiosk mode on or off.
    public func setKiosk(_ on: Bool) {
        settings.kiosk = on
        store.saveSettings(settings)
        state.screen.isKiosk = on
        showControls()
    }

    /// Intent from Settings: look Light, Dark, or follow iOS.
    public func setAppearance(_ appearance: Appearance) {
        settings.appearance = appearance
        store.saveSettings(settings)
        state.screen.appearance = appearance
    }

    /// Any touch on the screen. Returns true when the touch only woke a blank
    /// screen, so the app must not pass it on to a control.
    @discardableResult
    public func screenTouched() -> Bool {
        let wasBlanked = state.screen.isBlanked
        wakeScreen()
        showControls()
        return wasBlanked
    }

    /// The app came to the foreground. Wakes the screen and restarts the
    /// blank-after time, as a touch does, but there is no touch to swallow.
    public func cameToForeground() {
        wakeScreen()
        showControls()
        follower.retryNow()
        captureFailures = 0
        if captureTimer != nil, !isCapturing { startCapture() }
    }

    @ObservationIgnored private var blankTimer: (any ScheduledWork)?
    @ObservationIgnored private var controlsTimer: (any ScheduledWork)?

    /// How long Now Playing's icons stay after a touch in kiosk mode.
    static let controlsShowFor: TimeInterval = 30

    /// Shows Now Playing's icons, and in kiosk mode starts the time after
    /// which they hide again.
    func showControls() {
        // Every write to the state redraws the screen, an unchanged one too,
        // and a redraw while a touch ends cancels a segmented control's tap.
        if state.screen.controlsIdle { state.screen.controlsIdle = false }
        controlsTimer?.cancel()
        controlsTimer = nil
        guard settings.kiosk else { return }
        controlsTimer = scheduler.schedule(after: Self.controlsShowFor) { [weak self] in
            self?.state.screen.controlsIdle = true
        }
    }

    /// Wakes the screen and starts the blank-after time again. The time only
    /// runs while no Record is playing: the screen never blanks during one.
    func wakeScreen() {
        // Only when blank, for the same reason as in showControls.
        if state.screen.isBlanked { state.screen.isBlanked = false }
        blankTimer?.cancel()
        blankTimer = nil
        guard !isRecordPlaying, case .after(let seconds) = settings.blankAfter else { return }
        blankTimer = scheduler.schedule(after: seconds) { [weak self] in
            self?.state.screen.isBlanked = true
        }
    }

    private func applyDetection() {
        state.detection = settings.detection
        detector.settings = settings.detection
        noiseFloor.threshold = settings.detection.threshold
    }

    @ObservationIgnored var settings = Settings()
    @ObservationIgnored private var meter = LevelMeter()
    @ObservationIgnored private var window = LevelWindow()
    @ObservationIgnored private var noiseFloor = NoiseFloor(threshold: DetectionSettings().threshold)

    private func receive(_ buffer: PCMBuffer) {
        // Only the chosen input counts, whatever the system routed to.
        guard isCapturing, buffer.inputID == settings.inputID else { return }
        // Audio at a rate First Press doesn't take is still audio arriving.
        lastBufferAt = scheduler.now
        captureFailures = 0
        guard InputState.supportedSampleRates.contains(buffer.sampleRate) else {
            state.input.status = .unsupportedSampleRate(buffer.sampleRate)
            clearLevel()
            return
        }
        state.input.status = .present
        for frame in meter.add(buffer) {
            let level = window.add(frame)
            state.input.level = level
            state.input.noiseFloor = noiseFloor.add(level)
            detector.level(level)
        }
        if case .running(_, .playing) = state.session {
            identifier.add(buffer)
        }
        playOnPhone(buffer)
        encode(buffer)
    }

    /// Everything captured is encoded, Session or not, so the pre-roll already
    /// holds the needle drop when a Session starts.
    private func encode(_ buffer: PCMBuffer) {
        if resampler?.inputRate != buffer.sampleRate {
            resampler = Resampler(inputRate: buffer.sampleRate)
        }
        let audio = resampler!.process(left: buffer.left, right: buffer.right)
        stream.send(encoder.encode(left: audio.left, right: audio.right))
    }

    private func handle(_ event: Detector.Event) {
        switch event {
        case .recordStarted:
            switch state.session {
            case .idle:
                sessionLastTrack = nil
                state.session = .running(records: 1, record: .playing)
                takeOverRooms()
                updatePhoneOutput()
            case .running(let records, _):
                state.session = .running(records: records + 1, record: .playing)
            }
            // The level had to stay up for the start delay: the music began then.
            identifier.recordStarted(at: scheduler.now.addingTimeInterval(-settings.detection.startDelay))
            wakeScreen()
        case .sessionEnded:
            state.session = .idle
            stopRooms()
            updatePhoneOutput()
        case .gap:
            setRecord(.gap)
            identifier.gap(silenceBegan: scheduler.now.addingTimeInterval(-Detector.gapSeconds))
        case .resumed:
            setRecord(.playing)
        case .flip:
            setRecord(.flipped)
            identifier.flip(silenceBegan: scheduler.now.addingTimeInterval(-settings.detection.flipThreshold))
            // No Record is playing any more: the blank-after time starts.
            wakeScreen()
        }
    }

    private func setRecord(_ record: RecordState) {
        guard case .running(let records, _) = state.session else { return }
        state.session = .running(records: records, record: record)
    }

    /// A Record is playing, in a Gap or not: here, or on the First Press
    /// this one follows.
    private var isRecordPlaying: Bool {
        if state.following?.isRecordPlaying == true { return true }
        switch state.session {
        case .running(_, .playing), .running(_, .gap): return true
        default: return false
        }
    }

    /// Capture was started from the chosen input and nothing has stopped it since.
    private var isCapturing: Bool {
        switch state.input.status {
        case .present, .quiet, .unsupportedSampleRate: true
        default: false
        }
    }

    private func clearLevel() {
        meter.reset()
        window.reset()
        state.input.level = nil
        // No audio is silence, so an input that disappears can still flip the
        // Record and end the Session.
        detector.level(InputState.minimumLevel)
    }

    /// How long capture may deliver nothing before it counts as lost.
    static let captureQuietLimit: TimeInterval = 3
    /// How long after an interruption began capture is tried again, in case
    /// its end is never reported. Long, so a call isn't fought over.
    static let interruptionRetry: TimeInterval = 30
    /// How long First Press waits before starting capture again: doubling
    /// after each attempt that brought no audio, to at most 30 s.
    static let captureRetryDelays = LinkFollower.retryDelays

    private func startCapture(becauseQuiet: Bool = false) {
        let wasInterrupted = state.input.status == .interrupted
        captureTimer?.cancel()
        captureTimer = nil
        clearLevel()
        guard let chosen = settings.inputID else {
            state.input.status = .notChosen
            return
        }
        // Never fall back: if the chosen input isn't there, capture nothing.
        guard let device = state.input.available.first(where: { $0.id == chosen }) else {
            audioInput.stop()
            state.input.status = .missing
            return
        }
        rememberName(of: device)
        do {
            try audioInput.start(inputID: chosen)
            // Started again because nothing arrived: not fine until it does.
            state.input.status = becauseQuiet ? .quiet : .present
            lastBufferAt = scheduler.now
            watchCapture()
        } catch AudioInputError.permissionDenied {
            state.input.status = .permissionDenied
        } catch AudioInputError.inputUnavailable {
            state.input.status = .missing
        } catch {
            // Whoever interrupted still holds the audio.
            if wasInterrupted {
                state.input.status = .interrupted
                retryCapture(after: Self.interruptionRetry)
                return
            }
            if case AudioInputError.failed(let reason) = error {
                state.input.status = .failed(reason)
            } else {
                state.input.status = .failed("\(error)")
            }
            retryCapture(after: takeCaptureDelay())
        }
    }

    /// The delay for this attempt; the next one's is longer.
    private func takeCaptureDelay() -> TimeInterval {
        let delay = Self.captureRetryDelays[min(captureFailures, Self.captureRetryDelays.count - 1)]
        captureFailures += 1
        return delay
    }

    private func retryCapture(after delay: TimeInterval) {
        captureTimer?.cancel()
        captureTimer = scheduler.schedule(after: delay) { [weak self] in
            self?.captureTimer = nil
            self?.startCapture()
        }
    }

    /// An input that stops delivering says nothing, and the level would
    /// stand still for ever: no audio for a while is treated as a lost
    /// input, and capture is started again.
    private func watchCapture() {
        // After a restart that brought no audio, the next one waits longer.
        let patience = max(Self.captureQuietLimit, takeCaptureDelay())
        checkCapture(patience: patience)
    }

    private func checkCapture(patience: TimeInterval) {
        let quiet = scheduler.now.timeIntervalSince(lastBufferAt)
        // A hair early counts: the timer and the last buffer share a clock.
        guard quiet < patience - 0.01 else {
            startCapture(becauseQuiet: true)
            return
        }
        captureTimer = scheduler.schedule(after: patience - quiet) { [weak self] in
            guard let self else { return }
            captureTimer = nil
            guard isCapturing else { return }
            // Audio since then earns the short wait again.
            checkCapture(patience: captureFailures == 0 ? Self.captureQuietLimit : patience)
        }
    }

    @ObservationIgnored private var captureTimer: (any ScheduledWork)?
    @ObservationIgnored private var lastBufferAt = Date.distantPast
    /// Attempts since audio last arrived.
    @ObservationIgnored private var captureFailures = 0

    /// Keeps the chosen input's name, so it can be named while it isn't connected.
    private func rememberName(of device: AudioInputDevice) {
        state.input.chosenName = device.name
        guard settings.inputName != device.name else { return }
        settings.inputName = device.name
        store.saveSettings(settings)
    }
}
