import StreamplaceKit
import SwiftUI

/// The Apple TV remote: find and pair a TV, see what it's playing, open
/// that stream's chat, and control playback.
struct TVTab: View {
    @Environment(CompanionModel.self) private var model
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    TVSection()
                } footer: {
                    Text("Pick a stream on the Live tab and choose Play on TV to send it to your TV.")
                }
                .listRowBackground(Brand.surface)
            }
            .brandBackground()
            .navigationTitle("Apple TV")
            .navigationDestination(for: TVFollow.self) { _ in TVFollowScreen() }
            .streamplaceDestinations()
        }
    }
}

/// Navigation marker for "the stream the TV is playing, whatever it is".
struct TVFollow: Hashable {}

/// Chat for whatever the TV is playing. Follows the TV when it changes channel.
struct TVFollowScreen: View {
    @Environment(CompanionModel.self) private var model

    var body: some View {
        if !model.tvChats.sessions.isEmpty {
            // Stays up while the link to the TV is down, so drafts aren't lost.
            MultiviewRemoteScreen()
        } else if let np = model.companion.nowPlaying {
            StreamScreen(streamer: np.streamer).id(np.streamer.did)
        } else {
            ContentUnavailableView("Nothing playing on the TV", systemImage: "appletv",
                                   description: Text("Choose a stream on the Live tab to play it there."))
        }
    }
}

/// Discovery, pairing and now-playing controls for the TV.
struct TVSection: View {
    @Environment(CompanionModel.self) private var model
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        let client = model.companion
        switch client.state {
        case .idle:
            if client.discovered.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading) {
                        Text("Looking for Apple TVs…")
                        Text("Open Oxbow on your TV. Both devices need to be on the same Wi‑Fi.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let error = client.browseError {
                            Text(error).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            ForEach(client.discovered) { tv in
                Button {
                    code = ""
                    client.connect(to: tv)
                } label: {
                    HStack {
                        Label(tv.name, systemImage: "appletv")
                        Spacer()
                        Text(client.isPaired(tv) ? "Connect" : "Pair").foregroundStyle(Brand.link)
                    }
                }
            }

        case .connecting(let name):
            HStack(spacing: 12) { ProgressView(); Text("Connecting to \(name)…") }

        case .needsCode(let name, let message):
            VStack(alignment: .leading, spacing: 10) {
                Text("Pair with \(name)").font(.headline)
                Text("On your TV, choose “Pair iPhone or iPad”, then enter the 6-digit code.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message { Text(message).font(.caption).foregroundStyle(.orange) }
                HStack {
                    TextField("123456", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.title2.monospacedDigit())
                        .focused($codeFocused)
                        .onChange(of: code) { _, new in
                            code = String(new.filter(\.isNumber).prefix(CompanionProtocol.pairingCodeLength))
                            if code.count == CompanionProtocol.pairingCodeLength { client.submit(code: code) }
                        }
                    Button("Pair") { client.submit(code: code) }
                        .brandProminentButton()
                        .disabled(code.count != CompanionProtocol.pairingCodeLength)
                }
                Button("Cancel", role: .cancel) { model.disconnectTV() }.font(.caption)
            }
            .onAppear { codeFocused = true }

        case .connected(let welcome):
            ConnectedTVView(tvName: welcome.tvName)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Try Again") { client.disconnect(forget: false) }
            }
        }
    }
}

/// The connected TV as separate list rows: the TV, what it's playing (tap
/// for chat), and playback controls.
struct ConnectedTVView: View {
    @Environment(CompanionModel.self) private var model
    let tvName: String

    var body: some View {
        HStack {
            Label(tvName, systemImage: "appletv.fill").font(.headline)
            Spacer()
            Menu {
                Button("Disconnect") { model.disconnectTV() }
                Button("Unpair This TV", role: .destructive) { model.disconnectTV(unpair: true) }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("TV options")
            }
        }
        if let np = model.companion.nowPlaying {
            NavigationLink(value: TVFollow()) {
                VStack(alignment: .leading, spacing: 2) {
                    if let multiview = np.multiview {
                        Text("Now playing").font(.caption).foregroundStyle(.secondary)
                        Text("Multiview · \(multiview.tiles.count) streams").font(.subheadline).fontWeight(.semibold)
                        Text("\(multiview.tiles.map(model.name(of:)).joined(separator: ", ")) · controls and chat")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    } else {
                        Text("Now playing").font(.caption).foregroundStyle(.secondary)
                        Text(np.title).font(.subheadline).fontWeight(.semibold).lineLimit(2)
                        Text("@\(np.streamer.handle) · open chat").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Toggle(isOn: Binding(get: { np.chatOverlayVisible }, set: { model.setTVChatOverlay($0) })) {
                Label("Show Chat on TV", systemImage: "rectangle.righthalf.inset.filled")
            }
            Button(role: .destructive) { model.stopTV() } label: { Label("Stop Playback", systemImage: "stop.fill") }
        } else {
            Text("Nothing playing.").foregroundStyle(.secondary)
        }
    }
}
