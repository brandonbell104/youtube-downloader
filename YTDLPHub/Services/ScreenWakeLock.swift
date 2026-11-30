import UIKit

/// Keeps the screen awake while work runs that the screen locking would kill.
///
/// Two stages need this, and they are not the same stage. A yt-dlp transfer
/// runs inside the app and dies when iOS suspends it; so does the AVFoundation
/// merge that follows. Holding the lock for only the transfer -- which is what
/// the first version did -- releases it at the exact moment finalizing begins,
/// so the phone sleeps during the merge and a long download is lost at the
/// last step.
///
/// Counted rather than a boolean, because several transfers and a merge can
/// overlap and whichever finishes first must not switch the screen back off
/// under the others.
@MainActor
final class ScreenWakeLock {
    static let shared = ScreenWakeLock()

    private var holders: Set<String> = []

    /// Holds the screen awake until `release` is called with the same token.
    /// Re-acquiring with a token already held is a no-op, so callers do not
    /// have to track whether they already hold it.
    func acquire(_ token: String) {
        holders.insert(token)
        apply()
    }

    func release(_ token: String) {
        holders.remove(token)
        apply()
    }

    /// Whether anything currently needs the screen on. Exposed for checks.
    var isHeld: Bool { !holders.isEmpty }

    private func apply() {
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}
