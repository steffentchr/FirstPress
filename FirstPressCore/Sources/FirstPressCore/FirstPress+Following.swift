import Foundation

/// Following: a First Press without a deck shows and controls another First
/// Press on the same network, over the link First Press Menu uses (ADR-0005).
extension FirstPress {
    /// Called whenever having a deck, or a Session, may have changed. Without
    /// either, this First Press looks for another and stops being found;
    /// with one, the other way round.
    func followingMayHaveChanged() {
        guard isStarted else { return }
        if state.wantsToFollow {
            stopMenuServer()
            guard !follower.isStarted else { return }
            follower.onChange = { [weak self] link in
                self?.followed(link)
            }
            follower.start()
            followed(follower.state)
        } else {
            follower.stop()
            followed(follower.state)
            startMenuServer()
        }
    }

    private func followed(_ link: LinkState) {
        let wasPlaying = state.following?.isRecordPlaying == true
        let next = follower.isStarted ? link : nil
        if state.following != next { state.following = next }
        // As for a Record here: the screen wakes when one starts, and the
        // blank-after time starts when it ends.
        if wasPlaying != (next?.isRecordPlaying == true) { wakeScreen() }
    }

    /// Intent from the Rooms sheet while following: switch one of the
    /// followed First Press's Rooms on or off.
    public func switchFollowedRoom(_ id: MenuSnapshot.Room.ID, on: Bool) {
        follower.switchRoom(id, on: on)
    }

    /// Intent from the Rooms sheet while following: a volume slider let go,
    /// or stepped.
    public func setFollowedVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        follower.setVolume(volume, for: id)
    }

    /// Intent from the Rooms sheet while following: a volume slider moved
    /// while being dragged. Call `setFollowedVolume` on release.
    public func dragFollowedVolume(_ volume: Int, for id: MenuSnapshot.Room.ID) {
        follower.dragVolume(volume, for: id)
    }

    /// Intent from the Rooms sheet while following: switch the followed
    /// phone's own Phone output on or off.
    public func switchFollowedPhoneOutput(on: Bool) {
        follower.switchPhoneOutput(on: on)
    }
}
