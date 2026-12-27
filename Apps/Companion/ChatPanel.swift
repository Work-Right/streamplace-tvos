import StreamplaceKit
import SwiftUI

/// The chat for one stream: messages plus a composer when signed in.
/// The stream page hosts it under the video (or beside it on iPad).
struct ChatPanel: View {
    let streamer: ProfileRef
    let room: ChatRoom
    @Environment(CompanionModel.self) private var model
    @Binding var draft: ChatDraft
    @State private var sendError: String?
    @State private var showSignIn = false
    @State private var permissions = ChatPermissions()
    @State private var reporting: ChatMessage?
    @State private var confirming: Confirmation?
    /// Whether the reader is at (or within a few points of) the newest message.
    @State private var pinnedToBottom = true
    /// Set while returning to the newest message after the chat got shorter.
    @State private var settlingHeight: CGFloat?
    /// The last measured position, applied to `pinnedToBottom` when settling ends.
    @State private var atBottom = true
    /// The reader's finger is moving the chat (or it's coasting): never scroll under it.
    @State private var readerScrolling = false
    /// Messages that arrived while the reader was scrolled up.
    @State private var unseen = 0
    @FocusState private var composerFocused: Bool
    /// Shift+Return was just pressed on a hardware keyboard: the next new line is meant.
    @State private var wantsNewLine = false

