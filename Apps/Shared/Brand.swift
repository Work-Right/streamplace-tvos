import SwiftUI
import StreamplaceKit

/// The Oxbow palette (ST-59). Pink is for main buttons, the live badge and the
/// focused multiview tile; blue is for links, labels and state ("connected",
/// "you're hearing this one"); plum is everything behind them.
enum Brand {
    static let accent = Color(hex: 0xFF5FA2)
    /// Text and symbols on `accent` or `sky`. White is too faint on either.
    static let onAccent = Color(hex: 0x160C22)
    /// Pink for text and symbols, darkened in light mode so it stays readable.
    static let accentText = Color(light: 0xB8195F, dark: 0xFF5FA2)
    /// The river's blue, as a fill. For text and symbols use `link`.
    static let sky = Color(hex: 0x4FC3FF)
    static let link = Color(light: 0x00629B, dark: 0x4FC3FF)
    static let live = accent

    static let background = Color(light: 0xFBF0F6, dark: 0x12061A)
    /// The lighter plum that glows from the top corner of the TV's browse screen.
    static let glow = Color(hex: 0x3A1140)
    static let surface = Color(light: 0xFFFFFF, dark: 0x22102B)
    /// Solid plum that white text can sit on in either mode.
    static let plum = Color(hex: 0x3B1D45)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// The TV app is always dark; the companion follows its Appearance setting.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .light ? light : dark)) })
    }
}

extension View {
    /// The main action on a screen: a pink button with dark text.
    func brandProminentButton() -> some View { modifier(BrandProminentButton()) }

    /// Plum (or pale pink) behind a whole screen, including lists and forms.
    func brandBackground() -> some View { modifier(BrandBackground()) }
}

private struct BrandProminentButton: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .foregroundStyle(isEnabled ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.secondary))
    }
}

private struct BrandBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Brand.background.ignoresSafeArea())
    }
}

/// The Oxbow mark: a river running past the lake it left behind, with a play
/// triangle in the lake. `scripts/make-icons.py` draws the same geometry for the
/// app icons, so change both together.
struct OxbowMark: View {
    var size: CGFloat = 40
    /// Draws the whole mark in one colour, for placeholders.
    var tint: Color?

    var body: some View {
        ZStack {
            OxbowRiver().fill(tint ?? Brand.sky)
            OxbowLake().fill(tint ?? Brand.accent)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The mark's river, in a 100×100 box.
struct OxbowRiver: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 5, y: 89))
        p.addCurve(to: CGPoint(x: 50, y: 88), control1: CGPoint(x: 20, y: 78), control2: CGPoint(x: 32, y: 97))
        p.addCurve(to: CGPoint(x: 95, y: 87), control1: CGPoint(x: 68, y: 79), control2: CGPoint(x: 80, y: 98))
        return p.strokedPath(StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)).fitted(to: rect)
    }
}

/// The mark's horseshoe lake and play triangle, in the same 100×100 box.
struct OxbowLake: Shape {
    func path(in rect: CGRect) -> Path {
        var lake = Path()
        lake.addArc(center: CGPoint(x: 50, y: 40), radius: 31, startAngle: .degrees(127), endAngle: .degrees(413), clockwise: false)
        var p = lake.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round))

        var play = Path()
        play.move(to: CGPoint(x: 42.6, y: 27.4))
        play.addLine(to: CGPoint(x: 61.5, y: 40))
        play.addLine(to: CGPoint(x: 42.6, y: 52.6))
        play.closeSubpath()
        // The outline rounds the corners. Merged, not added: overlapping subpaths
        // that run in opposite directions would cancel out and leave holes.
        p.addPath(play.union(play.strokedPath(StrokeStyle(lineWidth: 6.3, lineJoin: .round))))
        return p.fitted(to: rect)
    }
}

private extension Path {
    /// Scales the mark's 100×100 box to fit `rect`, centred.
    func fitted(to rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        return applying(CGAffineTransform(translationX: rect.midX - 50 * s, y: rect.midY - 50 * s).scaledBy(x: s, y: s))
    }
}

struct LiveBadge: View {
    var viewers: Int?
    var body: some View {
        HStack(spacing: 6) {
            Circle().frame(width: 8, height: 8)
            Text("LIVE").fontWeight(.heavy)
            if let viewers {
                Text("·")
                Image(systemName: "eye.fill").imageScale(.small)
                Text(viewers, format: .number.notation(.compactName))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(Brand.onAccent)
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
            Circle().fill(Brand.plum)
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
        for facet in facets {
            // Skip facets whose byte offsets are invalid rather than trusting them.
            guard let stringRange = facet.range(in: text),
                  let range = Range<AttributedString.Index>(stringRange, in: out) else { continue }
            let visible = String(text[stringRange])
            for feature in facet.features {
                switch feature {
                case .link:
                    out[range].foregroundColor = Brand.link
                    // Links are tappable on iPhone/iPad only (tvOS has no browser),
                    // and only for http(s) URLs whose host matches the visible text.
                    if Self.linksAreTappable, let url = feature.safeLinkURL(visibleText: visible) {
                        out[range].link = url
                    }
                case .mention, .tag:
                    out[range].foregroundColor = Brand.link
                    out[range].inlinePresentationIntent = .stronglyEmphasized
                case .unknown:
                    break
                }
            }
        }
        return out
    }
}
