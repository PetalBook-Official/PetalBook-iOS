import CryptoKit
import Foundation

/// What the server seals the details of a notice for: Core's `docs/api.md`, "Sealing". A pair of keys and a secret of one
/// sign-in on this device; they are never in a text or a log.
struct PushKeys: Equatable, Sendable {
    private let privateKey: Data
    let publicKey, auth: Data

    private static let point = 65, head = 21 + point, tag = 16
    var bytes: Data { privateKey + publicKey + auth }

    static func make() -> PushKeys {
        let key = P256.KeyAgreement.PrivateKey()
        return PushKeys(privateKey: key.rawRepresentation, publicKey: key.publicKey.x963Representation,
                        auth: SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) })
    }

    private init(privateKey: Data, publicKey: Data, auth: Data) { (self.privateKey, self.publicKey, self.auth) = (privateKey, publicKey, auth) }

    /// Nil: these are none.
    init?(bytes: Data) {
        let all = [UInt8](bytes)
        guard all.count == 32 + Self.point + 16 else { return nil }
        self.init(privateKey: Data(all[0..<32]), publicKey: Data(all[32..<32 + Self.point]), auth: Data(all[(32 + Self.point)...]))
    }

    /// The plain text of one message of RFC 8291. Nil: it is not for these keys, or not whole.
    func open(_ sealed: Data) -> Data? {
        // A copy, which starts at 0. One record alone: salt, its size, the length of the sender's key and the key, and then all there is.
        let all = [UInt8](sealed)
        guard all.count >= Self.head + Self.tag + 1, all[20] == UInt8(Self.point), all[21] == 4 else { return nil }
        let size = all[16..<20].reduce(0) { $0 << 8 | UInt64($1) }
        guard UInt64(all.count - Self.head) <= size else { return nil }
        let sender = Data(all[21..<Self.head])
        guard let own = try? P256.KeyAgreement.PrivateKey(rawRepresentation: privateKey),
              let other = try? P256.KeyAgreement.PublicKey(x963Representation: sender),
              let shared = try? own.sharedSecretFromKeyAgreement(with: other) else { return nil }
        let secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth, sharedInfo: Data("WebPush: info\0".utf8) + publicKey + sender, outputByteCount: 32)
        let salt = Data(all[0..<16])
        func derived(_ info: String, _ length: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt, info: Data(info.utf8), outputByteCount: length)
        }
        let nonce = derived("Content-Encoding: nonce\0", 12).withUnsafeBytes { Data($0) }
        guard let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: Data(all[Self.head..<all.count - Self.tag]), tag: Data(all[(all.count - Self.tag)...])),
              let plain = try? AES.GCM.open(box, using: derived("Content-Encoding: aes128gcm\0", 16)),
              // The 2 of the last record, before the zeros.
              let end = plain.lastIndex(where: { $0 != 0 }), plain[end] == 2 else { return nil }
        return Data(plain[plain.startIndex..<end])
    }

    /// The name under which the server puts `text` in a message (`c` and `t`).
    func mark(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: auth)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Base64url without padding.
    static func text(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(_ text: String) -> Data? {
        let isOfIt = text.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
        guard isOfIt else { return nil }
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.utf8.count % 4) % 4))
    }
}
