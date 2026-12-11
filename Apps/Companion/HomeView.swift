import StreamplaceKit
import SwiftUI

struct HomeView: View {
    @Environment(CompanionModel.self) private var model
    @Binding var selection: ProfileRef?
    @State private var showSignIn = false
    @State private var showSettings = false

    var body: some View {
        List(selection: $selection) {
            Section {
                TVSection(selection: $selection)
            } header: {
                Text("Apple TV")
            }

            Section {
                if let error = model.browseError, model.streams.isEmpty {
                    Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                } else if model.streams.isEmpty {
                    HStack { ProgressView(); Text("Finding live streams…").foregroundStyle(.secondary) }
                }
                ForEach(model.streams) { stream in
                    StreamRow(stream: stream, avatar: model.avatars[stream.author.did],
                              isOnTV: model.companion.nowPlaying?.streamer.did == stream.author.did)
                        .tag(stream.author)
                        .swipeActions(edge: .leading) {
                            if model.companion.connectedTVName != nil {
                                Button { model.playOnTV(stream.author) } label: { Label("Play on TV", systemImage: "appletv.fill") }
                                    .tint(Brand.accent)
                            }
                        }
                        .contextMenu {
                            if model.companion.connectedTVName != nil {
                                Button { model.playOnTV(stream.author) } label: { Label("Play on TV", systemImage: "appletv.fill") }
                            }
                            Button { selection = stream.author } label: { Label("Open Chat", systemImage: "bubble.left.and.bubble.right") }
                        }
                }
            } header: {
                Text("Live on \(model.nodeURL.host() ?? "Streamplace")")
            }
        }
        .refreshable { await model.refreshStreams() }
        .task(id: model.nodeURL) {
            while !Task.isCancelled {
                await model.refreshStreams()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let me = model.me {
                        Text("Signed in as @\(me.handle)")
                        Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
                    } else {
                        Button { showSignIn = true } label: { Label("Sign In", systemImage: "person.crop.circle") }
                    }
                    Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                } label: {
                    if let me = model.me {
                        AvatarView(url: me.avatar, name: me.name, size: 30)
                    } else {
                        Image(systemName: "person.crop.circle")
                    }
                }
                .accessibilityLabel("Account and settings")
            }
        }
        .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
        .sheet(isPresented: $showSettings) { CompanionSettingsView().environment(model) }
    }
}

struct StreamRow: View {
    let stream: LivestreamView
    let avatar: Author?
    let isOnTV: Bool

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: avatar?.avatar, name: avatar?.name ?? stream.author.handle, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(stream.title).font(.subheadline).fontWeight(.semibold).lineLimit(2)
                HStack(spacing: 6) {
                    Text(avatar?.name ?? "@\(stream.author.handle)")
                    if let activity = stream.activityLabel { Text("· \(activity)").foregroundStyle(Brand.accent) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Label("\(stream.viewers)", systemImage: "eye.fill").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                if isOnTV {
                    Image(systemName: "appletv.fill").foregroundStyle(Brand.accent).accessibilityLabel("Playing on your TV")
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Discovery, pairing and now-playing controls for the TV.
struct TVSection: View {
    @Environment(CompanionModel.self) private var model
    @Binding var selection: ProfileRef?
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
                        Text("Open Streamplace on your TV. Both devices need to be on the same Wi‑Fi.")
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
                        Text(client.isPaired(tv) ? "Connect" : "Pair").foregroundStyle(Brand.accent)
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
                        .buttonStyle(.borderedProminent)
                        .disabled(code.count != CompanionProtocol.pairingCodeLength)
                }
                Button("Cancel", role: .cancel) { client.disconnect() }.font(.caption)
            }
            .onAppear { codeFocused = true }

        case .connected(let welcome):
            ConnectedTVView(tvName: welcome.tvName, selection: $selection)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Try Again") { client.disconnect(forget: false) }
            }
        }
    }
}

struct ConnectedTVView: View {
    @Environment(CompanionModel.self) private var model
    let tvName: String
    @Binding var selection: ProfileRef?

    var body: some View {
        let np = model.companion.nowPlaying
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(tvName, systemImage: "appletv.fill").font(.headline)
                Spacer()
                Menu {
                    Button("Disconnect") { model.companion.disconnect() }
                    Button("Unpair This TV", role: .destructive) { model.companion.unpair() }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("TV options")
                }
            }
            if let np {
                Button {
                    model.followTV = true
                    selection = np.streamer
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Now playing").font(.caption).foregroundStyle(.secondary)
                        Text(np.title).font(.subheadline).fontWeight(.semibold).lineLimit(2)
                        Text("@\(np.streamer.handle)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                HStack {
                    Toggle(isOn: Binding(get: { np.chatOverlayVisible }, set: { model.setTVChatOverlay($0) })) {
                        Label("Chat on TV", systemImage: "rectangle.righthalf.inset.filled")
                    }
                    .toggleStyle(.button)
                    Spacer()
                    Button(role: .destructive) { model.stopTV() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.bordered)
                }
                .font(.caption)
            } else {
                Text("Nothing playing. Swipe right on a stream below to play it on the TV.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