    var body: some View {
        messages(room)
            .safeAreaInset(edge: .bottom) { composer }
            .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
            .sheet(item: $reporting) { ReportSheet(message: $0).environment(model) }
            .confirmationDialog(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { c in
                Button(c.action, role: .destructive) { perform(c) }
            } message: { c in
                Text(c.messageText)
            }
            .task(id: "\(model.me?.did ?? "")|\(streamerDID ?? "")") {
                permissions = await model.chatPermissions(streamer: streamerDID ?? "")
            }
    }

    private struct ScrollPlace: Equatable {
        let atBottom: Bool
        let height: CGFloat
    }

    private var streamerDID: String? {
        room.state.streamer?.did ?? (streamer.did.hasPrefix("did:") ? streamer.did : nil)
    }

    /// A destructive moderation action awaiting confirmation.
    struct Confirmation: Identifiable {
        enum Kind { case block, ban }
        let kind: Kind
        let message: ChatMessage
        var id: String { "\(kind)-\(message.id)" }
        var title: String { kind == .block ? "Block @\(message.author.handle)?" : "Ban @\(message.author.handle) from this chat?" }
        var action: String { kind == .block ? "Block" : "Ban" }
        var messageText: String {
            kind == .block
                ? "You won't see their messages, and they can't interact with you on Bluesky."
                : "They won't be able to send messages in this chat. A ban is a Bluesky block from the streamer's account, so it applies across Bluesky too."
        }
    }

    private func perform(_ c: Confirmation) {
        Task {
            do {
                switch c.kind {
                case .block: try await model.block(c.message.author.did)
                case .ban:
                    guard let client = model.authClient, let streamerDID else { return }
                    try await client.ban(c.message.author.did, in: streamerDID)
                }
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    private func moderate(_ action: @escaping (AuthenticatedClient, String) async throws -> Void) {
        guard let client = model.authClient, let streamerDID else { return }
        Task {
            do { try await action(client, streamerDID) } catch { sendError = error.localizedDescription }
        }
    }

    private func connectionBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func messages(_ room: ChatRoom) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch room.connection {
                    case .connecting:
                        connectionBanner("Connecting…")
                    case .reconnecting:
                        connectionBanner("Reconnecting…")
                    case .live, .stopped:
                        EmptyView()
                    }
                    if let pinned = room.state.pinned, !model.blockedLocally.contains(pinned.author.did) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "pin.fill").foregroundStyle(Brand.link)
                            ChatMessageRow(message: pinned, avatarSize: 22, showReplyContext: false)
                        }
                        .font(.footnote)
                        .padding(12)
                        .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    ForEach(room.messages.filter { !model.blockedLocally.contains($0.author.did) }) { message in
                        if message.isSystem {
                            // A client-made notice (e.g. a teleport arrival): nothing to reply to or moderate.
                            ChatMessageRow(message: message).font(.subheadline).id(message.id)
                        } else {
                            // A blocked author's text stays hidden when quoted as reply context too.
                            ChatMessageRow(message: message,
                                           showReplyContext: !model.blockedLocally.contains(message.replyTo?.author.did ?? ""))
                                .font(.subheadline)
                                .id(message.id)
                                .contextMenu { menu(for: message) }
                                .swipeActions { Button("Reply") { startReply(message) } }
                                .onTapGesture(count: 2) { startReply(message) }
                        }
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
            .onScrollGeometryChange(for: ScrollPlace.self) { geo in
                // visibleRect is in content coordinates and already excludes the
                // bars and the composer inset. Short chats that fit count as bottom.
                ScrollPlace(atBottom: geo.contentSize.height <= geo.visibleRect.height
                                || geo.visibleRect.maxY >= geo.contentSize.height - 40,
                            height: geo.visibleRect.height)
            } action: { old, new in
                if pinnedToBottom, !readerScrolling, new.height < old.height - 1 {
                    // The chat got shorter (the video box above it opened); the reader
                    // didn't scroll up, so stay on the newest message. `atBottom` only
                    // turns false in a later callback, so don't wait for it here.
                    settlingHeight = new.height
                }
                atBottom = new.atBottom
                if settlingHeight == nil || atBottom { applyPosition() }
            }
            .onScrollPhaseChange { _, phase in
                readerScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                if readerScrolling, settlingHeight != nil {
                    settlingHeight = nil
                    applyPosition()
                }
            }
            // One scroll isn't enough while the new height is still being laid out.
            .task(id: settlingHeight) {
                guard settlingHeight != nil else { return }
                for _ in 0..<3 {
                    proxy.scrollTo("bottom", anchor: .bottom)
                    try? await Task.sleep(for: .milliseconds(120))
                    if Task.isCancelled { return }
                }
                settlingHeight = nil
                applyPosition()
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
                    .brandProminentButton()
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: pinnedToBottom)
            // Over the list, not in it: anchored to the bottom, the lazy stack
            // didn't draw this when it was the only row.
            .overlay {
                if room.messages.isEmpty, room.connection == .live {
                    Text("No messages yet. Start the conversation!")
                        .font(.footnote).foregroundStyle(.secondary).padding()
                }
            }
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
        } else if model.isSignedIn {
            if permissions.canModerate {
                Section("Moderate") {
                    if permissions.canPin {
                        Button { moderate { try await $0.pin(message.uri, in: $1) } } label: { Label("Pin Message", systemImage: "pin") }
                    }
                    if permissions.canHide {
                        Button { moderate { try await $0.hide(message.uri, in: $1) } } label: { Label("Hide Message", systemImage: "eye.slash") }
                    }
                    if permissions.canBan, message.author.did != streamerDID {
                        Button(role: .destructive) { confirming = Confirmation(kind: .ban, message: message) } label: {
                            Label("Ban from Chat", systemImage: "nosign")
                        }
                    }
                }
            }
            Button { reporting = message } label: { Label("Report…", systemImage: "exclamationmark.bubble") }
            Button(role: .destructive) { confirming = Confirmation(kind: .block, message: message) } label: {
                Label("Block @\(message.author.handle)", systemImage: "hand.raised")
            }
        }
    }

    private func applyPosition() {
        pinnedToBottom = atBottom
        if atBottom { unseen = 0 }
    }

    private func startReply(_ message: ChatMessage) {
        draft.replyTo = message
        composerFocused = true
    }

    @ViewBuilder
    private var composer: some View {
        VStack(spacing: 6) {
            if let sendError {
                Text(sendError).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let replyTo = draft.replyTo {
                HStack {
                    Image(systemName: "arrowshape.turn.up.left.fill").foregroundStyle(Brand.link)
                    Text("Replying to \(replyTo.author.name)").font(.caption).lineLimit(1)
                    Spacer()
                    Button { draft.replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Cancel reply")
                }
                .foregroundStyle(.secondary)
            }
            if model.isSignedIn {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Send a message", text: $draft.text, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($composerFocused)
                        .accessibilityIdentifier("messageText")
                        .submitLabel(.send)
                        .onSubmit(send)
                        .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                            wantsNewLine = press.modifiers.contains(.shift)
                            return .ignored
                        }
                        .onChange(of: draft.text) { old, new in
                            defer { wantsNewLine = false }
                            guard composerFocused, !wantsNewLine, let text = ChatDraft.returnPressed(from: old, to: new) else { return }
                            draft.text = text
                            send()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                    Button(action: send) {
                        if draft.sending != nil { ProgressView() } else { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    }
                    .disabled(draft.sending != nil || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("sendMessage")
                }
                if draft.text.count > ChatComposer.maxGraphemes - 40 {
                    Text("\(ChatComposer.maxGraphemes - draft.text.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(draft.text.count > ChatComposer.maxGraphemes ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                Button { showSignIn = true } label: {
                    Label("Sign in to chat", systemImage: "person.crop.circle.badge.plus").frame(maxWidth: .infinity)
                }
                .brandProminentButton()
                .controlSize(.large)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        guard let message = draft.startSending() else { return }
        sendError = nil
        Task {
            do {
                try await model.send(message, in: room, to: streamer)
                draft.finishSending(succeeded: true)
                pinnedToBottom = true
                unseen = 0
            } catch OAuthError.sessionExpired {
                draft.finishSending(succeeded: false)
                await model.signOut()
                sendError = OAuthError.sessionExpired.localizedDescription
            } catch {
                draft.finishSending(succeeded: false)
                sendError = error.localizedDescription
            }
        }
    }
}

/// Report a chat message to the node's moderators.
struct ReportSheet: View {
    let message: ChatMessage
    @Environment(CompanionModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ReportReason.spam
    @State private var details = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ChatMessageRow(message: message, avatarSize: 22, showReplyContext: false).font(.footnote)
                }
                .listRowBackground(Brand.surface)
                Section("Reason") {
                    Picker("Reason", selection: $reason) {
                        ForEach(ReportReason.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .listRowBackground(Brand.surface)
                Section("Details (optional)") {
                    TextField("Anything moderators should know", text: $details, axis: .vertical).lineLimit(2...5)
                }
                .listRowBackground(Brand.surface)
                if let error {
                    Section { Text(error).foregroundStyle(.red) }.listRowBackground(Brand.surface)
                }
            }
            .brandBackground()
            .navigationTitle("Report Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { send() }.disabled(sending)
                }
            }
        }
    }

    private func send() {
        sending = true
        Task {
            defer { sending = false }
            do {
                try await model.report(message, reason: reason, details: details)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
