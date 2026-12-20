import StreamplaceKit
import SwiftUI

/// Read-only chat panel shown over the video. Typing on a TV is painful, so
/// the footer points viewers at the iPhone/iPad companion.
struct ChatOverlay: View {
    let room: ChatRoom
    let pairedDevices: Int
    /// Whose chat this is, when several streams are showing.
    var name: String?

    /// The TV shows the newest messages only; older ones scroll off.
    private let visibleCount = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let pinned = room.state.pinned {
                pinnedView(pinned)
            }
            messages
            footer
        }
        .background(.ultraThinMaterial.opacity(0.92), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    private var header: some View {
        HStack {
            Label(name ?? "Chat", systemImage: "bubble.left.and.bubble.right.fill").font(.headline).lineLimit(1)
            Spacer()
            switch room.connection {
            case .live:
                if let count = room.state.viewerCount {
                    Label("\(count)", systemImage: "eye.fill").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            case .connecting, .reconnecting:
                ProgressView().scaleEffect(0.6)
            case .stopped:
                EmptyView()
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func pinnedView(_ message: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "pin.fill").foregroundStyle(Brand.accent)
            ChatMessageRow(message: message, avatarSize: 28, showReplyContext: false)
                .lineLimit(2)
        }
        .font(.system(size: 20))
        .padding(16)
        .background(Brand.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var messages: some View {
        let shown = Array(room.messages.suffix(visibleCount))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if shown.isEmpty {
                        Text(room.connection == .live ? "No messages yet. Say hi from your phone!" : "Connecting to chat…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                    }
                    ForEach(shown) { message in
                        ChatMessageRow(message: message, avatarSize: 34)
                            .font(.system(size: 23))
                            .id(message.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
            }
            .scrollDisabled(true)
            .defaultScrollAnchor(.bottom)
            .onChange(of: shown.last?.id) { _, last in
                guard let last else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: pairedDevices > 0 ? "iphone.gen3.radiowaves.left.and.right" : "iphone.gen3")
            Text(pairedDevices > 0 ? "Chat from Streamplace Remote" : "Pair your iPhone or iPad to chat")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
    }
}
