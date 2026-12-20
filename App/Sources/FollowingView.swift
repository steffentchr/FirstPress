import SwiftUI
import FirstPressCore

/// Shown while this First Press has no deck and follows another: that
/// phone's current Track and History, laid out as Now Playing.
///
/// After a drop-out a kept Track and History are greyed, with a line saying
/// this phone is looking for First Press again.
struct FollowingView: View {
    let following: LinkState
    @Environment(\.openURL) private var openURL

    @ScaledMetric(relativeTo: .headline) private var rowHeight: CGFloat = 76

    private var isGreyed: Bool { following.connection == .cantBeReached }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        CurrentTrackView(track: track)
                        if let line {
                            Text(line)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                    .frame(height: max(geometry.size.height - 2 * rowHeight, 0))
                    LazyVStack(spacing: 0) {
                        ForEach(Array(following.history.enumerated()), id: \.offset) { _, track in
                            Button {
                                openURL(track.spotifySearchURL)
                            } label: {
                                PlayRow(track: track)
                                    .padding(.horizontal)
                                    .frame(height: rowHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .top) { Divider().padding(.leading) }
                            .accessibilityHint("Searches Spotify for this Track")
                        }
                    }
                    .opacity(0.55)
                }
                .opacity(isGreyed ? 0.5 : 1)
                .animation(.easeInOut(duration: 0.3), value: isGreyed)
            }
            .scrollIndicators(.hidden)
            .clipShape(Rectangle())
        }
    }

    private var track: Track? {
        if case .track(let track) = following.showing { return track }
        return nil
    }

    /// What the other First Press is doing, where a Track alone doesn't say.
    private var line: String? {
        if following.showsLineBeneathTrack { return "Looking for First Press on the other iPhone…" }
        switch following.showing {
        case .track, .notFound: return nil
        case .waitingForRecord: return "Following First Press on the other iPhone. Put on a record to start."
        case .recordNotIdentified: return "A record is playing."
        case .betweenSides(let lastTrack):
            return lastTrack.map { "Between sides. Last: \($0.title) by \($0.artist)." } ?? "Between sides."
        case .needsUpdate: return "Update First Press on this iPhone to follow the other one."
        }
    }
}

/// The Rooms sheet while following: the other First Press's Rooms and its
/// Phone output, switched and set there. Nothing here changes this phone.
struct FollowedRoomsSheet: View {
    let firstPress: FirstPress

    var body: some View {
        let following = firstPress.state.following ?? LinkState()
        FirstPressSheet(title: "Rooms") {
            List {
                if !following.canControl {
                    Text("Looking for First Press on the other iPhone…")
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                if let phoneOutput = following.phoneOutput {
                    CheckboxRow(
                        name: "The other iPhone",
                        isOn: phoneOutput.isOn,
                        toggle: { firstPress.switchFollowedPhoneOutput(on: !phoneOutput.isOn) }
                    ) {
                        Text(phoneOutput.route.map { "Plays on \($0.label)." } ?? "Its speaker, earphones or AirPlay")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(following.rooms) { room in
                    FollowedRoomRow(room: room, firstPress: firstPress)
                }
            }
            .listRowBackground(Color.clear)
            .disabled(!following.canControl)
        }
    }
}

private struct FollowedRoomRow: View {
    let room: MenuSnapshot.Room
    let firstPress: FirstPress

    var body: some View {
        CheckboxRow(name: room.name, isOn: room.isOn, toggle: { firstPress.switchFollowedRoom(room.id, on: !room.isOn) }) {
            if let marker = room.marker {
                Label(marker.text, systemImage: marker.symbolName)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if room.isOn {
                HStack(spacing: 10) {
                    Image(systemName: room.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Slider(
                        value: Binding(
                            get: { Double(room.volume) },
                            set: { firstPress.dragFollowedVolume(Int($0.rounded()), for: room.id) }
                        ),
                        in: 0...100,
                        step: 1,
                        onEditingChanged: { editing in
                            // Let go: the last volume goes at once.
                            guard !editing,
                                  let volume = firstPress.state.following?.rooms.first(where: { $0.id == room.id })?.volume
                            else { return }
                            firstPress.setFollowedVolume(volume, for: room.id)
                        }
                    )
                    .accessibilityLabel("Volume")
                    Text("\(room.volume)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
        }
    }
}
