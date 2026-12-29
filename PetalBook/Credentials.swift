import Foundation
import Security

/// Where secrets are kept: the keychain, and memory in tests.
protocol Secrets {
    func read(_ name: String) throws -> Data?
    func write(_ name: String, _ data: Data) throws
    func delete(_ name: String) throws
}

/// Readable once the device was unlocked after its start. Never on another device: a backup may hold an item, and only
/// this device can take it back from there.
struct Keychain: Secrets {
    struct Failure: Error, Equatable { let status: OSStatus }
    var service = "app.petalbook.sign-in"

    private func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name, kSecAttrSynchronizable: false]
    }

    func read(_ name: String) throws -> Data? {
        var found: CFTypeRef?
        let query = item(name).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        return data
    }

    func write(_ name: String, _ data: Data) throws {
        let new: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item(name) as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item(name).merging(new) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func delete(_ name: String) throws {
        let status = SecItemDelete(item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// What is kept of the sign-in to one server. The tokens that are still to be revoked lie apart from the one in use: whoever
/// signs in again before that is not touched by it.
struct Credentials {
    /// A sign-in in Apple's own sheet: the provider's name at the server, and Apple's for the person.
    struct Apple: Codable, Equatable {
        var provider, user: String
        /// The link at the server that this sign-in was made with, once the server has said it. The person may put another
        /// Apple Account in its place, which has the same provider.
        var link: String?
    }
    struct Device: Codable, Equatable {
        /// Kept after the sign-in ended: the server then knows the device again.
        var id: String
        var name: String
        /// Whose sign-in it is or was, where the server said it.
        var user: String?
        /// What they are called there.
        var userName: String?
        var refresh: String?
        /// How the server ended the sign-in for good. The engine is told, also by a later start.
        var ended: Engine.End?
        /// The token of the sign-in this one took the place of, until it is among those to be revoked. In one item with the
        /// new one, so that an app that is ended between the two loses neither.
        var former: String?
        /// Whose stored data may still lie here, when somebody else signed in since: to be cleared.
        var leftover: String?
        /// The sign-in was made in Apple's own sheet, and Apple may say that it is over.
        var apple: Apple?
    }

    let secrets: any Secrets
    /// The server's: `ServerData.id`.
    let name: String
    /// Is there from the first start on, in the app's own folder. The keychain outlives an app that is deleted, the folder does not.
    let marker: URL

    private var deviceItem: String { "\(name).device" }
    private var revokeItem: String { "\(name).revoke" }
    private var namesItem: String { "\(name).apple-names" }

    /// Throws where the keychain cannot be read, as before the first unlock: that is not "nobody is signed in".
    func device() throws -> Device? {
        try settle()
        return try stored()
    }

    func save(_ device: Device) throws {
        try secrets.write(deviceItem, JSONEncoder().encode(device))
        try settle()
    }

    /// Also what an app that was deleted has left, or one that was ended in the middle.
    func toRevoke() throws -> [String] {
        try settle()
        return try waiting()
    }

    private func waiting() throws -> [String] {
        try secrets.read(revokeItem).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    /// From here on the token is only there to be revoked.
    func signOut() throws {
        try? secrets.delete(namesItem)
        guard var device = try device() else { return }
        if let refresh = device.refresh {
            try revokeLater(refresh)
            try settle()
        } else if device.apple != nil {
            device.apple = nil
            try save(device)
        }
    }

    /// Apple gives a person's name with their first permission alone. By Apple's name for the person, until the server took a
    /// sign-in of theirs.
    func appleName(of user: String) throws -> String? {
        try settle()
        return try names()[user]
    }

    /// Nil forgets it.
    func keep(appleName: String?, of user: String) throws {
        try settle()
        var all = try names()
        guard all[user] != appleName else { return }
        all[user] = appleName
        if all.isEmpty { try secrets.delete(namesItem) } else { try secrets.write(namesItem, JSONEncoder().encode(all)) }
    }

    private func names() throws -> [String: String] {
        try secrets.read(namesItem).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    func revoked(_ token: String) throws {
        let left = try waiting().filter { $0 != token }
        if left.isEmpty { try secrets.delete(revokeItem) } else { try secrets.write(revokeItem, JSONEncoder().encode(left)) }
    }

    private func stored() throws -> Device? {
        try secrets.read(deviceItem).flatMap { try? JSONDecoder().decode(Device.self, from: $0) }
    }

    /// Of a sign-in that is not wanted here.
    func revokeLater(_ token: String) throws {
        let all = try waiting()
        if !all.contains(token) { try secrets.write(revokeItem, JSONEncoder().encode(all + [token])) }
    }

    /// Finishes what was cut off, and gives up what an app that was deleted has left.
    private func settle() throws {
        let isNew = !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
        if var device = try stored() {
            if let former = device.former {
                try revokeLater(former)
                device.former = nil
                try secrets.write(deviceItem, JSONEncoder().encode(device))
            }
            if isNew {
                if let refresh = device.refresh { try revokeLater(refresh) }
                try secrets.delete(deviceItem)
            } else if let refresh = device.refresh, try waiting().contains(refresh) {
                device.refresh = nil
                device.apple = nil
                try secrets.write(deviceItem, JSONEncoder().encode(device))
            }
        }
        if isNew {
            if try secrets.read(namesItem) != nil { try secrets.delete(namesItem) }
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: marker, options: .noFileProtection)
        }
    }
}
