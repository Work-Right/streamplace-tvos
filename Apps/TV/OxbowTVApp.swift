import AVFoundation
import StreamplaceKit
import SwiftUI

@main
struct OxbowTVApp: App {
    @State private var model = TVAppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        TVAppModel.setAudio(mixing: false)
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(model)
                .preferredColorScheme(.dark)
                // No tint: a tinted button gets white text on the tint when focused, too faint on
                // pink or blue. Untinted ones use the system's white focus with dark text.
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
        .fullScreenCover(isPresented: Binding(get: { model.isWatching }, set: { if !$0, model.isWatching { model.stopPlayback() } })) {
            WatchScreen().environment(model)
        }
        .onOpenURL { url in
            // oxbow-tv://watch/<did-or-handle>. Nothing emits these yet (no Top Shelf extension);
            // the scheme was streamplace-tv:// before ST-58, with no shipped users.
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
            case .idle, .pictureInPicture: EmptyView()
            }
        }
    }
}
