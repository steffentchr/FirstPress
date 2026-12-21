import Foundation
import Testing
import FirstPressCore

@MainActor
@Suite("Following another First Press")
struct FollowingTests {
    /// The deck's phone with a household, and a second phone with no deck.
    private func household(on rooms: [(FakeRoom, Int)] = [(.kitchen, 30)]) async -> (World, FakeSonos, Follower) {
        let sonos = FakeSonos(groups: [[.livingRoom], [.kitchen]])
        let world = await World.household(sonos, foundThrough: .kitchen, on: rooms)
        return (world, sonos, world.follower())
    }

    @Test("A First Press with no input chosen finds the one with the deck and shows it waiting for a Record")
    func findsTheDeckPhone() {
        let world = World()
        let follower = world.follower()

        #expect(follower.state.page == .following)
        #expect(follower.following?.connection == .connected)
        #expect(follower.following?.showing == .waitingForRecord)
    }

    @Test("Until another First Press is found, the phone still asks for its input, and says it's looking")
    func looksFromTheChooseInputScreen() {
        let world = World(settings: Settings())
        let follower = world.follower()

        #expect(follower.state.page == .chooseInput(.noneChosen))
        #expect(follower.following?.connection == .looking)
    }

    @Test("A Record on the deck's phone shows on the follower: not identified, then the Track, then History")
    func showsTheTrack() async throws {
        let world = World()
        let follower = world.follower()

        world.music(seconds: 3)
        #expect(follower.following?.showing == .recordNotIdentified)

        let play = try await world.identify(.ballad)
        #expect(follower.following?.showing == .track(play.track))

        world.recognizer.answers = [.match(.rocker, offset: 2)]
        world.silence(seconds: 3)
        world.music(seconds: 14)
        await settle()
        #expect(follower.following?.history.first?.isSame(as: Track.ballad) == true)
    }

    @Test("After a Flip the follower says between sides, with the last Track")
    func betweenSides() async throws {
        let world = World()
        let follower = world.follower()
        let play = try await world.identify(.ballad)

        world.silence(seconds: world.firstPress.state.detection.flipThreshold + 1)

        #expect(follower.following?.showing == .betweenSides(lastTrack: play.track))
    }

    @Test("The follower lists the deck phone's Rooms, and switching one on takes it over there")
    func switchesARoom() async {
        let (world, sonos, follower) = await household(on: [])
        world.music(seconds: 3)
        await settle()
        #expect(follower.following?.rooms.map(\.name) == ["Kitchen", "Living Room"])

        follower.firstPress.switchFollowedRoom(FakeRoom.kitchen.uuid, on: true)
        await settle()

        #expect(sonos.calls(to: .kitchen).contains { $0.action == "SetAVTransportURI" })
        #expect(follower.following?.rooms.first { $0.id == FakeRoom.kitchen.uuid }?.isOn == true)
    }

    @Test("A volume set on the follower is set on the Room, and one set on the deck's phone moves the follower's")
    func volumes() async {
        let (world, sonos, follower) = await household()
        world.music(seconds: 3)
        await settle()

        follower.firstPress.setFollowedVolume(45, for: FakeRoom.kitchen.uuid)
        await settle()
        #expect(sonos.volume(of: .kitchen) == 45)

        world.firstPress.setVolume(12, for: FakeRoom.kitchen.uuid)
        #expect(follower.following?.rooms.first { $0.id == FakeRoom.kitchen.uuid }?.volume == 12)
    }

    @Test("A dragged slider stays where it is dragged, and the deck's phone hears at most ten volumes a second")
    func dragIsHeldBack() async {
        let (world, _, follower) = await household()
        let kitchen = FakeRoom.kitchen.uuid
        let before = world.menuServer.received.count

        for volume in 31...40 { follower.firstPress.dragFollowedVolume(volume, for: kitchen) }

        #expect(world.menuServer.received.count == before + 1)
        #expect(follower.following?.rooms.first { $0.id == kitchen }?.volume == 40)

        world.scheduler.advance(by: 0.1)
        #expect(world.menuServer.received.count == before + 2)
        #expect(world.firstPress.state.rooms.first { $0.id == kitchen }?.volume == 40)
    }

