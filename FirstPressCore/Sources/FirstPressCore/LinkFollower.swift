import Foundation

/// What the following side of the link knows about the First Press it
/// follows: First Press Menu's panel and a following phone's screen are both
/// drawn from it.
public struct LinkState: Sendable, Equatable {
    public enum Connection: Sendable, Equatable {
        /// Looking for First Press on the network, not reached yet: from the
        /// start until the first link is up, however long that takes.
        case looking
        /// Linked to First Press.
        case connected
        /// A live link dropped: First Press stopped running, or the phone left
        /// the network. The last snapshot is kept, to show greyed, while the
        /// follower keeps trying.
        case cantBeReached
        /// The phone speaks a newer major version of the wire contract than
        /// this build. Nothing from it is shown and nothing is sent.
        case needsUpdate
    }

    /// What there is to show of the followed First Press.
    public enum Showing: Sendable, Equatable {
        /// The current Track.
        case track(Track)
        /// Nothing to show: First Press hasn't been found yet, or a live link
        /// dropped and no Track is kept.
        case notFound
        /// No Session is running, or the phone asks for its input.
        case waitingForRecord
        /// A Record is playing and no Track is identified yet.
        case recordNotIdentified
        /// The last Record ended with a Flip and the Session still runs, with
        /// the Session's last Track, if one was identified.
        case betweenSides(lastTrack: Track?)
        /// The phone is newer than this build can follow.
        case needsUpdate
    }

    public internal(set) var connection = Connection.looking
    /// The system hasn't allowed looking on the local network. Until the link
    /// is up again.
    public internal(set) var isLocalNetworkDenied = false
    /// The last snapshot from the phone, kept while it can't be reached.
    public internal(set) var snapshot: MenuSnapshot?
    /// Volumes of sliders being dragged, by Room.
    var draggedVolumes: [MenuSnapshot.Room.ID: Int] = [:]

    public init() {}

    public var showing: Showing {
        if connection == .needsUpdate { return .needsUpdate }
        guard let snapshot else { return .notFound }
        if let track = snapshot.track { return .track(track) }
        // After a drop-out only a Track is kept on screen.
        if connection == .cantBeReached { return .notFound }
        if snapshot.page == .nowPlaying, snapshot.record == .flipped {
            return .betweenSides(lastTrack: snapshot.lastTrack)
        }
        switch (snapshot.page, snapshot.record) {
        case (.nowPlaying, .playing), (.nowPlaying, .gap): return .recordNotIdentified
        default: return .waitingForRecord
        }
    }

    /// After a drop-out a kept Track is shown greyed, with a line beneath
    /// saying why.
    public var showsLineBeneathTrack: Bool {
        guard connection == .cantBeReached else { return false }
        if case .track = showing { return true }
        return false
    }

    /// History as the phone lists it, at most 10 Tracks, newest first, each
    /// once, the current one left out. Kept while the phone can't be reached.
    public var history: [Track] {
        snapshot?.recentPlays.map(\.track) ?? []
    }

    /// The Sonos Rooms the followed First Press has found, by name.
    public var rooms: [MenuSnapshot.Room] {
        (snapshot?.rooms ?? []).map { room in
            // A slider being dragged shows where it is, not the phone's last
            // answer, which can lag behind while volumes are held back.
            guard let volume = draggedVolumes[room.id] else { return room }
            var dragged = room
            dragged.volume = volume
            return dragged
        }
    }

    /// The followed phone's Phone output. Nil before the first snapshot, or
    /// from an older phone that doesn't send it.
    public var phoneOutput: MenuSnapshot.PhoneOutput? { snapshot?.phoneOutput }

    /// The Rooms controls work only while linked.
    public var canControl: Bool { connection == .connected }

    /// A Record is playing on the followed phone, in a Gap or not.
    public var isRecordPlaying: Bool {
        guard connection == .connected, let record = snapshot?.record else { return false }
        return record != .flipped
    }
}

/// Follows one First Press over a `MenuLink`: keeps the link up, keeps the
/// last snapshot, and sends commands. First Press Menu and a First Press
/// without a deck both sit on it.
@MainActor
public final class LinkFollower {
    /// How long the follower waits before trying again: doubling from 1 s
    /// after each failed attempt, to at most 30 s.
    static let retryDelays: [TimeInterval] = [1, 2, 4, 8, 16, 30]

    /// The shortest time between two volumes sent while a slider is dragged:
    /// about 10 a second.
    public static let volumeInterval: TimeInterval = 0.1

    public private(set) var state = LinkState() {
        didSet { if state != oldValue { onChange(state) } }
    }
    public var onChange: @MainActor (LinkState) -> Void = { _ in }
    /// Called with each snapshot before it replaces the last one in `state`.
    /// `isFirst` for the first since the link came up: what it shows was
    /// already so, and is no news.
    public var onSnapshot: @MainActor (_ next: MenuSnapshot, _ isFirst: Bool) -> Void = { _, _ in }

