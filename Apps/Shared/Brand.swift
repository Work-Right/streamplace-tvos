import SwiftUI
import StreamplaceKit

enum Brand {
    /// Streamplace pink, from the node's own pages.
    static let accent = Color(red: 189 / 255, green: 110 / 255, blue: 134 / 255)
    static let live = Color(red: 0.92, green: 0.23, blue: 0.29)
    static let background = Color(red: 0.05, green: 0.05, blue: 0.06)
    static let surface = Color.white.opacity(0.08)
}

/// The Streamplace mark (from `streamplace-logo.svg`, MIT): a rounded square
/// with two slanted bars cut out, drawn in an 18×18 coordinate space.
struct StreamplaceLogo: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 18
        let o = CGPoint(x: rect.midX - 9 * s, y: rect.midY - 9 * s)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * s, y: o.y + y * s) }

        var path = Path()
        path.addRoundedRect(in: CGRect(origin: o, size: CGSize(width: 18 * s, height: 18 * s)),
                            cornerSize: CGSize(width: 3.5 * s, height: 3.5 * s))
        path.move(to: p(7.2, 2.4)); path.addLine(to: p(7.2, 8.8)); path.addLine(to: p(18, 6.1)); path.addLine(to: p(18, 5.1)); path.closeSubpath()
        path.move(to: p(10.8, 15.6)); path.addLine(to: p(10.8, 9.2)); path.addLine(to: p(0, 11.9)); path.addLine(to: p(0, 12.9)); path.closeSubpath()
        return path
    }
}

struct LogoMark: View {
    var size: CGFloat = 40
    var body: some View {
        StreamplaceLogo()
            .fill(style: FillStyle(eoFill: true))
            .foregroundStyle(Brand.accent)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct LiveBadge: View {
    var viewers: Int?
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(.white).frame(width: 8, height: 8)
            Text("LIVE").fontWeight(.heavy)
            if let viewers {
                Text("·")
                Image(systemName: "eye.fill").imageScale(.small)
                Text(viewers, format: .number.notation(.compactName))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Brand.live, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(viewers.map { "Live, \($0) watching" } ?? "Live")
    }
}

struct AvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = 32

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            switch phase {
            case .success(let image): image.resizable().scaledToFill()
            default: placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(Brand.accent.opacity(0.35))
            Text(name.first.map { String($0).uppercased() } ?? "?")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

extension RGB {
    var color: Color { Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }
}

extension ChatMessage {
    /// Name colour: the user's chosen chat colour, or a stable colour from their DID.
    var nameColor: Color {
        if let c = chatProfile?.color { return c.color }
        // FNV-1a, so the colour is the same on every launch and device.
        var h: UInt32 = 2_166_136_261
        for b in author.did.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        let hue = Double(h % 360) / 360
        return Color(hue: hue, saturation: 0.55, brightness: 0.95)
    }

    #if os(iOS)
    static let linksAreTappable = true
    #else
    static let linksAreTappable = false
    #endif

    /// Message text with links and mentions styled, using the facets' UTF-8 ranges.
    var attributedText: AttributedString {
        let text = record.text
        var out = AttributedString(text)
        guard let facets = record.facets, !facets.isEmpty else { return out }
        let bytes = Array(text.utf8)
        for facet in facets {
            let s = facet.index.byteStart, e = facet.index.byteEnd
            guard s >= 0, e <= bytes.count, s < e,
                  let lower = String(bytes: bytes[0..<s], encoding: .utf8)?.count,
                  let length = String(bytes: bytes[s..<e], encoding: .utf8)?.count else { continue }
            let start = out.index(out.startIndex, offsetByCharacters: lower)
            let end = out.index(start, offsetByCharacters: length)
            for feature in facet.features {
                switch feature {
                case .link(let uri):
                    out[start..<end].foregroundColor = Brand.accent
                    // Links are tappable on iPhone/iPad; tvOS has no browser.
                    if Self.linksAreTappable, let url = URL(string: uri) { out[start..<end].link = url }
                case .mention:
                    out[start..<end].foregroundColor = Brand.accent
                    out[start..<end].inlinePresentationIntent = .stronglyEmphasized
                case .tag:
                    out[start..<end].foregroundColor = Brand.accent
                case .unknown:
                    break
                }
            }
        }
        return out
    }
}
