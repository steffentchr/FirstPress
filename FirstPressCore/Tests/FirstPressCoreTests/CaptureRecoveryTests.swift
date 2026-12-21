import Foundation
import Testing
import FirstPressCore

@MainActor
@Suite("Capture recovers without a restart")
struct CaptureRecoveryTests {
    @Test("Audio that stops arriving with no word from the input: capture is started again")
    func quietCaptureIsRestarted() {
        let world = World()
        world.music(seconds: 3)
        #expect(world.input.startedInputs.count == 1)

        world.scheduler.advance(by: 4)

        #expect(world.input.startedInputs.count == 2)
        #expect(world.firstPress.state.input.level == nil)
        #expect(world.firstPress.state.input.status == .quiet)

        world.music(seconds: 1)
        #expect(world.firstPress.state.input.status == .present)
    }

    @Test("An input at a sample rate First Press doesn't take is delivering, so capture is left alone")
    func unsupportedRateIsNotQuiet() {
        let world = World()

        world.music(seconds: 20, sampleRate: 96_000)

        #expect(world.firstPress.state.input.status == .unsupportedSampleRate(96_000))
        #expect(world.input.startedInputs.count == 1)
    }

    @Test("After the deck is plugged in again, a quiet capture is noticed in seconds, not at the end of a long wait")
    func replugStartsTheWaitsOver() {
        let world = World()
        world.scheduler.advance(by: 120)
        world.input.unplug(AudioInputDevice.deck.id)
        world.input.plugIn(.deck)
        let starts = world.input.startedInputs.count

        world.scheduler.advance(by: 4)

        #expect(world.input.startedInputs.count == starts + 1)
    }

    @Test("A Session whose audio stopped arriving flips and ends by the stop delay, not never")
    func quietSessionEnds() {
        let world = World()
        world.music(seconds: 3)
        #expect(world.firstPress.state.session == .running(records: 1, record: .playing))
        let detection = world.firstPress.state.detection

        world.scheduler.advance(by: 4 + detection.flipThreshold)
        #expect(world.firstPress.state.session == .running(records: 1, record: .flipped))

        world.scheduler.advance(by: detection.stopDelay)
        #expect(world.firstPress.state.session == .idle)
    }

    @Test("After capture came back, the next Record starts a Session as usual")
    func nextRecordAfterRecovery() {
        let world = World()
        world.music(seconds: 3)
        let detection = world.firstPress.state.detection
        world.scheduler.advance(by: 10 + detection.stopDelay)
        #expect(world.firstPress.state.session == .idle)

        world.music(seconds: 3)

        #expect(world.firstPress.state.session == .running(records: 1, record: .playing))
    }

    @Test("Capture that stays quiet is restarted less and less often, never given up")
    func quietCaptureBacksOff() {
        let world = World()

        world.scheduler.advance(by: 60)
        let afterAMinute = world.input.startedInputs.count
        world.scheduler.advance(by: 60)

        #expect(afterAMinute <= 8)
        #expect(world.input.startedInputs.count > afterAMinute)
        #expect(world.input.startedInputs.count - afterAMinute <= 3)
    }

    @Test("A start that fails is tried again by itself, after 1 s, then 2 s")
    func failedStartIsRetried() {
        let input = FakeAudioInput(availableInputs: [.deck])
        input.startFailures = 2
        let scheduler = FakeScheduler()
        let firstPress = FirstPress(audioInput: input, store: FakeStore(settings: Settings(inputID: "usb-deck")), scheduler: scheduler)
        firstPress.start()
        #expect(firstPress.state.input.status == .failed("The audio session is busy"))

        scheduler.advance(by: 1)
        #expect(firstPress.state.input.status == .failed("The audio session is busy"))

        scheduler.advance(by: 2)
        #expect(firstPress.state.input.status == .present)
        #expect(input.startedInputs.count == 3)
    }

    @Test("Coming to the foreground tries a failed start again at once")
    func foregroundRetries() {
        let input = FakeAudioInput(availableInputs: [.deck])
        input.startFailures = 1
        let firstPress = FirstPress(audioInput: input, store: FakeStore(settings: Settings(inputID: "usb-deck")), scheduler: FakeScheduler())
        firstPress.start()

        firstPress.cameToForeground()

        #expect(firstPress.state.input.status == .present)
    }

    @Test("Coming to the foreground while capturing leaves capture alone")
    func foregroundLeavesCaptureAlone() {
        let world = World()

        world.firstPress.cameToForeground()

        #expect(world.input.startedInputs.count == 1)
    }

    @Test("An interruption that never reports its end: capture is tried again after half a minute")
    func interruptionWithoutEnd() {
        let world = World()
        world.input.send(.interruptionBegan)

        world.scheduler.advance(by: 29)
        #expect(world.firstPress.state.input.status == .interrupted)

        world.scheduler.advance(by: 1)
        #expect(world.firstPress.state.input.status == .present)
    }

    @Test("While another app still holds the audio, the input stays shown as interrupted")
    func stillInterrupted() {
        let world = World()
        world.input.send(.interruptionBegan)
        world.input.startFailures = 1

        world.scheduler.advance(by: 30)

        #expect(world.firstPress.state.input.status == .interrupted)
    }

    @Test("A missing input and a denied permission are not tried again on a timer")
    func missingAndDeniedWait() {
        let world = World()
        world.input.unplug(AudioInputDevice.deck.id)
        let startsWhenMissing = world.input.startedInputs.count
        world.scheduler.advance(by: 120)
        #expect(world.input.startedInputs.count == startsWhenMissing)

        let input = FakeAudioInput(availableInputs: [.deck])
        input.startError = .permissionDenied
        let scheduler = FakeScheduler()
        let firstPress = FirstPress(audioInput: input, store: FakeStore(settings: Settings(inputID: "usb-deck")), scheduler: scheduler)
        firstPress.start()
        scheduler.advance(by: 120)
        #expect(input.startedInputs.count == 1)
    }
}
