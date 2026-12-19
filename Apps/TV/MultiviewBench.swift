#if DEBUG
import AVFoundation
import AVKit
import StreamplaceKit
import SwiftUI

/// Plays several streams at once and prints what the hardware managed, to find
/// out how many tiles an Apple TV model can take.
///
/// `-SPMultiviewBench <did,did,…>` starts it. Lines start with `BENCH`; read
/// them with `devicectl device process launch --console`.
struct MultiviewBench: View {
    let api: StreamplaceAPI
    let streamers: [String]
    @State private var runner = BenchRunner()
    @Environment(\.scenePhase) private var scenePhase

    static var requested: [String]? {
        guard let raw = UserDefaults.standard.string(forKey: "SPMultiviewBench") else { return nil }
        let dids = raw.split(separator: ",").map(String.init)
        return dids.isEmpty ? nil : dids
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black
                ForEach(Array(runner.players.enumerated()), id: \.offset) { i, player in
                    let full = runner.fullScreen == i
                    let w = geo.size.width / 2, h = geo.size.height / 2
                    Group {
                        if full, runner.nativePlayer {
                            VideoPlayer(player: player)
                        } else {
                            PlayerLayerView(player: player)
                        }
                    }
                    .frame(width: full ? geo.size.width : w, height: full ? geo.size.height : h)
                    .offset(x: full ? 0 : CGFloat(i % 2) * w, y: full ? 0 : CGFloat(i / 2) * h)
                    .zIndex(full ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.35), value: runner.fullScreen)
        .task { await runner.run(urls: streamers.map { api.hlsURL(streamer: $0) }) }
        .onChange(of: scenePhase) { old, new in
            print("BENCH scene \(old) -> \(new)")
            if new == .background { runner.suspend() }
            if new == .active, old != .active { runner.resume() }
        }
    }
}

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

@MainActor
@Observable
private final class BenchRunner {
    private(set) var players: [AVPlayer] = []
    private(set) var fullScreen: Int?
    /// Whether the full-screen tile is shown by the system player instead of a layer.
    private(set) var nativePlayer = false
    private var urls: [URL] = []
    private var suspended = false

    func run(urls: [URL]) async {
        guard players.isEmpty else { return }
        self.urls = urls
        players = urls.map { _ in
            let p = AVPlayer()
            p.isMuted = true
            return p
        }
        load()
        let start = ContinuousClock.now
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            tick += 1
            guard !suspended else { continue }
            if tick % 15 == 0 {
                let next = (tick / 15) % players.count
                for (i, p) in players.enumerated() { p.isMuted = i != next }
                print("BENCH t=\(tick) audible=\(next)")
            }
            // Every minute: 20 s full screen, alternating layer and system player.
            switch tick % 60 {
            case 30:
                nativePlayer = (tick / 60) % 2 == 1
                fullScreen = (tick / 60) % players.count
                print("BENCH t=\(tick) fullscreen=\(fullScreen!) native=\(nativePlayer)")
            case 50:
                print("BENCH t=\(tick) fullscreen off")
                fullScreen = nil
            default: break
            }
            if tick % 10 == 0 { report(elapsed: start.duration(to: .now)) }
        }
    }

    func suspend() {
        suspended = true
        for p in players { p.replaceCurrentItem(with: nil) }
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        load()
    }

    private func load() {
        for (p, url) in zip(players, urls) {
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 4
            p.replaceCurrentItem(with: item)
            p.play()
        }
    }

    private func report(elapsed: Duration) {
        let thermal = ["nominal", "fair", "serious", "critical"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
        print("BENCH --- \(elapsed.components.seconds)s thermal=\(thermal) free=\(os_proc_available_memory() / 1_048_576)MB")
        for (i, p) in players.enumerated() {
            guard let item = p.currentItem else { print("BENCH tile=\(i) no item"); continue }
            let events = item.accessLog()?.events ?? []
            let stalls = events.reduce(0) { $0 + max(0, $1.numberOfStalls) }
            let dropped = events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }
            let watched = events.reduce(0.0) { $0 + max(0, $1.durationWatched) }
            let fps = item.tracks.map(\.currentVideoFrameRate).max() ?? 0
            let size = item.presentationSize
            let errors = item.errorLog()?.events.count ?? 0
            let state = ["paused", "waiting", "playing"][min(2, p.timeControlStatus.rawValue)]
            print(String(format: "BENCH tile=%d %@ %.0fx%.0f fps=%.1f stalls=%d dropped=%d watched=%.0f events=%d errors=%d err=%@",
                         i, state, size.width, size.height, fps, stalls, dropped, watched, events.count, errors,
                         item.error?.localizedDescription ?? "-"))
        }
    }
}
#endif
