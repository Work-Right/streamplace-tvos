import AVKit
import StreamplaceKit
import SwiftUI

/// Full-screen live playback with an optional chat panel.
struct PlayerScreen: View {
    let streamer: ProfileRef
    @Environment(TVAppModel.self) private var model
    @State private var playback = PlaybackController()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LivePlayerView(controller: playback, chatVisible: model.chatOverlayVisible) {
                model.setChatOverlay(!model.chatOverlayVisible)
            }
            .ignoresSafeArea()

            if model.chatOverlayVisible, let room = model.chatRoom {
                ChatOverlay(room: room, pairedDevices: model.companion.connectedDevices.count)
                    .frame(width: 560)
                    .padding(.top, 60)
                    .padding(.trailing, 60)
                    .padding(.bottom, 220) // stay clear of the transport bar
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .allowsHitTesting(false) // chat is read-only on TV; focus stays on the player
            }

            if let problem = playback.problem {
                PlaybackProblemView(problem: problem, streamerName: displayName) {
                    playback.retry()
                }
            }
        }
        // The streamer is sending everyone elsewhere: count down, then switch channel.
        .teleportWatcher(model.chatRoom?.state.activeTeleport,
                         currentDID: model.chatRoom?.state.streamer?.did ?? streamer.did,
                         api: model.api, alignment: .topLeading) { target in
            model.play(target)
        }
        .animation(.easeInOut(duration: 0.25), value: model.chatOverlayVisible)
        .background(.black)
        .onAppear {
            playback.load(url: model.api.hlsURL(streamer: streamer.did), title: model.title(for: streamer), subtitle: displayName)
        }
        .onChange(of: streamer) { _, new in
            playback.load(url: model.api.hlsURL(streamer: new.did), title: model.title(for: new), subtitle: "@\(new.handle)")
        }
        .onChange(of: model.chatRoom?.state.livestream?.record.title) { _, _ in
            playback.updateMetadata(title: model.title(for: streamer), subtitle: displayName)
            model.publishNowPlaying()
        }
        .onChange(of: model.chatRoom?.state.isEnded, initial: true) { old, ended in
            if ended == true {
                playback.markEnded()
            } else if old == true, playback.problem == .ended {
                // The streamer went live again (new livestream record without endedAt).
                playback.retry()
            }
        }
        .onDisappear { playback.stop() }
    }

    private var displayName: String {
        model.chatRoom?.state.streamer?.name ?? "@\(streamer.handle)"
    }
}

/// AVPlayerViewController for native tvOS transport controls, the info
/// panel, and Siri Remote gestures. Adds a "Chat" toggle to the transport bar.
struct LivePlayerView: UIViewControllerRepresentable {
    let controller: PlaybackController
    let chatVisible: Bool
    let toggleChat: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = controller.player
        vc.requiresLinearPlayback = false
        vc.transportBarCustomMenuItems = [chatAction()]
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== controller.player { vc.player = controller.player }
        vc.transportBarCustomMenuItems = [chatAction()]
    }

    private func chatAction() -> UIAction {
        UIAction(title: chatVisible ? "Hide Chat" : "Show Chat",
                 image: UIImage(systemName: chatVisible ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")) { _ in
            toggleChat()
        }
    }
}

