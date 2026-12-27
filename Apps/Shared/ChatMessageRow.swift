import SwiftUI
import StreamplaceKit

/// One chat line: avatar, coloured name, badges, and rich text. Both apps use
/// it; the TV renders it larger.
struct ChatMessageRow: View {
    let message: ChatMessage
    var avatarSize: CGFloat = 28
    var showReplyContext = true

    var body: some View {
        if message.isSystem { systemNotice } else { row }
    }

    /// A notice from the app itself, such as viewers arriving by teleport.
    private var systemNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(Brand.link)
            Text(message.record.text).fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Brand.accent.opacity(0.28), Brand.sky.opacity(0.12)],
                                   startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: message.author.avatar, name: message.author.name, size: avatarSize)
            VStack(alignment: .leading, spacing: 2) {
                if showReplyContext, let parent = message.replyTo {
                    HStack(spacing: 4) {
                        Image(systemName: "arrowshape.turn.up.left.fill").imageScale(.small)
                        Text(parent.author.name).fontWeight(.semibold)
                        Text(parent.record.text).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                (nameText + Text("  ") + Text(message.attributedText))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var nameText: Text {
        var t = Text(message.author.name).fontWeight(.bold).foregroundColor(message.nameColor)
        for badge in (message.badges ?? []).prefix(3) {
            t = t + Text(" ") + Text(Image(systemName: badge.symbolName)).foregroundColor(badge.tint)
        }
        if message.isBot {
            t = t + Text(" ") + Text(Image(systemName: "cpu")).foregroundColor(.secondary)
        }
        return t
    }
}

extension Badge {
    var symbolName: String {
        switch kind {
        case "streamer": "video.fill"
        case "mod", "moderator": "shield.fill"
        case "vip": "star.fill"
        case "staff", "admin": "checkmark.seal.fill"
        default: "rosette"
        }
    }

    var tint: Color {
        switch kind {
        case "streamer": Brand.accentText
        case "mod", "moderator": .green
        case "vip": .yellow
        default: Brand.link
        }
    }
}

/// Where the apps find Streamplace. Persisted in UserDefaults; the default
/// comes from Info.plist (`SPDefaultNodeURL`) so a build can target a local node.
enum NodeSettings {
    static let key = "place.stream.nodeURL"

    static var bundleDefault: URL {
        if let s = Bundle.main.object(forInfoDictionaryKey: "SPDefaultNodeURL") as? String,
           let url = try? StreamplaceAPI.normalizeNodeURL(s) {
            return url
        }
        return StreamplaceAPI.defaultNodeURL
    }

    static var current: URL {
        get {
            if let s = UserDefaults.standard.string(forKey: key), let url = try? StreamplaceAPI.normalizeNodeURL(s) { return url }
            return bundleDefault
        }
        set { UserDefaults.standard.set(newValue.absoluteString, forKey: key) }
    }

    static let presets: [(name: String, url: URL)] = [
        ("stream.place", URL(string: "https://stream.place")!),
        ("Local node (this Mac)", URL(string: "http://127.0.0.1:38080")!),
    ]
}
