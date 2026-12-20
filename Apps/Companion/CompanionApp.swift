import AVFoundation
import StreamplaceKit
import SwiftUI

@main
struct CompanionApp: App {
    @State private var model = CompanionModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system

    init() {
        // Video plays with the ringer switch on silent, and keeps going in
        // Picture in Picture after the viewer leaves the app.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Brand.accent)
                .preferredColorScheme(appearance.colorScheme)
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

struct RootView: View {
    enum Tab: Hashable { case live, search, tv, account }

    @Environment(CompanionModel.self) private var model
    @State private var tab = Tab.live
    @State private var livePath = NavigationPath()
    @State private var tvPath = NavigationPath()
    @State private var searchPath = NavigationPath()

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Live", systemImage: "play.tv", value: Tab.live) {
                LiveTab(path: $livePath)
            }
            SwiftUI.Tab("Apple TV", systemImage: "appletv", value: Tab.tv) {
                TVTab(path: $tvPath)
            }
            SwiftUI.Tab("Account", systemImage: "person.crop.circle", value: Tab.account) {
                AccountTab()
            }
            SwiftUI.Tab("Search", systemImage: "magnifyingglass", value: Tab.search, role: .search) {
                SearchTab(path: $searchPath)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .alert("Stop the stream on your TV?", isPresented: Bindable(model).isConfirmingStopTV) {
            Button("Stop", role: .destructive) { model.stopTV(confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This closes the small window and disconnects this device. To watch again, open Streamplace on your TV.")
        }
        .onChange(of: model.companion.nowPlaying) { _, _ in model.syncTVChats() }
        // The TV's server can change while we're connected.
        .onChange(of: model.companion.nowPlaying?.nodeURL) { _, url in
            if let url { model.adoptTVNode(url) }
        }
        .onChange(of: model.companion.nowPlayingIsCurrent) { _, _ in model.syncTVChats() }
        .onChange(of: model.companion.state) { _, state in
            guard case .connected(let welcome) = state else { return model.syncTVChats() }
            model.adoptTVNode(welcome.nodeURL)
            model.syncTVChats()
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
            // -SPPairCode <code>: pair with the first TV found, or with the one called
            // -SPPairTV <name>, so a real TV on the network is left alone (simulator testing).
            let wanted = UserDefaults.standard.string(forKey: "SPPairTV")
            if let code = UserDefaults.standard.string(forKey: "SPPairCode"), let tv = tvs.first(where: { wanted == nil || $0.name == wanted }),
               case .idle = model.companion.state {
                UserDefaults.standard.removeObject(forKey: "SPPairCode")
                model.companion.connect(to: tv, code: code)
            }
        }
        .onAppear {
            // -SPOpenChat <did-or-handle>: open a stream directly (simulator testing).
            if let target = UserDefaults.standard.string(forKey: "SPOpenChat") {
                tab = .live
                livePath.append(ProfileRef(did: target, handle: target))
            }
            // -SPTab tv|account|search: start on another tab (screenshots).
            switch UserDefaults.standard.string(forKey: "SPTab") {
            case "tv":
                tab = .tv
                // -SPOpenTVChat YES: go straight to the page for what the TV plays.
                if UserDefaults.standard.bool(forKey: "SPOpenTVChat") { tvPath.append(TVFollow()) }
            case "account": tab = .account
            case "search": tab = .search
            default: break
            }
        }
        #endif
    }
}

/// The app's light/dark setting (Account tab). `system` follows iOS.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "place.stream.appearance"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var label: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
