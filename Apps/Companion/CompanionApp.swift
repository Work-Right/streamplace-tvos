import StreamplaceKit
import SwiftUI

@main
struct CompanionApp: App {
    @State private var model = CompanionModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CompanionRootView()
                .environment(model)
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
}

struct CompanionRootView: View {
    @Environment(CompanionModel.self) private var model
    @State private var selection: ProfileRef?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            HomeView(selection: $selection)
                .navigationTitle("Streamplace")
        } detail: {
            if let target = selection {
                ChatScreen(streamer: target)
                    .id(target.did)
            } else {
                ContentUnavailableView {
                    Label("Pick a stream", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Connect to your Apple TV to follow along, or choose a live stream to open its chat.")
                }
            }
        }
        .onChange(of: model.companion.nowPlaying) { _, np in
            model.tvNowPlayingChanged()
            // Follow the TV: open its chat automatically.
            if model.followTV, let np { selection = np.streamer }
        }
        .onChange(of: selection) { _, target in
            if let target {
                // Picking a different stream than the TV's means "just chat here".
                if let tv = model.companion.nowPlaying?.streamer, tv.did != target.did { model.followTV = false }
                if model.chatTarget?.did != target.did {
                    let node = model.companion.nowPlaying?.streamer.did == target.did ? model.companion.nowPlaying?.nodeURL : nil
                    model.openChat(target, nodeURL: node)
                }
            } else {
                model.closeChat()
            }
        }
        .onChange(of: model.companion.state) { _, state in
            guard case .connected(let welcome) = state else { return }
            model.adoptTVNode(welcome.nodeURL)
            #if DEBUG
            // -SPPlayOnTV <did>: once connected, ask the TV to play this streamer.
            if let did = UserDefaults.standard.string(forKey: "SPPlayOnTV") {
                UserDefaults.standard.removeObject(forKey: "SPPlayOnTV")
                model.playOnTV(ProfileRef(did: did, handle: UserDefaults.standard.string(forKey: "SPPlayOnTVHandle") ?? did))
            }
            #endif
        }
        #if DEBUG
        .onChange(of: model.companion.discovered) { _, tvs in
            // -SPPairCode <code>: pair with the first TV found (simulator testing).
            if let code = UserDefaults.standard.string(forKey: "SPPairCode"), let tv = tvs.first,
               case .idle = model.companion.state {
                UserDefaults.standard.removeObject(forKey: "SPPairCode")
                model.companion.connect(to: tv, code: code)
            }
        }
        .onAppear {
            // -SPOpenChat <did-or-handle>: open a chat directly (simulator testing).
            if let target = UserDefaults.standard.string(forKey: "SPOpenChat") {
                selection = ProfileRef(did: target, handle: target)
            }
        }
        #endif
    }
}
