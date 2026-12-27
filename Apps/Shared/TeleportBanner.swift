import StreamplaceKit
import SwiftUI

extension View {
    /// Follows a streamer's teleport: shows the countdown over this view, then
    /// calls `go` with the target when it reaches zero. Like upstream's web
    /// player, viewers can't opt out; only the streamer can cancel (from their
    /// dashboard), which clears the countdown here.
    ///
    /// - Parameters:
    ///   - currentDID: the streamer being watched, so a teleport to themselves is ignored.
    func teleportWatcher(_ teleport: Teleport?, currentDID: String, api: StreamplaceAPI,
                         alignment: Alignment = .top, compact: Bool = false, go: @escaping (ProfileRef) -> Void) -> some View {
        modifier(TeleportWatcher(teleport: teleport?.target == currentDID ? nil : teleport,
                                 api: api, alignment: alignment, compact: compact, go: go))
    }
}

private struct TeleportWatcher: ViewModifier {
    let teleport: Teleport?
    let api: StreamplaceAPI
    let alignment: Alignment
    let compact: Bool
    let go: (ProfileRef) -> Void
    @State private var target: Author?
    /// When this countdown was first shown, for the progress bar. Kept when the
    /// same teleport comes back after a reconnect.
    @State private var shownAt = Date()
    @State private var shownFor: Teleport?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: alignment) {
                if let teleport {
                    TeleportBanner(teleport: teleport, target: target?.did == teleport.target ? target : nil, shownAt: shownAt, compact: compact)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.spring(duration: 0.4), value: teleport)
            // Who we're going to, for the banner and the new screen's title.
            .task(id: teleport?.target) {
                guard let did = teleport?.target else { return }
                if let profile = try? await api.profiles(dids: [did])[did] { target = profile }
            }
            // The countdown. A cancellation clears `teleport`, which cancels this task.
            .task(id: teleport) {
                guard let teleport else { return }
                if shownFor != teleport {
                    shownFor = teleport
                    shownAt = Date()
                }
                let to = await teleport.destination(
                    knownHandle: { target?.did == teleport.target ? target?.handle : nil },
                    lookup: { [api] in try await api.profiles(dids: [$0])[$0]?.handle })
                if let to { go(to) }
            }
    }
}

/// "Teleporting to @someone 0:12": hazard-striped, loud on purpose, since the
/// stream is about to change under the viewer.
struct TeleportBanner: View {
    let teleport: Teleport
    let target: Author?
    let shownAt: Date
    /// Fits inside a multiview tile.
    var compact = false

    #if os(tvOS)
    private var avatar: CGFloat { compact ? 32 : 56 }
    private var titleFont: Font { .system(size: compact ? 20 : 30, weight: .heavy) }
    private var timeFont: Font { .system(size: compact ? 24 : 40, weight: .black).monospacedDigit() }
    private var padding: CGFloat { compact ? 12 : 24 }
    #else
    private let avatar: CGFloat = 34
    private let titleFont = Font.subheadline.weight(.heavy)
    private let timeFont = Font.title3.weight(.black).monospacedDigit()
    private let padding: CGFloat = 12
    #endif

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            HStack(spacing: padding * 0.75) {
                AvatarView(url: target?.avatar, name: target?.name ?? "?", size: avatar)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text("TELEPORTING TO").font(.caption2.weight(.black)).kerning(1.5).opacity(0.85)
                    Text(target.map { "@\($0.handle)" } ?? "another stream")
                        .font(titleFont).lineLimit(1)
                }
                Spacer(minLength: padding)
                Text(teleport.countdownText(at: now)).font(timeFont).contentTransition(.numericText(countsDown: true))
            }
            .foregroundStyle(.white)
            .padding(padding)
            .background { HazardStripes() }
            .overlay(alignment: .bottom) { progress(at: now) }
            .clipShape(RoundedRectangle(cornerRadius: padding, style: .continuous))
            .shadow(color: Brand.accent.opacity(0.6), radius: 18)
            .padding(padding)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Teleporting to \(target?.name ?? "another stream") in \(teleport.secondsRemaining(at: now)) seconds")
        }
        #if os(tvOS)
        .frame(maxWidth: 900)
        #endif
    }

    private func progress(at now: Date) -> some View {
        let total = max(1, teleport.startsAt.timeIntervalSince(shownAt))
        let left = min(1, max(0, teleport.startsAt.timeIntervalSince(now) / total))
        return GeometryReader { geo in
            Rectangle().fill(.white).frame(width: geo.size.width * left)
                .animation(.linear(duration: 1), value: left)
        }
        .frame(height: 4)
    }
}

/// Diagonal warning stripes over a hot pink-to-orange gradient, dark enough for white text.
private struct HazardStripes: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xB8195F), Color(hex: 0xD92D34), Color(hex: 0xFF8C1A)],
                           startPoint: .leading, endPoint: .trailing)
            Canvas { ctx, size in
                let w: CGFloat = 22
                var x = -size.height
                while x < size.width + size.height {
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x + w, y: size.height))
                    p.addLine(to: CGPoint(x: x + w + size.height, y: 0))
                    p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(.black.opacity(0.14)))
                    x += w * 2
                }
            }
        }
    }
}

#if DEBUG
@MainActor private var fakeTeleportUsed = false

extension ChatRoom {
    /// `-SPFakeTeleport <did>`: pretend this stream's streamer started a
    /// teleport to that DID, in 20 seconds or `-SPFakeTeleportSeconds`. Used once per launch:
    /// launch arguments can't be removed from UserDefaults, so a flag tracks it.
    func simulateTeleportIfRequested() {
        guard !fakeTeleportUsed, let target = UserDefaults.standard.string(forKey: "SPFakeTeleport"),
              target.hasPrefix("did:") else { return }
        fakeTeleportUsed = true
        let seconds = UserDefaults.standard.double(forKey: "SPFakeTeleportSeconds")
        simulate(.teleport(Teleport(uri: "at://\(streamer)/place.stream.live.teleport/debug", cid: "debug",
                                    target: target, startsAt: Date().addingTimeInterval(seconds > 0 ? seconds : 20))))
    }
}
#endif
