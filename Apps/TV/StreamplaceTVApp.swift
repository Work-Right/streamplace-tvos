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
        NavigationStack {
            BrowseView()
        }
        // One cover for everything that plays: switching stream, or between one
        // stream and several, happens inside it without interrupting playback.
        .fullScreenCover(isPresented: Binding(get: { model.isWatching }, set: { if !$0 { model.stopPlayback() } })) {
            WatchScreen().environment(model)
        }
        .onOpenURL { url in
            // streamplace-tv://watch/<did-or-handle> (Top Shelf / deep links)
            guard url.host == "watch", let id = url.pathComponents.dropFirst().first else { return }
            let handle = model.streams.first { $0.author.did == id || $0.author.handle == id }?.author.handle ?? id
            model.play(ProfileRef(did: id, handle: handle))
        }
    }
}

/// Whatever is playing: one stream, or several.
struct WatchScreen: View {
    @Environment(TVAppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.mode {
            case .single(let session): PlayerScreen(session: session)
            case .multiview: MultiviewScreen()
            case .idle: EmptyView()
            }
        }
    }
}