    @Test("Letting a dragged slider go sends the volume it was left at, at once")
    func releaseSendsTheLastVolume() async {
        let (world, _, follower) = await household()
        let kitchen = FakeRoom.kitchen.uuid
        follower.firstPress.dragFollowedVolume(50, for: kitchen)
        follower.firstPress.dragFollowedVolume(55, for: kitchen)

        follower.firstPress.releaseFollowedVolume(for: kitchen)

        #expect(world.firstPress.state.rooms.first { $0.id == kitchen }?.volume == 55)
    }

    @Test("A Session that ends with the deck unplugged: followers hear it ended before the phone stops being found")
    func lastSnapshotBeforeLeaving() async throws {
        let world = World()
        let (menu, _) = world.firstPressMenu()
        _ = try await world.identify(.ballad)
        world.input.unplug(AudioInputDevice.deck.id)

        world.scheduler.advance(by: world.firstPress.state.detection.stopDelay + 1)

        #expect(world.firstPress.state.session == .idle)
        #expect(menu.connection == .cantBeReached)
        #expect(menu.header == .lookingForFirstPress)
    }

    @Test("The follower switches the deck phone's Phone output")
    func phoneOutput() {
        let world = World()
        let follower = world.follower()

        follower.firstPress.switchFollowedPhoneOutput(on: true)

        #expect(world.firstPress.state.phoneOutput.isOn)
        #expect(follower.following?.phoneOutput?.isOn == true)
        #expect(!follower.state.phoneOutput.isOn)
    }

    @Test("When the link drops the Track is kept, the controls stop, and the follower reconnects by itself")
    func dropOut() async throws {
        let (world, sonos, follower) = await household()
        let play = try await world.identify(.ballad)

        follower.link.drop()
        #expect(follower.state.page == .following)
        #expect(follower.following?.connection == .cantBeReached)
        #expect(follower.following?.showing == .track(play.track))
        #expect(follower.following?.showsLineBeneathTrack == true)
        let mark = sonos.mark
        follower.firstPress.setFollowedVolume(80, for: FakeRoom.kitchen.uuid)
        await settle()
        #expect(sonos.calls(to: .kitchen, since: mark).isEmpty)

        world.scheduler.advance(by: 1)
        #expect(follower.following?.connection == .connected)
    }

    @Test("Coming to the foreground reconnects at once, not at the end of the retry delay")
    func foregroundReconnects() {
        let world = World()
        let follower = world.follower()
        world.menuServer.refusesConnections = true
        follower.link.drop()
        world.scheduler.advance(by: 20)
        #expect(follower.following?.connection == .cantBeReached)
        world.menuServer.refusesConnections = false

        follower.firstPress.cameToForeground()

        #expect(follower.following?.connection == .connected)
    }

