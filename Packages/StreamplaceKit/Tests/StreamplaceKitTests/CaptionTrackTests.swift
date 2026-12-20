import Testing
@testable import StreamplaceKit

@Suite("Caption choice")
struct CaptionTrackTests {
    private func track(_ language: String?, forced: Bool = false, cc: Bool = false) -> CaptionTrack {
        CaptionTrack(language: language, isForcedOnly: forced, isClosedCaption: cc)
    }

    @Test func exactLanguageBeatsTheSameBaseLanguage() {
        let best = CaptionTrack.best(of: [track("en"), track("pt"), track("pt-BR")], languages: ["pt-BR"])
        #expect(best == 2)
    }

    @Test func aRegionalVariantStillMatches() {
        let best = CaptionTrack.best(of: [track("fr"), track("en-GB")], languages: ["en-US"])
        #expect(best == 1)
    }

    @Test func theSameScriptBeatsTheSameLanguage() {
        let chinese = [track("zh-Hans"), track("zh-Hant")]
        #expect(CaptionTrack.best(of: chinese, languages: ["zh-Hant-US"]) == 1)
        #expect(CaptionTrack.best(of: chinese, languages: ["zh-TW"]) == 1)
        #expect(CaptionTrack.best(of: chinese, languages: ["zh-CN"]) == 0)
        #expect(CaptionTrack.best(of: [track("zh-Hans")], languages: ["zh-Hant-US"]) == 0)
    }

    @Test func theEarlierPreferredLanguageWins() {
        let best = CaptionTrack.best(of: [track("en"), track("es")], languages: ["es-MX", "en-US"])
        #expect(best == 1)
    }

    @Test func fallsBackToTheFirstTrack() {
        let best = CaptionTrack.best(of: [track("ja"), track(nil)], languages: ["en-US"])
        #expect(best == 0)
    }

    @Test func neverChoosesForcedOnly() {
        #expect(CaptionTrack.best(of: [track("en", forced: true), track("de")], languages: ["en"]) == 1)
        #expect(CaptionTrack.best(of: [track("en", forced: true)], languages: ["en"]) == nil)
    }

    /// AVPlayer invents an empty closed-caption track when a playlist doesn't say it has none.
    @Test func subtitlesBeatClosedCaptions() {
        #expect(CaptionTrack.best(of: [track("en", cc: true), track("en")], languages: ["en"]) == 1)
        #expect(CaptionTrack.best(of: [track("en", cc: true), track("ja")], languages: ["en"]) == 1)
        #expect(CaptionTrack.best(of: [track("en", cc: true)], languages: ["en"]) == 0)
    }

    @Test func nothingToChoose() {
        #expect(CaptionTrack.best(of: [], languages: ["en"]) == nil)
    }
}
