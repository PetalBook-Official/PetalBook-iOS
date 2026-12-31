import Foundation
import os
import Testing
import UserNotifications
@testable import PetalBook

/// Core's `client/push/testdata/vectors.json`.
struct Vector: Decodable, CustomTestStringConvertible, Sendable {
    let name, `private`, `public`, auth, sealed: String
    let notice, plain: String?
    let shown: Shown?
    struct Shown: Decodable, Sendable { let title: String; let body: String? }
    var testDescription: String { name }

    private final class Here {}
    static let all: [Vector] = {
        let url = Bundle(for: Here.self).url(forResource: "vectors", withExtension: "json")!
        return try! JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
    }()

    var keys: PushKeys { PushKeys(bytes: PushKeys.data(`private`)! + PushKeys.data(`public`)! + PushKeys.data(auth)!)! }
    var content: UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.body = "New share or invitation"
        content.userInfo = ["aps": ["alert": ["body": "New share or invitation"]], "n": notice ?? "", "g": "shares", "e": sealed]
        return content
    }
}

struct PushKeysTests {
    @Test(arguments: Vector.all) func theVectors(_ one: Vector) {
        let plain = PushKeys.data(one.sealed).flatMap { one.keys.open($0) }
        #expect(plain.map { String(decoding: $0, as: UTF8.self) } == one.plain)
    }

    /// What the extension hands the system.
    @Test(arguments: Vector.all) func whatIsShown(_ one: Vector) {
        let content = one.content, out = Pushed.content(content, keys: one.keys)
        #expect(out.title == (one.shown?.title ?? ""))
        #expect(out.body == (one.shown.map { $0.body ?? "" } ?? "New share or invitation"))
        #expect(out.userInfo["n"] as? String == content.userInfo["n"] as? String)
    }

    @Test func withoutKeysOrDetailsTheSentenceStays() {
        let one = Vector.all[1]
        #expect(Pushed.content(one.content, keys: nil).body == "New share or invitation")
        for wrong: Any in [1, "", "!!", "a", String(repeating: "A", count: 5000)] {
            let content = one.content
            content.userInfo["e"] = wrong
            #expect(Pushed.content(content, keys: one.keys) == content)
        }
    }

    @Test func nothingTraps() {
        let keys = Vector.all[1].keys, good = PushKeys.data(Vector.all[1].sealed)!
        for count in 0..<min(good.count, 200) { #expect(keys.open(good.prefix(count)) == nil) }
        for index in 0..<90 {
            var bad = good
            bad[bad.startIndex + index] ^= 0xff
            _ = keys.open(bad)
        }
        // A slice does not start at 0.
        #expect(keys.open((Data([0]) + good).dropFirst()) != nil)
    }

    @Test func madeKeysAreAsTheServerTakesThem() throws {
        let one = PushKeys.make(), other = PushKeys.make()
        #expect(one.publicKey.count == 65 && one.publicKey.first == 4 && one.auth.count == 16)
        #expect(one.auth != other.auth && one.publicKey != other.publicKey)
        #expect(PushKeys(bytes: one.bytes) == one)
        #expect(PushKeys(bytes: one.bytes.dropLast()) == nil)
        #expect(PushKeys.text(Data([251, 255, 254, 1])) == "-__-AQ")
        #expect(PushKeys.data("-__-AQ") == Data([251, 255, 254, 1]))
        #expect(PushKeys.data("+/==") == nil)
    }

    @Test func aMarkIsTheStartOfAnHMAC() {
        // HMAC-SHA256 with a key of 16 bytes 0x33 over "todo:t1".
        let keys = PushKeys(bytes: Data(repeating: 1, count: 32) + Data([4]) + Data(repeating: 0, count: 64) + Data(repeating: 0x33, count: 16))!
        #expect(keys.mark("todo:t1").count == 16)
        #expect(keys.mark("todo:t1") != keys.mark("todo:t2"))
        #expect(keys.mark("todo:t1") == "271f3a77efa95a42")
    }

    @Test func whatAMessageSays() {
        let one = Pushed(["n": "announcement:3", "g": "announcements"])
        #expect(one.id == "announcement:3" && one.group == .announcements)
        #expect(Pushed(["n": "", "g": "somethingNew"]) .group == .results)
        #expect(Pushed([:]).group == .results)
        for wrong: Any in ["", "a/b", "a b", "ä", String(repeating: "a", count: 201), 3] { #expect(Pushed(["n": wrong]).id == nil) }
        #expect(Pushed.path("a_b:c-1") == "/notifications/a_b:c-1")
        #expect(Pushed.path(nil) == "/notifications")
        #expect(Pushed.path("../x") == "/notifications")
        #expect(Pushed.read(["read": ["a", "b/c", "announcement:1"]]) == ["a", "announcement:1"])
        #expect(Pushed.read(["read": "a"]) == nil)
        #expect(Pushed.read(["n": "a"]) == nil)
    }

    /// The work and the end of its time may both come to hand it over.
    @Test func theHandlerIsCalledOnce() async {
        let came = UNMutableNotificationContent()
        came.body = "as it came"
        let handed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let one = HandedOnce(came) { content in
            let body = content.body
            handed.withLock { $0.append(body) }
        }
        nonisolated(unsafe) let it = one
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<100 { group.addTask { it.hand() } }
        }
        one.hand(UNMutableNotificationContent())
        #expect(handed.withLock { $0 } == ["as it came"])
    }
}
