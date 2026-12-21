import SwiftUI
import UIKit
import FirstPressCore

/// The one screen shown while no Record plays. It asks for an input when
/// none is chosen or the chosen one isn't connected, and otherwise waits
/// quietly for a Record.
struct WaitingView: View {
    let firstPress: FirstPress
    let audioInput: AVAudioSessionInput
    /// Why an input is needed, or nil once the input is ready.
    let chooseInput: Page.Reason?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 24) {
            if let chooseInput {
                choosing(chooseInput)
            } else {
                waiting
            }
        }
        // The record fills the lower part of the artwork, so the words sit in
        // the orange above it.
        .padding(.horizontal, 32)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .tint(.white)
        .background { StartScreenArtwork() }
        // The start screen looks the same in every appearance.
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task(id: chooseInput) {
            // Listing the inputs needs the microphone, so ask here and not before.
            if chooseInput != nil { await audioInput.requestPermission() }
        }
    }

    private func choosing(_ reason: Page.Reason) -> some View {
        VStack(spacing: 16) {
            Image(systemName: reason == .notConnected ? "cable.connector.slash" : "cable.connector")
                .font(.system(size: 56))
            Text(reason == .noneChosen ? "Choose the input" : "The input isn't connected")
                .font(.title2.bold())
            Text(reason == .noneChosen
                 ? "Choose the record deck's input. First Press only listens to the input chosen here."
                 : "Check the cable, or choose another input.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85))
            InputNameMenu(firstPress: firstPress)
                .buttonStyle(.bordered)
            if audioInput.isPermissionDenied {
                Button("Allow microphone access") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if let following = firstPress.state.following {
                // No deck here: this phone follows one that has, once found.
                Text(following.isLocalNetworkDenied
                     ? "To follow First Press on another iPhone, allow local network access in Settings › Permissions."
                     : "Or open First Press on the iPhone by the record deck. This one will follow it.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 8)
            }
        }
    }

    private var waiting: some View {
        VStack(spacing: 16) {
            Text("Put on a record to start.")
                .font(.title2.bold())
            InputNameMenu(firstPress: firstPress)
                .font(.subheadline)
            // Only a problem is worth a word here; a ready input says nothing.
            if firstPress.state.input.status != .present {
                InputStatusView(input: firstPress.state.input)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.3), in: Capsule())
            }
        }
    }
}

/// The start screen's artwork (Design/StartScreen.svg) at its natural size,
/// centred and cropped to the screen: the same image and placement as the
/// launch screen in App/Info.plist, so launching doesn't jump.
struct StartScreenArtwork: View {
    var body: some View {
        Color("LaunchBackground")
            .overlay { Image("StartScreen") }
            .clipped()
            .ignoresSafeArea()
    }
}

/// Why the chosen input isn't capturing.
struct InputStatusView: View {
    let input: InputState

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .multilineTextAlignment(.center)
    }

    private var message: String {
        switch input.status {
        case .notChosen: "Choose the input in Settings."
        case .missing: "The chosen input isn't connected. Check the cable."
        case .present: ""
        case .quiet: "No audio is arriving from the input. Trying again…"
        case .interrupted: "Another app is using audio."
        case .permissionDenied: "First Press can't use the input. Allow microphone access in Settings › Permissions."
        case .unsupportedSampleRate(let rate): "The input runs at \(Int(rate)) Hz. First Press takes 44.1 or 48 kHz."
        case .failed(let reason): reason
        }
    }
}
