import Foundation

/// A subtitle or caption track a stream offers.
public struct CaptionTrack: Sendable, Hashable {
    /// A BCP 47 tag, if the stream gives one.
    public let language: String?
    /// Only translates foreign-language moments.
    public let isForcedOnly: Bool
    public let isClosedCaption: Bool

    public init(language: String?, isForcedOnly: Bool, isClosedCaption: Bool) {
        self.language = language
        self.isForcedOnly = isForcedOnly
        self.isClosedCaption = isClosedCaption
    }

    /// The index of the track to turn on for someone who prefers `languages`,
    /// most wanted first. Any language beats none, since the viewer can't hear
    /// the stream. Closed captions come last: a player lists an empty
    /// closed-caption track when a playlist doesn't say whether it has one.
    public static func best(of tracks: [CaptionTrack], languages: [String]) -> Int? {
        let subtitles = tracks.indices.filter { !tracks[$0].isForcedOnly && !tracks[$0].isClosedCaption }
        let usable = subtitles.isEmpty ? tracks.indices.filter { !tracks[$0].isForcedOnly } : subtitles
        for wanted in languages {
            if let exact = usable.first(where: { tracks[$0].language?.lowercased() == wanted.lowercased() }) { return exact }
            let base = baseLanguage(wanted)
            if let close = usable.first(where: { tracks[$0].language.map(baseLanguage) == base }) { return close }
        }
        return usable.first
    }

    private static func baseLanguage(_ tag: String) -> String {
        Locale.Language(identifier: tag).languageCode?.identifier ?? tag.lowercased()
    }
}
