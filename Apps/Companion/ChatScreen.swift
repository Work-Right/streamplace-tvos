import StreamplaceKit
import SwiftUI

/// Full chat for one stream, with a composer when signed in.
struct ChatScreen: View {
    let streamer: ProfileRef
    @Environment(CompanionModel.self) private var model
    @State private var draft = ""
    @State private var replyTo: ChatMessage?
    @State private var sending = false
    @State private var sendError: String?
    @State private var showSignIn = false
    /// Whether the reader is at (or within a few points of) the newest message.
    @State private var pinnedToBottom = true
    /// Messages that arrived while the reader was scrolled up.
    @State private var unseen = 0
    @FocusState private var composerFocused: Bool

    var body: some View {
        Group {
            if let room = model.chatRoom, room.streamer == streamer.did {
                messages(room)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) { composer }
        .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
    }

    private var title: String {
        model.chatRoom?.state.streamer?.name ?? "@\(streamer.handle)"
    }

    private var isOnTV: Bool { model.companion.nowPlaying?.streamer.did == streamer.did }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(title).font(.headline).lineLimit(1)
                if let room = model.chatRoom {
                    HStack(spacing: 4) {
                        switch room.connection {
                        case .live:
                            if room.state.isEnded {
                                Text("Stream ended")
                            } else {
                                Circle().fill(Brand.live).frame(width: 6, height: 6)
                                Text("\(room.state.viewerCount ?? 0) watching")
                            }
                        case .connecting: Text("Connecting…")
                        case .reconnecting: Text("Reconnecting…")
                        case .stopped: EmptyView()
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if model.companion.connectedTVName != nil {
                if isOnTV {
                    Menu {
                        let visible = model.companion.nowPlaying?.chatOverlayVisible ?? false
                        Button(visible ? "Hide Chat on TV" : "Show Chat on TV") { model.setTVChatOverlay(!visible) }
                        Button("Stop TV Playback", role: .destructive) { model.stopTV() }
                    } label: {
                        Image(systemName: "appletv.fill").accessibilityLabel("TV controls")
                    }
                } else {
                    Button { model.playOnTV(streamer) } label: {
                        Label("Play on TV", systemImage: "appletv")
                    }
                }
            }
        }
    }

    private func messages(_ room: ChatRoom) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let pinned = room.state.pinned {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "pin.fill").foregroundStyle(Brand.accent)
                            ChatMessageRow(message: pinned, avatarSize: 22, showReplyContext: false)
                        }
                        .font(.footnote)
                        .padding(12)
                        .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if room.messages.isEmpty, room.connection == .live {
                        Text("No messages yet. Start the conversation!")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    ForEach(room.messages) { message in
                        ChatMessageRow(message: message)
                            .font(.subheadline)
                            .id(message.id)
                            .contextMenu { menu(for: message) }
                            .swipeActions { Button("Reply") { startReply(message) } }
                            .onTapGesture(count: 2) { startReply(message) }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // Measure the real scroll position. (A sentinel row's onAppear/onDisappear
            // isn't reliable in a LazyVStack and reported "scrolled up" at the bottom.)
            .onScrollGeometryChange(for: Bool.self) { geo in
                // visibleRect is in content coordinates and already excludes the
                // bars and the composer inset. Short chats that fit count as bottom.
                geo.contentSize.height <= geo.visibleRect.height
                    || geo.visibleRect.maxY >= geo.contentSize.height - 40
            } action: { _, atBottom in
                pinnedToBottom = atBottom
                if atBottom { unseen = 0 }
            }
            // The lazy stack estimates row heights, so the bottom anchor lands short
            // when the history burst arrives. Settle on the real bottom once it has
            // been laid out.
            .task(id: room.messages.isEmpty) {
                guard !room.messages.isEmpty else { return }
                for _ in 0..<3 {
                    proxy.scrollTo("bottom", anchor: .bottom)
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
            .onChange(of: room.messages.last?.id) { _, _ in
                // Follow new messages only if the reader is already at the bottom.
                if pinnedToBottom {
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
                } else {
                    unseen += 1
                }
            }
            .overlay(alignment: .bottom) {
                if !pinnedToBottom {
                    Button {
                        withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Label(unseen > 0 ? "\(unseen) new message\(unseen == 1 ? "" : "s")" : "Jump to latest",
                              systemImage: "arrow.down")
                            .font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: pinnedToBottom)
            .overlay {
                if let error = room.state.lastError {
                    Text(error).font(.caption).padding(8).background(.thinMaterial, in: Capsule()).frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for message: ChatMessage) -> some View {
        Button { startReply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        Button { UIPasteboard.general.string = message.record.text } label: { Label("Copy Text", systemImage: "doc.on.doc") }
        if message.author.did == model.me?.did {
            Button(role: .destructive) {
                Task {
                    do { try await model.delete(message) } catch { sendError = error.localizedDescription }
                }
            } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func startReply(_ message: ChatMessage) {
        replyTo = message
        composerFocused = true
    }

    @ViewBuilder
    private var composer: some View {
        VStack(spacing: 6) {
            if let sendError {
                Text(sendError).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let replyTo {
                HStack {
                    Image(systemName: "arrowshape.turn.up.left.fill").foregroundStyle(Brand.accent)
                    Text("Replying to \(replyTo.author.name)").font(.caption).lineLimit(1)
                    Spacer()
                    Button { self.replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Cancel reply")
                }
                .foregroundStyle(.secondary)
            }
            if model.isSignedIn {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Send a message", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($composerFocused)
                        .submitLabel(.send)
                        .onSubmit(send)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                    Button(action: send) {
                        if sending { ProgressView() } else { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    }
                    .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                }
                if draft.count > ChatComposer.maxGraphemes - 40 {
                    Text("\(ChatComposer.maxGraphemes - draft.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(draft.count > ChatComposer.maxGraphemes ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                Button { showSignIn = true } label: {
                    Label("Sign in to chat", systemImage: "person.crop.circle.badge.plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft
        guard !sending, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sending = true
        sendError = nil
        Task {
            defer { sending = false }
            do {
                try await model.send(text, replyTo: replyTo)
                draft = ""
                replyTo = nil
                pinnedToBottom = true
                unseen = 0
            } catch OAuthError.sessionExpired {
                await model.signOut()
                sendError = OAuthError.sessionExpired.localizedDescription
            } catch {
                sendError = error.localizedDescription
            }
        }
    }
}
