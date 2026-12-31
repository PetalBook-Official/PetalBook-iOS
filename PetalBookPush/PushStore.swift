import Foundation
import Security

/// Where the keys of the sign-in lie.
protocol PushKeeping {
    /// Nil: there are none, or they cannot be read now.
    func read() -> PushKeys?
    func write(_ keys: PushKeys) throws
    /// False: they may still be there.
    func destroy() -> Bool
}

/// One item of the keychain, in the group that the app shares with its extension and that holds nothing else. The group is
/// always named: without a name an item goes to the app's own.
struct PushStore: PushKeeping {
    static let service = "app.petalbook.push"
    let group: String
    var service = PushStore.service

    /// Nil: the bundle names no group.
    static func ofBundle(_ bundle: Bundle = .main) -> PushStore? {
        (bundle.object(forInfoDictionaryKey: "PBPushGroup") as? String).map { PushStore(group: $0) }
    }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "keys",
         kSecAttrAccessGroup: group, kSecAttrSynchronizable: false]
    }

    func read() -> PushKeys? {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return PushKeys(bytes: data)
    }

    func write(_ keys: PushKeys) throws {
        let new: [CFString: Any] = [kSecValueData: keys.bytes, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(new) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func destroy() -> Bool {
        let status = SecItemDelete(item as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
