import Foundation
import Testing
import FirstPressCore

@MainActor
@Suite("The stream listener recovers by itself")
struct StreamListenerTests {
    private let sonos = StreamClientID(7)

    @Test("A listener that fails is started again, and a Room can fetch the stream again")
    func restartsAfterFailure() throws {
        let world = World()
        world.music(seconds: 4)

        world.sink.failListening()
        #expect(world.firstPress.state.isStreamDown)
        world.music(seconds: 3)

        #expect(world.sink.listeningPort == FirstPress.streamPort)
        #expect(!world.firstPress.state.isStreamDown)
        world.sink.connect(sonos, path: FirstPress.streamPath, wantsMetadata: false)
        #expect(try !world.sink.audioSamples(of: sonos).isEmpty)
    }

    @Test("A listener that can't start, the port still in use, is tried again until it does")
    func retriesAStartThatFails() {
        let sink = FakeStreamSink()
        sink.listenFailures = 2
        let world = World(sink: sink)
        #expect(world.sink.listeningPort == nil)
        #expect(world.firstPress.state.isStreamDown)

        world.scheduler.advance(by: 10)

        #expect(world.sink.listeningPort == FirstPress.streamPort)
        #expect(!world.firstPress.state.isStreamDown)
    }

    @Test("A listener that keeps failing right after it starts stays shown as down, without blinking")
    func staysDownWhileItKeepsFailing() {
        let world = World()
        world.sink.failListening()

        for _ in 0..<5 {
            world.scheduler.advance(by: 2)
            #expect(world.sink.listeningPort == FirstPress.streamPort)
            #expect(world.firstPress.state.isStreamDown)
            world.sink.failListening()
        }
    }

    @Test("Clients of a failed listener get nothing more: no audio goes to a dead connection")
    func forgetsClientsOfAFailedListener() throws {
        let world = World()
        world.music(seconds: 4)
        world.sink.connect(sonos, path: FirstPress.streamPath, wantsMetadata: false)
        world.sink.failListening()
        let before = try world.sink.audioSamples(of: sonos).count

        world.music(seconds: 3)

        #expect(try world.sink.audioSamples(of: sonos).count == before)
    }
}
