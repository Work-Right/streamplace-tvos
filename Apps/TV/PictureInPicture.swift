import AVKit

/// The small window that keeps a stream playing over Browse and other apps.
///
/// The standard player starts it. This keeps that player's view controller
/// alive once its screen is gone, and reports what happens to the window. It
/// knows nothing about streams; the app model decides what each event means.
@MainActor
final class PictureInPicture: NSObject {
    /// The window opened, showing this player.
    var onStart: (AVPlayer) -> Void = { _ in }
    /// The viewer asked to go back to full screen.
    var onRestore: () -> Void = {}
    /// The viewer, or the system, closed the window.
    var onClose: () -> Void = {}

    /// The view controller in the window. Nil when there's no window.
    private var active: AVPlayerViewController?
    private var isRestoring = false
    private var finishRestore: ((Bool) -> Void)?
    private var restoreTimeout: Task<Void, Never>?

    /// A view controller to show `player` full screen: the one coming back
    /// from the window, or a new one.
    func controller(for player: AVPlayer) -> AVPlayerViewController {
        if isRestoring, let active, active.player === player { return active }
        let vc = AVPlayerViewController()
        vc.player = player
        vc.delegate = self
        return vc
    }

    /// The full-screen player went away. The window's player has to stay.
    func release(_ vc: AVPlayerViewController) {
        if vc !== active { vc.player = nil }
    }

    /// The full-screen player is showing, so a restore can finish.
    func didShowPlayer() {
        restoreTimeout?.cancel()
        restoreTimeout = nil
        finishRestore?(true)
        finishRestore = nil
    }

    /// Closes the window, without calling `onClose`. There's no API to ask for
    /// this on tvOS; it closes when it has no player.
    func close() {
        didShowPlayer()
        isRestoring = false
        guard let vc = active else { return }
        active = nil
        vc.delegate = nil
        vc.player = nil
    }
}

extension PictureInPicture: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) {
        active = vc
        isRestoring = false
    }

    func playerViewControllerDidStartPictureInPicture(_ vc: AVPlayerViewController) {
        guard vc === active, let player = vc.player else { return }
        onStart(player)
    }

    func playerViewController(_ vc: AVPlayerViewController, failedToStartPictureInPictureWithError error: any Error) {
        guard vc === active else { return }
        active = nil // still full screen and playing
        print("PiP failed to start: \(error.localizedDescription)")
    }

    /// We're inside a SwiftUI screen, which the app model takes down.
    func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ vc: AVPlayerViewController) -> Bool { false }

    func playerViewController(_ vc: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard vc === active else { return completionHandler(false) }
        isRestoring = true
        finishRestore = completionHandler
        restoreTimeout = Task { [weak self] in
            // The system waits for an answer, so never leave it without one.
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.didShowPlayer() }
        }
        onRestore()
    }

    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
        guard vc === active else { return }
        let restored = isRestoring
        active = nil
        isRestoring = false
        if !restored { onClose() }
    }
}
