import os
import UserNotifications

/// The system's handler for one notice, which is called once: the work and the end of its time come on threads of their own.
final class HandedOnce: Sendable {
    private let waiting: OSAllocatedUnfairLock<(came: UNNotificationContent, hand: (UNNotificationContent) -> Void)?>

    init(_ came: UNNotificationContent, _ hand: @escaping (UNNotificationContent) -> Void) {
        waiting = .init(uncheckedState: (came, hand))
    }

    /// Nil: as it came. Nothing happens after the first call.
    func hand(_ content: UNNotificationContent? = nil) {
        let taken = waiting.withLockUnchecked { waiting in
            defer { waiting = nil }
            return waiting
        }
        if let taken { taken.hand(content ?? taken.came) }
    }
}
