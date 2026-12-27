import AVFoundation
import StreamplaceKit
import SwiftUI

/// Video only, no controls.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

/// One stream in a multiview: video, who it is, and whether you hear it.
/// Everything here is read-only; the button around it handles the remote.
struct MultiviewTile: View {
    let session: StreamSession
    let isAudible: Bool
    let isFocused: Bool
    /// True for a while after the remote is used.
    let showsDetails: Bool
    let isFullScreen: Bool

    var body: some View {
        ZStack {
            Color.black
            PlayerLayerView(player: session.playback.player)
            if let problem = session.playback.problem {
                TileProblem(problem: problem, name: session.displayName)
            } else if !session.playback.isPlaying {
                ProgressView()
            }
        }
        .overlay(alignment: .bottomLeading) { label }
        .overlay {
            if !isFullScreen {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Brand.accent, lineWidth: 6)
                    .opacity(isFocused ? (showsDetails ? 1 : 0.35) : 0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isFullScreen ? 0 : 10))
        .animation(.easeOut(duration: 0.2), value: isFocused)
        .animation(.easeOut(duration: 0.3), value: showsDetails)
    }

    /// The speaker always shows on the stream you hear; names only while the
    /// remote is in use, so they don't sit over the video.
    @ViewBuilder
    private var label: some View {
        if isAudible || showsDetails {
            HStack(spacing: 10) {
                Image(systemName: isAudible ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .foregroundStyle(isAudible ? .primary : .secondary)
                if showsDetails { Text(session.displayName).lineLimit(1) }
            }
            .foregroundStyle(isAudible ? Brand.onAccent : .white)
            .font(.system(size: 22, weight: .semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isAudible ? AnyShapeStyle(Brand.sky) : AnyShapeStyle(.black.opacity(0.6)), in: Capsule())
            .padding(isFullScreen ? 60 : 14)
            .transition(.opacity)
        }
    }
}

/// What's wrong with a tile's stream, small enough for the strip. It can't
/// take focus: "Try Again" is in the tile's hold menu.
private struct TileProblem: View {
    let problem: PlaybackController.Problem
    let name: String

    var body: some View {
        VStack(spacing: 10) {
            switch problem {
            case .offline:
                ProgressView()
                Text("\(name) is offline")
            case .ended:
                Image(systemName: "flag.checkered")
                Text("\(name)’s stream has ended")
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                Text("Can’t play \(name)")
            }
        }
        .font(.system(size: 22, weight: .semibold))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.75))
    }
}
