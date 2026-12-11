import Foundation
import os

/// Diagnostics for the companion link. Goes to the unified log (subsystem
/// `place.stream.companion`) and, in DEBUG builds, to stderr so
/// `xcrun devicectl device process launch --console` shows it on hardware.
enum CompanionLog {
    private static let logger = Logger(subsystem: "place.stream.companion", category: "link")

    static func log(_ message: @autoclosure () -> String) {
        let text = message()
        logger.info("\(text, privacy: .public)")
        #if DEBUG
        // stderr is unbuffered, so lines show up live through a pipe.
        FileHandle.standardError.write(Data("[companion] \(text)\n".utf8))
        #endif
    }
}
