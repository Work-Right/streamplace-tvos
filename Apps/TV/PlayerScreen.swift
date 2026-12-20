import AVKit
import StreamplaceKit
import SwiftUI

/// Full-screen live playback of one stream, with an optional chat panel. The
/// app model owns the session; this only shows it.
struct PlayerScreen: View {
    let session: StreamSession
    @Environment(TVAppModel.self) private var model
    @State private var showPicker = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LivePlayerView(controller: session.playback, pip: model.pip, actions: actions)
                .ignoresSafeArea()
                .onAppear { model.pip.didShowPlayer() }

            if model.chatOverlayVisible {
                ChatOverlay(room: session.room, pairedDevices: model.companion.connectedDevices.count)
                    .frame(width: 560)
                    .padding(.top, 60)
                    .padding(.trailing, 60)
                    .padding(.bottom, 220) // stay clear of the transport bar
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .allowsHitTesting(false) // chat is read-only on TV; focus stays on the player
            }

            if let problem = session.playback.problem {
                PlaybackProblemView(problem: problem, streamerName: session.displayName) {
                    session.playback.retry()
                }
            }
        }
        // The streamer is sending everyone elsewhere: count down, then switch channel.
        .teleportWatcher(session.room.state.activeTeleport, currentDID: session.did,
                         api: model.api, alignment: .topLeading) { target in
            model.play(target)
        }
        .animation(.easeInOut(duration: 0.25), value: model.chatOverlayVisible)
        .background(.black)
        .sheet(isPresented: $showPicker) {
            StreamPicker(excluding: [session.did]) { model.addPlayingToMultiview(with: $0) }
                .environment(model)
        }
    }

    private var actions: [LivePlayerView.Action] {
        let chat = model.chatOverlayVisible
        let full = !model.canJoinLineup()
        return [
            .init(title: chat ? "Hide Chat" : "Show Chat",
                  image: chat ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right") {
                model.setChatOverlay(!chat)
            },
            .init(title: full ? "Multiview Is Full" : "Add to Multiview", image: "rectangle.grid.2x2", disabled: full) {
                if model.lineupHasOthers { model.addPlayingToMultiview() } else { showPicker = true }
            },
        ]
    }
}

/// AVPlayerViewController for native tvOS transport controls, the info
/// panel, and Siri Remote gestures, with our own buttons in the transport bar.
struct LivePlayerView: UIViewControllerRepresentable {
    struct Action {
        let title: String
        let image: String
        var disabled = false
        let run: () -> Void
    }

    let controller: PlaybackController
    let pip: PictureInPicture
    let actions: [Action]

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = pip.controller(for: controller.player)
        vc.requiresLinearPlayback = false
        vc.transportBarCustomMenuItems = menuItems
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== controller.player { vc.player = controller.player }
        vc.transportBarCustomMenuItems = menuItems
    }

    func makeCoordinator() -> PictureInPicture { pip }

    /// Lets go of the player, which carries on in whatever shows it next.
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: PictureInPicture) {
        coordinator.release(vc)
    }

    private var menuItems: [UIAction] {
        actions.map { action in
            UIAction(title: action.title, image: UIImage(systemName: action.image),
                     attributes: action.disabled ? .disabled : []) { _ in action.run() }
        }
    }
}
