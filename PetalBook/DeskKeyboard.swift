import GameController

/// Whether a keyboard is connected to the device. The system announces none on the screen then, so nothing else says it.
@MainActor protocol DeskKeyboard: AnyObject {
    var isConnected: Bool { get }
}

/// The system's own word for it: every keyboard that is connected is one `GCKeyboard`. It posts `GCKeyboardDidConnect` and
/// `GCKeyboardDidDisconnect` as that comes and goes.
final class SystemDeskKeyboard: DeskKeyboard {
    var isConnected: Bool { GCKeyboard.coalesced != nil }
}
