import Foundation
import Observation
import FirstPressCore

/// First Press Menu's model: the link to First Press on the iPhone, and what the
/// panel and the menu-bar icon show. First Press Menu's views render it.
@MainActor
@Observable
public final class FirstPressMenu {
    /// The link's states, shared with a following phone.
    public typealias Connection = LinkState.Connection

    /// What the panel's header shows.
    public enum Header: Sendable, Equatable {
        /// The current Track: its title large, the artist beneath.
        case track(Track)
        /// No phone is connected: First Press hasn't been found yet, or a live
        /// link dropped and no Track is kept to show. The panel says only
        /// that it's looking for First Press, small.
        case lookingForFirstPress
        /// No Session is running, or the phone asks for its input.
        case waitingForRecord
        /// A Record is playing and no Track is identified yet.
        case recordNotIdentified
        /// The last Record ended with a Flip and the Session still runs:
        /// "Between sides", with the Session's last Track small beneath, if
        /// one was identified.
        case betweenSides(lastTrack: Track?)
        /// The phone is newer than this First Press Menu can follow.
        case updateFirstPressMenu
        /// No phone is connected and macOS hasn't allowed First Press Menu
        /// on the local network, so it can't look for First Press. The panel
        /// says, small, where to allow it.
        case allowLocalNetwork
    }

    public var connection: Connection { linkState.connection }

    /// The panel is showing. No notification is posted meanwhile, for a new
    /// Track or a Flip: the listener can see it already.
    @ObservationIgnored public var isPanelOpen = false
    /// The Notifications setting, for new Tracks and Flips, on by default.
    /// First Press Menu keeps it in its user defaults (under its first name,
    /// "notifiesOnNewTrack") and sets it here.
    public var notificationsAreOn = true
    /// The listener turned notifications off for First Press Menu in System
    /// Settings. The notifications adapter reads it from macOS and sets it
    /// here.
    public var notificationsAreDenied = false
    /// New Tracks and Flips get a notification: the setting is on and macOS
    /// allows them. Settings shows the switch this way.
    public var postsNotifications: Bool {
        notificationsAreOn && !notificationsAreDenied
    }
    /// What the follower knows, copied here so the views follow it.
    private var linkState = LinkState()
    private var snapshot: MenuSnapshot? { linkState.snapshot }
    private var isLocalNetworkDenied: Bool { linkState.isLocalNetworkDenied }

    public var header: Header {
        let notFound: Header = isLocalNetworkDenied ? .allowLocalNetwork : .lookingForFirstPress
        switch linkState.showing {
        case .needsUpdate: return .updateFirstPressMenu
        case .notFound: return notFound
        case .track(let track): return .track(track)
        case .waitingForRecord: return .waitingForRecord
        case .recordNotIdentified: return .recordNotIdentified
        case .betweenSides(let lastTrack): return .betweenSides(lastTrack: lastTrack)
        }
    }

    /// After a drop-out, with the last Track kept on screen, greyed, a small
    /// line beneath it says First Press Menu is looking for First Press. When the
    /// header says so itself, there is no line.
    public var showsLookingLine: Bool {
        showsLineBeneathTrack && !isLocalNetworkDenied
    }

    /// As the looking line, beneath a kept Track, when First Press Menu
    /// can't look because macOS hasn't allowed it on the local network: it
    /// says where to allow it instead.
    public var showsLocalNetworkLine: Bool {
        showsLineBeneathTrack && isLocalNetworkDenied
    }

    private var showsLineBeneathTrack: Bool { linkState.showsLineBeneathTrack }

    /// History as the panel lists it under the header: at most 10 Tracks,
    /// newest first, each once, the current one left out. Kept, greyed,
    /// while the phone can't be reached.
    public var history: [Track] { linkState.history }

    /// The Sonos Rooms First Press has found, by name, as the phone's Rooms
    /// sheet lists them. Kept, greyed, while the phone can't be reached.
    public var rooms: [MenuSnapshot.Room] { linkState.rooms }

    /// This iPhone, the Phone output. Nil before the first snapshot, or from
    /// an older phone that doesn't send it.
    public var phoneOutput: MenuSnapshot.PhoneOutput? { linkState.phoneOutput }