    private let link: any MenuLink
    private let scheduler: any Scheduler
    public private(set) var isStarted = false
    private var retryTimer: (any ScheduledWork)?
    /// Failed attempts since the link was last up.
    private var failures = 0
    private var awaitingFirstSnapshot = false
    private var lastVolumeSent: [MenuSnapshot.Room.ID: Date] = [:]
    private var volumeTimers: [MenuSnapshot.Room.ID: any ScheduledWork] = [:]

    public init(link: any MenuLink, scheduler: any Scheduler) {
        self.link = link
        self.scheduler = scheduler
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        link.setEventHandler { [weak self] event in
            self?.handle(event)
        }
        link.connect()
    }

    /// Stops following and forgets what was followed.
    public func stop() {
        guard isStarted else { return }
        isStarted = false
        retryTimer?.cancel()
        retryTimer = nil
        for timer in volumeTimers.values { timer.cancel() }
        volumeTimers = [:]
        lastVolumeSent = [:]
        failures = 0
        link.disconnect()
        state = LinkState()
    }

    /// Tries again now rather than at the end of the retry delay, and starts
    /// the delays over: the listener just picked the device up.
    public func retryNow() {
        guard isStarted, state.connection != .connected, state.connection != .needsUpdate else { return }
        retryTimer?.cancel()
        retryTimer = nil
        failures = 0
        link.connect()
    }

    /// Switches a Room on or off on the phone, at once: mid-Session it is
    /// taken over or let go; outside one it is chosen for the next.
    public func switchRoom(_ id: MenuSnapshot.Room.ID, on: Bool) {
        send(.switchRoom(id: id, on: on))
    }

    /// Sets a Room's volume on the phone, 0 to 100: a click, or the end of
    /// a drag. Sent at once.
    public func setVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        volumeTimers.removeValue(forKey: id)?.cancel()
        state.draggedVolumes[id] = nil
        sendVolume(volume, for: id)
    }

    /// A Room's volume slider moved while being dragged. The phone hears at
    /// most one volume per `volumeInterval`, the latest each time, so the
    /// Room follows the drag without flooding the phone. Call `setVolume`
    /// on release.
    public func dragVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        guard state.canControl else { return }
        state.draggedVolumes[id] = volume
        guard volumeTimers[id] == nil else { return }
        let elapsed = lastVolumeSent[id].map { scheduler.now.timeIntervalSince($0) } ?? .infinity
        if elapsed >= Self.volumeInterval {
            sendVolume(volume, for: id)
            return
        }
        volumeTimers[id] = scheduler.schedule(after: Self.volumeInterval - elapsed) { [weak self] in
            guard let self else { return }
            volumeTimers[id] = nil
            if let latest = state.draggedVolumes[id] { sendVolume(latest, for: id) }
        }
    }

    /// A dragged slider let go: the volume it was left at goes at once.
    public func releaseVolume(for id: MenuSnapshot.Room.ID) {
        guard let volume = state.draggedVolumes[id] else { return }
        setVolume(volume, for: id)
    }

    public func switchPhoneOutput(on: Bool) {
        send(.switchPhoneOutput(on: on))
    }

    private func sendVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        lastVolumeSent[id] = scheduler.now
        send(.setVolume(id: id, volume: volume))
    }

    private func send(_ command: MenuCommand) {
        guard state.canControl else { return }
        link.send(MenuWire.encode(command))
    }

    private func handle(_ event: MenuLinkEvent) {
        guard isStarted else { return }
        switch event {
        case .connected:
            failures = 0
            awaitingFirstSnapshot = true
            var next = state
            next.isLocalNetworkDenied = false
            next.connection = .connected
            state = next
        case .disconnected:
            // Until First Press has been reached once, a failed attempt is
            // still looking.
            if state.connection != .looking { state.connection = .cantBeReached }
            retry()
        case .localNetworkDenied:
            state.isLocalNetworkDenied = true
        case .received(let data):
            switch MenuWire.decode(data) {
            case .snapshot(let snapshot):
                onSnapshot(snapshot, awaitingFirstSnapshot)
                awaitingFirstSnapshot = false
                var next = state
                next.snapshot = snapshot
                next.connection = .connected
                state = next
            case .newerMajor:
                var next = state
                next.snapshot = nil
                next.connection = .needsUpdate
                state = next
            case .unknown:
                break
            }
        }
    }

    private func retry() {
        let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        failures += 1
        retryTimer?.cancel()
        retryTimer = scheduler.schedule(after: delay) { [weak self] in
            self?.link.connect()
        }
    }
}
