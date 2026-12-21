import SwiftUI
import FirstPressCore

/// The app's root: the page the core names (choose input, waiting or Now
/// Playing) under a gear and a speaker icon. History is listed on Now
/// Playing, under the current Track.
///
/// The sheets hang off this view rather than off each page, so an open
/// Settings or Rooms sheet stays open when a Record starts or a Session ends
/// underneath it.
struct RootView: View {
    let firstPress: FirstPress
    let audioInput: AVAudioSessionInput
    @State private var showingSettings = false
    /// The open Rooms sheet, and whose Rooms it lists. Settled when it opens:
    /// a link that drops under it must not swap in this phone's own Rooms.
    @State private var roomsSheet: RoomsSheetKind?
    @State private var windowAppearance = WindowAppearance()

    private var page: Page { firstPress.state.page }

    /// White over the start screen's orange; the primary colour on Now Playing.
    private var iconColor: Color { showsTrack ? .primary : .white }

    /// Now Playing, here or on the First Press this one follows: the pages
    /// that take the appearance, where the start screen is always orange.
    private var showsTrack: Bool { page == .nowPlaying || page == .following }

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .chooseInput(let reason):
                    WaitingView(firstPress: firstPress, audioInput: audioInput, chooseInput: reason)
                case .waiting:
                    WaitingView(firstPress: firstPress, audioInput: audioInput, chooseInput: nil)
                case .nowPlaying:
                    NowPlayingView(firstPress: firstPress, play: firstPress.state.play)
                        .overlay(alignment: .top) {
                            if firstPress.state.isStreamDown { StreamDownLine() }
                        }
                case .following:
                    if let following = firstPress.state.following {
                        FollowingView(following: following)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.4), value: page)
            // The two icons are First Press's own row rather than toolbar items:
            // the system's bar buttons ignore a fade, and kiosk mode fades them.
            // The row always keeps its height, so nothing moves when they fade.
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    // Before any input is chosen, no Rooms are looked for yet.
                    if page != .chooseInput(.noneChosen) {
                        iconButton("Rooms", systemImage: "hifispeaker.2") {
                            roomsSheet = page == .following ? .followed : .own
                        }
                    }
                    iconButton("Settings", systemImage: "gearshape") { showingSettings = true }
                }
                .font(.title2)
                .buttonStyle(.plain)
                .foregroundStyle(iconColor)
                .frame(height: 44)
                .padding(.horizontal, 8)
                .kioskHidden(hidesControls)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingSettings) {
                SettingsView(firstPress: firstPress)
                    .screenBlanker(firstPress)
                    .preferredColorScheme(sheetColorScheme)
            }
            .sheet(item: $roomsSheet) { kind in
                Group {
                    switch kind {
                    case .followed: FollowedRoomsSheet(firstPress: firstPress)
                    case .own: RoomsSheet(firstPress: firstPress)
                    }
                }
                    .screenBlanker(firstPress)
                    .preferredColorScheme(sheetColorScheme)
            }
            .background { WindowReader { windowAppearance.attach($0) } }
        }
        .screenBlanker(firstPress)
        // Kiosk mode: no clock, battery or other status bar, and the home
        // indicator fades away until the screen is touched near it.
        .statusBarHidden(isKiosk)
        .persistentSystemOverlays(isKiosk ? .hidden : .automatic)
        // The start screen looks the same in every appearance, its status bar
        // included, so the window is held dark there.
        .onChange(of: windowColorScheme, initial: true) { _, scheme in
            windowAppearance.hold(scheme)
        }
    }

    /// A plain button takes only the touches on its glyph; this one takes
    /// the whole 44-point square around it.
    private func iconButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
    }

    private var isKiosk: Bool { firstPress.state.screen.isKiosk }
    private var appearance: Appearance { firstPress.state.screen.appearance }
    /// Dark on the start screen; the appearance on Now Playing, where nil
    /// (System) follows iOS.
    private var windowColorScheme: ColorScheme? {
        showsTrack ? appearance.colorScheme : .dark
    }
    /// The sheets' appearance. They inherit the window's, which is held dark
    /// on the start screen, so System is resolved to iOS's own setting.
    private var sheetColorScheme: ColorScheme {
        appearance.colorScheme ?? windowAppearance.system
    }
    private var hidesControls: Bool { firstPress.state.hidesControls }
}

private enum RoomsSheetKind: Identifiable {
    case own
    case followed
    var id: Self { self }
}

/// Shown over Now Playing while Rooms have nothing to fetch, so silent Rooms
/// have an explanation on the phone.
private struct StreamDownLine: View {
    var body: some View {
        Label("The Rooms can't reach First Press. Trying again…", systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.thinMaterial, in: Capsule())
    }
}

extension Appearance {
    /// Nil for System, so iOS's own setting applies.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension View {
    /// In kiosk mode Now Playing's icons fade out after 30 s without a touch,
    /// and any touch brings them back. They keep their place, so nothing on
    /// the screen moves.
    func kioskHidden(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
            .animation(.easeInOut(duration: 0.4), value: hidden)
    }
}
