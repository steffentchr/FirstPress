import Foundation
import Testing
import FirstPressCore

@MainActor
@Suite("A Takeover that got no Room is tried again")
struct TakeoverRetryTests {
    @Test("A Session that started with no Wi-Fi address takes its Rooms over once there is one")
    func noAddressAtStart() async {
        let sonos = FakeSonos(groups: [[.livingRoom], [.kitchen]])
        let world = await World.household(sonos, foundThrough: .kitchen, on: [(.kitchen, 30)])
        world.sink.localAddress = nil
        world.music(seconds: 3)
        await settle()
        let mark = sonos.mark
        #expect(sonos.calls(to: .kitchen).isEmpty)

        world.sink.localAddress = "192.168.1.50"
        world.music(seconds: 6)
        await settle()

        #expect(sonos.calls(to: .kitchen, since: mark) == Calls.lead(volume: 30))
    }

    @Test("The retry leaves a switched-off Room and a stepped-back Room alone")
    func leavesOthersAlone() async {
        let sonos = FakeSonos(groups: [[.livingRoom], [.kitchen]])
        let world = await World.household(sonos, foundThrough: .kitchen, on: [(.kitchen, 30)])
        world.music(seconds: 3)
        await settle()
        // Someone plays something else in the kitchen: First Press steps back.
        sonos.play("x-sonos-spotify:track", on: .kitchen)
        world.music(seconds: 6)
        await settle()
        #expect(world.room(.kitchen)?.isSteppedBack == true)
        let mark = sonos.mark

        world.music(seconds: 12)
        await settle()

        #expect(!sonos.calls(to: .kitchen, since: mark).contains { $0.action == "SetAVTransportURI" })
        #expect(sonos.calls(to: .livingRoom, since: mark).isEmpty)
    }
}
