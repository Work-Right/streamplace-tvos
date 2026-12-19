import AVFoundation
import StreamplaceKit
import SwiftUI

@main
struct StreamplaceTVApp: App {
    @State private var model = TVAppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Live video should keep playing with the ambient audio session rules of a media app.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Brand.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.start()
            case .background: model.suspend()
            default: break
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        #if DEBUG
        if let streamers = MultiviewBench.requested {
            MultiviewBench(api: model.api, streamers: streamers)
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }
}

struct RootView: View {
    @Environment(TVAppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            BrowseView()
        }
        .fullScreenCover(item: $model.playing, onDismiss: {
            // Dismissed with the Menu/Back button (the binding is now nil), rather than
            // a remote stop (already cleaned up) or a channel switch (`playing` is the
            // new streamer, so the cover dismisses and re-presents; keep playing).
            if model.playing == nil, model.chatRoom != nil { model.stopPlayback() }
        }) { streamer in
            PlayerScreen(streamer: streamer)
                .environment(model)
        }
        .onOpenURL { url in
            // streamplace-tv://watch/<did-or-handle> (Top Shelf / deep links)
            guard url.host == "watch", let id = url.pathComponents.dropFirst().first else { return }
            let handle = model.streams.first { $0.author.did == id || $0.author.handle == id }?.author.handle ?? id
            model.play(ProfileRef(did: id, handle: handle))
        }
    }
}