    /// Where First Press plays, as the footer says it: the first switched-on
    /// Room's name plus "+N" for the others, This iPhone counted, or "No
    /// Rooms". The Rooms name This iPhone only when no Room is on. Outside a
    /// Session these are the choices for the next one. Nil, and not shown,
    /// while no phone is connected.
    public var roomsSummary: String? {
        guard canControl else { return nil }
        var names = rooms.filter(\.isOn).map(\.name)
        if phoneOutput?.isOn == true { names.append("This iPhone") }
        guard let first = names.first else { return "No Rooms" }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
    }

    public func room(_ id: MenuSnapshot.Room.ID) -> MenuSnapshot.Room? {
        rooms.first { $0.id == id }
    }

    /// The Rooms controls work only while linked to the phone.
    public var canControl: Bool { connection == .connected }

    /// Switches a Room on or off on the phone, at once: mid-Session it is
    /// taken over or let go; outside one it is chosen for the next.
    public func switchRoom(_ id: MenuSnapshot.Room.ID, on: Bool) {
        follower.switchRoom(id, on: on)
    }

    /// Sets a Room's volume on the phone, 0 to 100: a click, or the end of
    /// a drag. Sent at once.
    public func setVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        follower.setVolume(volume, for: id)
    }

    /// A Room's volume slider moved while being dragged. The phone hears at
    /// most one volume per `volumeInterval`, the latest each time. Call
    /// `setVolume` on release.
    public func dragVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        follower.dragVolume(volume, for: id)
    }

    /// The shortest time between two volumes sent while a slider is dragged.
    public static let volumeInterval = LinkFollower.volumeInterval

    /// Switches This iPhone on or off on the phone.
    public func switchPhoneOutput(on: Bool) {
        follower.switchPhoneOutput(on: on)
    }

    /// A Record is playing on the phone, in a Gap or not: the menu-bar icon
    /// changes subtly.
    public var isRecordPlaying: Bool { linkState.isRecordPlaying }

    @ObservationIgnored private let follower: LinkFollower
    @ObservationIgnored private let notifier: (any MenuNotifier)?
    /// The link is up and its first snapshot hasn't arrived: the Track in
    /// it was already playing, so it gets no notification.
    @ObservationIgnored private var awaitingFirstSnapshot = false
    /// A "Flip the record" notification was posted and not removed yet.
    @ObservationIgnored private var isFlipNotificationPosted = false

    public init(link: any MenuLink, scheduler: any Scheduler, notifier: (any MenuNotifier)? = nil) {
        follower = LinkFollower(link: link, scheduler: scheduler)
        self.notifier = notifier
    }

    /// Call once at launch: starts looking for First Press.
    public func start() {
        follower.onChange = { [weak self] state in
            self?.linkState = state
        }
        follower.onSnapshot = { [weak self] _, next, isFirst in
            guard let self else { return }
            awaitingFirstSnapshot = isFirst
            notifyIfNew(next.track)
            notifyIfFlipped(next)
        }
        follower.start()
    }

    /// One notification for each Track identified while connected: not the
    /// one already playing when the link comes up.
    private func notifyIfNew(_ track: Track?) {
        // The same Track, even once its album or cover is filled in.
        guard !awaitingFirstSnapshot, let track, snapshot?.track.map(track.isSame) != true else { return }
        guard postsNotifications, !isPanelOpen else { return }
        notifier?.notify(newTrack: track)
    }

    /// "Flip the record" when the Record ends with a Flip during a Session:
    /// not for a Flip already in progress when the link comes up. Removed
    /// again once the next Record starts, but not when the Session ends by
    /// itself.
    private func notifyIfFlipped(_ next: MenuSnapshot) {
        if isFlipNotificationPosted, next.record == .playing || next.record == .gap {
            isFlipNotificationPosted = false
            notifier?.removeFlip()
        }
        guard !awaitingFirstSnapshot, next.record == .flipped, snapshot?.record != .flipped else { return }
        guard postsNotifications, !isPanelOpen else { return }
        isFlipNotificationPosted = true
        notifier?.notifyFlip(lastTrack: next.lastTrack)
    }
}

extension MenuSnapshot.PhoneOutput {
    /// Where This iPhone plays, such as "AirPlay: Kitchen", "iPhone speaker"
    /// or "AirPods". Nil while the phone reports no route.
    public var whereItPlays: String? { route?.label }
}