    @Test("A deck phone speaking a newer version of the link: the follower shows nothing from it and says to update")
    func newerMajor() {
        let world = World()
        let follower = world.follower()

        follower.link.deliver(json: #"{"type":"snapshot","major":2,"page":"nowPlaying"}"#)

        #expect(follower.state.page == .following)
        #expect(follower.following?.showing == .needsUpdate)
    }

    @Test("While iOS hasn't allowed the local network, the follower says so; once allowed it finds First Press")
    func localNetworkDenied() {
        let world = World()
        let follower = world.follower(localNetworkDenied: true)
        #expect(follower.state.page == .chooseInput(.noneChosen))
        #expect(follower.following?.isLocalNetworkDenied == true)

        follower.link.isLocalNetworkDenied = false

        #expect(follower.state.page == .following)
        #expect(follower.following?.isLocalNetworkDenied == false)
    }

    @Test("Connecting a deck ends following: the phone waits for a Record, and can be followed itself")
    func deckConnected() {
        let world = World()
        let follower = world.follower(settings: Settings(inputID: AudioInputDevice.deck.id))
        #expect(follower.state.page == .following)
        #expect(!follower.menuServer.isAdvertising)

        follower.input.plugIn(.deck)

        #expect(follower.state.page == .waiting)
        #expect(follower.following == nil)
        #expect(!follower.link.isConnected)
        #expect(follower.menuServer.isAdvertising)
    }

    @Test("Unplugging the deck outside a Session: the phone stops being found and looks for another First Press")
    func deckUnplugged() {
        let world = World()
        let (menu, _) = world.firstPressMenu()
        #expect(menu.connection == .connected)

        world.input.unplug(AudioInputDevice.deck.id)

        #expect(!world.menuServer.isAdvertising)
        #expect(menu.connection == .cantBeReached)
        #expect(world.firstPress.state.following?.connection == .looking)
        #expect(world.link.connectAttempts == 1)
    }

    @Test("Unplugging the deck mid-Session: the Session runs out first, and only then the phone follows")
    func sessionOutlivesTheDeck() {
        let world = World()
        world.music(seconds: 3)

        world.input.unplug(AudioInputDevice.deck.id)
        #expect(world.firstPress.state.page == .nowPlaying)
        #expect(world.firstPress.state.following == nil)
        #expect(world.menuServer.isAdvertising)

        world.scheduler.advance(by: world.firstPress.state.detection.stopDelay + 1)
        #expect(world.firstPress.state.session == .idle)
        #expect(world.firstPress.state.following != nil)
        #expect(!world.menuServer.isAdvertising)
    }

    @Test("A First Press Menu never links to a phone without a deck")
    func menuSkipsTheFollower() {
        let world = World(settings: Settings())

        let (menu, link) = world.firstPressMenu()

        #expect(menu.connection == .looking)
        #expect(!link.isConnected)
    }

    @Test("A First Press Menu and a follower are both linked to the deck's phone, and both see a change")
    func menuAndFollowerTogether() {
        let world = World()
        let (menu, _) = world.firstPressMenu()
        let follower = world.follower()

        world.music(seconds: 3)

        #expect(menu.header == .recordNotIdentified)
        #expect(follower.following?.showing == .recordNotIdentified)
    }

    @Test("The follower keeps no History of its own")
    func noHistory() async throws {
        let world = World()
        let follower = world.follower()

        _ = try await world.identify(.ballad)

        #expect(follower.firstPress.history.isEmpty)
    }

    @Test("The follower's screen doesn't blank while a Record plays on the deck's phone, and does after the Flip")
    func blanking() {
        let world = World()
        let follower = world.follower(settings: Settings(blankAfter: .after(60)))
        world.music(seconds: 3)

        world.music(seconds: 120)
        #expect(!follower.state.screen.isBlanked)

        world.silence(seconds: world.firstPress.state.detection.flipThreshold + 1)
        world.scheduler.advance(by: 61)
        #expect(follower.state.screen.isBlanked)
    }

    @Test("Controlling from the follower doesn't wake the deck phone's blanked screen")
    func doesNotWakeTheDeckPhone() async {
        let sonos = FakeSonos(groups: [[.kitchen]])
        var settings = Settings(inputID: AudioInputDevice.deck.id)
        settings.blankAfter = .after(60)
        let world = World(settings: settings, sonos: sonos)
        sonos.discover(.kitchen)
        await settle()
        let follower = world.follower()
        world.silence(seconds: 61)
        #expect(world.firstPress.state.screen.isBlanked)

        follower.firstPress.switchFollowedRoom(FakeRoom.kitchen.uuid, on: true)

        #expect(world.firstPress.state.screen.isBlanked)
    }
}
