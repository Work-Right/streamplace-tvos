import CoreGraphics

/// Where each tile goes. The TV lays out video with it and the phone draws its
/// map with it, so the two always agree.
public enum MultiviewGeometry {
    public struct Frames: Equatable, Sendable {
        /// In the lineup's order.
        public var tiles: [CGRect]
        /// The "add a stream" slot, when there's room for one. Its space is
        /// reserved even while it's hidden, so tiles never move.
        public var plus: CGRect?
        public var chat: CGRect?
    }

    private static let aspect: CGFloat = 16.0 / 9

    public static func frames(in size: CGSize, count: Int, layout: MultiviewLayout, limit: Int,
                              chatWidth: CGFloat = 0, spacing: CGFloat) -> Frames {
        let area = videoArea(in: size, chatWidth: chatWidth, spacing: spacing)
        let chat = chatWidth > 0 ? CGRect(x: size.width - chatWidth, y: 0, width: chatWidth, height: size.height) : nil
        guard count > 0, area.width > 0, area.height > 0 else { return Frames(tiles: [], plus: nil, chat: chat) }
        let hasPlus = count < limit
        var frames = layout.isStrip
            ? strip(in: area, count: count, hasPlus: hasPlus, below: layout == .stripBelow, spacing: spacing)
            : grid(in: area, count: count, hasPlus: hasPlus, spacing: spacing)
        frames.chat = chat
        return frames
    }

    /// The frame of a full-screen tile, beside chat if that's showing.
    public static func fullScreen(in size: CGSize, chatWidth: CGFloat = 0, spacing: CGFloat = 0) -> CGRect {
        let area = videoArea(in: size, chatWidth: chatWidth, spacing: spacing)
        let height = min(area.height, area.width / aspect)
        return CGRect(x: area.midX - height * aspect / 2, y: area.midY - height / 2, width: height * aspect, height: height)
    }

    private static func videoArea(in size: CGSize, chatWidth: CGFloat, spacing: CGFloat) -> CGRect {
        CGRect(x: 0, y: 0, width: chatWidth > 0 ? size.width - chatWidth - spacing : size.width, height: size.height)
    }

    private static func grid(in area: CGRect, count: Int, hasPlus: Bool, spacing: CGFloat) -> Frames {
        if count <= 2 {
            // One row in the middle, with a small "+" below it.
            let columns = CGFloat(count)
            let plusHeight = hasPlus ? area.height * 0.12 : 0
            let maxHeight = area.height - (hasPlus ? 2 * (plusHeight + spacing) : 0)
            let height = min(maxHeight, (area.width - (columns - 1) * spacing) / columns / aspect)
            let tiles = row(count, height: height, centre: area.midX, y: area.midY - height / 2, spacing: spacing)
            let plus = hasPlus ? CGRect(x: area.midX - plusHeight * aspect / 2, y: area.midY + height / 2 + spacing,
                                        width: plusHeight * aspect, height: plusHeight) : nil
            return Frames(tiles: tiles, plus: plus, chat: nil)
        }
        let height = min((area.height - spacing) / 2, (area.width - spacing) / 2 / aspect)
        let top = area.midY - height - spacing / 2
        let bottom = area.midY + spacing / 2
        let slots = row(2, height: height, centre: area.midX, y: top, spacing: spacing)
            + row(count == 3 && !hasPlus ? 1 : 2, height: height, centre: area.midX, y: bottom, spacing: spacing)
        return Frames(tiles: Array(slots.prefix(count)), plus: hasPlus ? slots[count] : nil, chat: nil)
    }

    private static func strip(in area: CGRect, count: Int, hasPlus: Bool, below: Bool, spacing: CGFloat) -> Frames {
        // Three strip tiles span the big one's width: solve
        // big + spacing + strip = height for that ratio.
        let gap = 2 * spacing / 3 / aspect
        let big = min(area.width / aspect, (area.height - spacing + gap) * 0.75)
        let small = big / 3 - gap
        let top = area.midY - (big + spacing + small) / 2
        let bigY = below ? top : top + small + spacing
        let stripY = below ? top + big + spacing : top
        let slots = row(count - 1 + (hasPlus ? 1 : 0), height: small, centre: area.midX, y: stripY, spacing: spacing)
        return Frames(tiles: row(1, height: big, centre: area.midX, y: bigY, spacing: 0) + slots.prefix(count - 1),
                      plus: hasPlus ? slots[count - 1] : nil, chat: nil)
    }

    private static func row(_ count: Int, height: CGFloat, centre: CGFloat, y: CGFloat, spacing: CGFloat) -> [CGRect] {
        let width = height * aspect
        let total = CGFloat(count) * width + CGFloat(max(0, count - 1)) * spacing
        return (0..<max(0, count)).map { i in
            CGRect(x: centre - total / 2 + CGFloat(i) * (width + spacing), y: y, width: width, height: height)
        }
    }
}
