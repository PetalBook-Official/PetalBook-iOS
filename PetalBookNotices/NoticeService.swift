import os
import UserNotifications

/// Puts into a pushed notice who and what, which were sealed for this device. Whatever goes wrong leaves it as it came.
/// Nothing of it is written anywhere.
final class NoticeService: UNNotificationServiceExtension {
    private let last = OSAllocatedUnfairLock<HandedOnce?>(initialState: nil)

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let one = HandedOnce(request.content, contentHandler)
        last.withLock { $0 = one }
        one.hand(Pushed.content(request.content, keys: PushStore.ofBundle()?.read()))
    }

    override func serviceExtensionTimeWillExpire() {
        last.withLock { $0 }?.hand()
    }
}
