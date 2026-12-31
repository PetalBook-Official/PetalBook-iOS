import CryptoKit
import Foundation
import Testing
@testable import PetalBook

/// The rules of Core's `docs/design/apps.md` §10, against a server in the test and a key made for it.
@MainActor final class InterfaceUpdateTests {
    private let base = URL.temporaryDirectory.appending(path: "ui \(UUID().uuidString)")
    private let key = Curve25519.Signing.PrivateKey(), reserve = Curve25519.Signing.PrivateKey()
    private let server: TestServer
    private var interfaces: Interfaces!

    private static let packaged = Bundle.main.bundleURL.appending(path: "vendor-web")

    init() async throws {
        server = try await TestServer()
        interfaces = start()
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    // MARK: Aids

    /// As at a start of the app.
    private func start(app: String = "1.3.0", build: String = "1", own: String? = nil, keys other: InterfaceKeys? = nil, disk: Disk = Disk()) -> Interfaces {
        Interfaces(app: Version(app)!, build: build, own: Version(own ?? app)!, packaged: Self.packaged, folder: base, keys: other ?? keys, disk: disk)
    }

    private var keys: InterfaceKeys { keys(key, reserve) }

    private func keys(_ first: Curve25519.Signing.PrivateKey, _ second: Curve25519.Signing.PrivateKey) -> InterfaceKeys {
        InterfaceKeys(first: first.publicKey, reserve: second.publicKey)
    }

    private func startWithoutUpdates() -> Interfaces {
        Interfaces(app: Version("1.3.0")!, build: "1", own: Version("1.3.0")!, packaged: Self.packaged, folder: base, keys: nil)
    }

    private func check(_ disk: Disk = Disk(), keys other: InterfaceKeys? = nil, lowest: Int = 0) async throws -> Version? {
        try await InterfaceUpdates(source: UpdateSource(server: server.url, keys: other ?? keys, lowest: lowest), interfaces: interfaces, disk: disk).check()
    }

    private func leave(_ interfaces: Interfaces) async {
        await interfaces.watch(tick: .milliseconds(1), isActive: { true }) { _ in }
    }

    private func fail(_ interfaces: Interfaces) async {
        await interfaces.watch(tick: .milliseconds(1), isActive: { true }, page: { .failed }) { _ in }
    }

    /// The present start shows it for so many seconds and is then closed.
    private func close(afterSeen seconds: Int) async {
        await Task { [interfaces = interfaces!] in
            var seen = 0
            await interfaces.watch(tick: .milliseconds(1), isActive: {
                if seen == seconds { withUnsafeCurrentTask { $0?.cancel() } }
                seen += 1
                return seen <= seconds
            }) { _ in Issue.record("went back") }
        }.value
    }

    private var fetched: Int { server.asked.filter { $0.hasSuffix(".zip") }.count }
    private var onDisk: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: base.path(percentEncoded: false))) ?? []) }

    private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        try await eventually(what, at: place) { done() }
    }

    private func archive(_ text: String = "new") -> Data {
        ZipMaker.make([.init(name: "index.html", content: Data(text.utf8), deflated: true), .init(name: "assets/a.js", content: Data(count: 50_000), deflated: true)])
    }

    private struct Offer {
        var version = "1.3.1", from = "1.3.0"
        var before: String?, engine: Int?, url: String?, archive: Data?, size: Int?, sha256: String?
    }

    /// Puts a signed list and its archives on the server.
    private func offer(_ offers: [Offer] = [Offer()], serial: Int = 1, platform: String = "ios", signedBy other: Curve25519.Signing.PrivateKey? = nil) throws {
        let interfaces = offers.map { offer -> [String: Any] in
            let archive = offer.archive ?? archive(offer.version), path = "/app/ui/ios/\(offer.version).zip"
            server.set(path, .data(archive))
            var app: [String: Any] = ["from": offer.from]
            app["before"] = offer.before
            var entry: [String: Any] = ["version": offer.version, "app": app, "url": offer.url ?? path, "size": offer.size ?? archive.count]
            entry["sha256"] = offer.sha256 ?? SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
            entry["engine"] = offer.engine
            return entry
        }
        let list = try JSONSerialization.data(withJSONObject: ["platform": platform, "serial": serial, "interfaces": interfaces])
        put(try signed(list, by: other))
    }

    /// The signature's line, and what it signs.
    private func signed(_ list: Data, by other: Curve25519.Signing.PrivateKey? = nil) throws -> Data {
        Data((try (other ?? key).signature(for: list).base64EncodedString() + "\n").utf8) + list
    }

    private func put(_ file: Data) { server.set("/app/ui/ios.list", .data(file)) }

    private func text(of interfaces: Interfaces) -> String? { try? String(contentsOf: interfaces.files.appending(path: "index.html"), encoding: .utf8) }

    /// Fetched, started and in order.
    private func use(_ version: String) async throws {
        try offer([Offer(version: version)])
        #expect(try await check() == Version(version))
        interfaces = start()
        interfaces.ready()
        #expect(text(of: interfaces) == version)
    }

    /// Nothing new, now or at the next start, and nothing left lying about.
    private func expectUnchanged(_ version: String = "1.3.1", sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(interfaces.state.next == nil, sourceLocation: sourceLocation)
        #expect(text(of: interfaces) == version, sourceLocation: sourceLocation)
        #expect(text(of: start()) == version, sourceLocation: sourceLocation)
        #expect(onDisk == ["state.json", version], sourceLocation: sourceLocation)
    }

    // MARK: The way of an update

    @Test func withoutUpdatesTheInterfaceOfTheAppIsUsed() async throws {
        #expect(interfaces.files == Self.packaged)
        try offer([])
        #expect(try await check() == nil)
        #expect(start().files == Self.packaged)
    }

    @Test func aNewInterfaceIsUsedAtTheNextStart() async throws {
        try offer()
        #expect(try await check() == Version("1.3.1"))
        #expect(interfaces.files == Self.packaged, "not under an open page")
        let next = start()
        #expect(text(of: next) == "1.3.1" && next.isOnTrial)
        next.ready()
        #expect(!next.isOnTrial)
        let later = start()
        #expect(text(of: later) == "1.3.1" && !later.isOnTrial)
    }

    @Test func theServerIsToldWhichAppAsksAndGetsNoCookie() async throws {
        let cookie = try #require(HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "session", .value: "secret"]))
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }
        try offer()
        _ = try await check()
        #expect(server.asked == ["/app/ui/ios.list", "/app/ui/ios/1.3.1.zip"])
        for head in server.heads { #expect(head.contains("PetalBook-Client: ios/1.3.0 (bridge 1)\r\n") && !head.lowercased().contains("cookie:")) }
    }

    @Test func whatIsThereIsNotFetchedAgain() async throws {
        try offer()
        _ = try await check()
        #expect(try await check() == nil)
        interfaces = start()
        interfaces.ready()
        #expect(try await check() == nil)
        #expect(server.asked.filter { $0.hasSuffix(".zip") }.count == 1)
    }

    @Test func onlyTheOneInUseIsKept() async throws {
        try await use("1.3.1")
        try await use("1.3.2")
        interfaces = start()
        expectUnchanged("1.3.2")
    }

    /// Also where the one fetched for the app before has a higher version.
    @Test(arguments: [("1.3.1", "1"), ("1.3.0", "2")]) func aNewAppBringsItsOwnInterface(_ app: String, _ build: String) async throws {
        try await use("1.3.8")
        try offer([Offer(version: "1.3.9")], serial: 6)
        _ = try await check()
        interfaces = start()
        await fail(interfaces)
        interfaces = start(app: app, build: build)
        #expect(interfaces.files == Self.packaged)
        #expect(onDisk == ["state.json"])
        #expect(interfaces.state.serial == 6)
        // What did not start is still not tried again.
        let before = fetched
        #expect(try await check() == nil)
        #expect(fetched == before)
    }

    @Test func withUpdatesTurnedOffNothingFetchedIsUsedOrKept() async throws {
        try await use("1.3.1")
        try offer([], serial: 5)
        _ = try await check()
        try FileManager.default.createDirectory(at: base.appending(path: "work-x"), withIntermediateDirectories: true)
        #expect(startWithoutUpdates().files == Self.packaged)
        #expect(onDisk == ["state.json"])
        // Turned on again.
        #expect(start().state.serial == 5)
        #expect(start().files == Self.packaged)
    }

    /// The test server's key is not to vouch for anything in a Release, nor its serials to stand in the way.
    @Test func anotherKeyStartsAnew() async throws {
        try offer(serial: 1_797_957_569)
        _ = try await check()
        interfaces = start()
        interfaces.ready()
        let real = Curve25519.Signing.PrivateKey()
        interfaces = start(keys: keys(real, reserve))
        #expect(interfaces.files == Self.packaged)
        #expect(onDisk == ["state.json"])
        try offer([Offer(version: "1.3.1")], serial: 42, signedBy: real)
        #expect(try await check(keys: keys(real, reserve)) == Version("1.3.1"))
    }

    /// The interface in the package has a version of its own, which may be ahead of the app's.
    @Test func onlyOneNewerThanTheInterfaceInThePackageIsTaken() async throws {
        interfaces = start(own: "1.3.5")
        for version in ["1.3.4", "1.3.5"] {
            try offer([Offer(version: version)])
            #expect(try await check() == nil)
        }
        #expect(fetched == 0)
        try offer([Offer(version: "1.3.6")])
        #expect(try await check() == Version("1.3.6"))
        // Another package under the same version of the app, as while it is made.
        interfaces = start(own: "1.3.7")
        #expect(interfaces.files == Self.packaged && onDisk == ["state.json"])
    }

    /// Which app a list is for goes by the app's version all the same.
    @Test func anOfferIsForTheVersionOfTheApp() async throws {
        interfaces = start(own: "0.3.0.28")
        try offer([Offer(version: "0.3.0.29", from: "1.3.0", before: "1.4.0")])
        #expect(try await check() == Version("0.3.0.29"))
    }

    /// The lists from before this app was made, also after it was installed again and knows no `serial`.
    @Test(arguments: [41, 42]) func aListFromBeforeTheAppIsRefused(_ serial: Int) async throws {
        try offer(serial: serial)
        await #expect(throws: InterfaceUpdates.Refusal.serial) { try await check(lowest: 42) }
        #expect(fetched == 0 && interfaces.state.serial == 0)
        try offer(serial: 43)
        #expect(try await check(lowest: 42) == Version("1.3.1"))
        #expect(try await check(lowest: 42) == nil)
    }

    // MARK: What is taken off the list

    @Test func oneThatWasNotUsedYetGoesWhenItIsNoLongerOffered() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.9")], serial: 2)
        _ = try await check()
        try offer([Offer(version: "1.3.1")], serial: 3)
        #expect(try await check() == nil)
        #expect(onDisk == ["state.json", "1.3.1"], "at once")
        expectUnchanged()
        // A lower one can take its place.
        try offer([Offer(version: "1.3.9")], serial: 4)
        _ = try await check()
        try offer([Offer(version: "1.3.8"), Offer(version: "1.3.9", from: "1.4.0")], serial: 5)
        #expect(try await check() == Version("1.3.8"))
        #expect(text(of: start()) == "1.3.8")
    }

    /// Also after a start that was cut short. A list that is refused takes nothing away.
    @Test func oneWhoseTrialWasCutShortGoesToo() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.9")], serial: 2)
        _ = try await check()
        interfaces = start()
        await close(afterSeen: 12)
        interfaces = start()
        try offer([], serial: 3, signedBy: Curve25519.Signing.PrivateKey())
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
        #expect(interfaces.state.next == "1.3.9")
        try offer([], serial: 3)
        #expect(try await check() == nil)
        expectUnchanged()
        #expect(interfaces.state.tries == 0 && !interfaces.state.isOpen)
    }

    /// One that is on trial stays on the screen, and what its starts counted is not held against the next version.
    @Test func theStartsOfOneVersionAreNotThoseOfAnother() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2)
        _ = try await check()
        interfaces = start()
        await close(afterSeen: 12)
        try offer([], serial: 3)
        _ = try await check()
        #expect(text(of: interfaces) == "1.3.2" && interfaces.state.next == "1.3.2")
        try offer([Offer(version: "1.3.2"), Offer(version: "1.3.3")], serial: 4)
        #expect(try await check() == Version("1.3.3"))
        #expect(interfaces.state.tries == 0)
    }

    @Test func oneInUseStaysWhenItIsNoLongerOffered() async throws {
        try await use("1.3.1")
        try offer([], serial: 2)
        #expect(try await check() == nil)
        expectUnchanged()
    }

    // MARK: When it is asked for

    /// An interface that never says `app.ready` gets its correction too.
    @Test func withoutAWordItAsksAfter25SecondsInFront() async throws {
        try offer([])
        let updates = InterfaceUpdates(source: UpdateSource(server: server.url, keys: keys), interfaces: interfaces)
        var asked = 0, seen = 0
        await updates.begin(tick: .milliseconds(1)) {
            asked += 1
            #expect(!updates.hasBegun)
            if asked.isMultiple(of: 2) { return false }
            seen += 1
            return true
        }
        #expect(seen == 25 && updates.hasBegun)
        try await until("asked") { server.asked.contains("/app/ui/ios.list") }
    }

    @Test func withTheWordItAsksAtOnce() async throws {
        try offer([])
        let updates = InterfaceUpdates(source: UpdateSource(server: server.url, keys: keys), interfaces: interfaces)
        var seen = 0
        await updates.begin(tick: .milliseconds(1)) {
            seen += 1
            if seen == 3 { updates.begin() }
            return true
        }
        #expect(seen == 3 && updates.hasBegun)
    }

    // MARK: What is written down

    /// As before the first unlock of the phone, or damaged.
    @Test(arguments: [true, false]) func aStateThatCannotBeReadIsLeftAlone(_ damaged: Bool) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 7)
        _ = try await check()
        let file = base.appending(path: "state.json"), path = file.path(percentEncoded: false)
        let state = try Data(contentsOf: file)
        if damaged { try Data("{".utf8).write(to: file) } else { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path) }
        interfaces = start()
        #expect(interfaces.files == Self.packaged)
        let asked = server.asked.count
        #expect(try await check() == nil)
        #expect(server.asked.count == asked)
        #expect(onDisk == ["state.json", "1.3.1", "1.3.2"])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        if damaged { try state.write(to: file) }
        #expect(try Data(contentsOf: file) == state)
        #expect(text(of: start()) == "1.3.2")
    }

    @Test func aFieldThatIsMissingDoesNotLoseTheOthers() throws {
        let state = try JSONDecoder().decode(Interfaces.State.self, from: Data(#"{"key":"k","app":"a","serial":7,"later":true}"#.utf8))
        #expect(state == Interfaces.State(key: "k", app: "a", serial: 7))
    }

    @Test func oneWhoseFilesAreGoneIsFetchedAgain() async throws {
        try offer()
        _ = try await check()
        try FileManager.default.removeItem(at: base.appending(path: "1.3.1"))
        interfaces = start()
        #expect(interfaces.files == Self.packaged)
        #expect(try await check() == Version("1.3.1"))
        #expect(text(of: start()) == "1.3.1")
    }

    /// Every file is safe on the disk before the state names the folder.
    @Test func theFilesAreSafeBeforeTheyAreNamed() async throws {
        let log = Log()
        let disk = Disk(sync: { try $0.synchronize(); log.add("sync") }, save: { try $0.write(to: $1, options: .atomic); log.add("save") })
        interfaces = start(disk: disk)
        try offer()
        _ = try await check(disk)
        #expect(log.all == ["save", "sync", "sync", "save"])
    }

    // MARK: Going back

    @Test func afterAFailureTheLastGoodOneComesBackAndTheNewOneIsNotTriedAgain() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        interfaces = start()
        #expect(text(of: interfaces) == "1.3.2")
        var back: URL?
        await interfaces.watch(tick: .milliseconds(1), isActive: { true }, page: { .failed }) { back = $0 }
        #expect(interfaces.state.failed == ["1.3.2"])
        #expect(back == interfaces.files)
        #expect(text(of: interfaces) == "1.3.1")
        #expect(try await check() == nil)
        expectUnchanged()
        // A word that comes too late changes nothing.
        interfaces.ready()
        expectUnchanged()
    }

    @Test func withoutAGoodOneTheAppsOwnComesBack() async throws {
        try offer()
        _ = try await check()
        interfaces = start()
        await fail(interfaces)
        #expect(interfaces.files == Self.packaged)
        #expect(start().files == Self.packaged)
    }

    @Test func aWordInTimeKeepsTheNewOne() async throws {
        try offer()
        _ = try await check()
        interfaces = start()
        var ticks = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: {
            ticks += 1
            if ticks == 19 { self.interfaces.ready() }
            return true
        }) { _ in Issue.record("went back") }
        #expect(text(of: interfaces) == "1.3.1")
    }

    @Test func timeInTheBackgroundDoesNotCount() async throws {
        try offer()
        _ = try await check()
        interfaces = start()
        var ticks = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: {
            ticks += 1
            if ticks == 100 { self.interfaces.ready() }
            return ticks < 10
        }) { _ in Issue.record("went back") }
        #expect(!interfaces.isOnTrial)
    }

    /// The device was busy, perhaps. The last good one comes at once, and the new one again at the next start.
    @Test func aStartWithoutAWordIsAMissAndTheThirdAFailure() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for time in 1...3 {
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.2" && interfaces.isOnTrial, "start \(time)")
            await leave(interfaces)
            #expect(text(of: interfaces) == "1.3.1" && !interfaces.isOnTrial)
            #expect(interfaces.state.failed == (time < 3 ? [] : ["1.3.2"]))
            // Still on the disk, it is not fetched again.
            #expect(try await check() == nil && fetched == 2)
        }
        expectUnchanged()
        #expect(text(of: start()) == "1.3.1")
    }

    @Test func aMissThatIsNoLongerOfferedIsWithdrawnAtOnce() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        interfaces = start()
        await leave(interfaces)
        try offer([], serial: 2)
        _ = try await check()
        #expect(interfaces.state.next == nil && !onDisk.contains("1.3.2"))
        #expect(text(of: start()) == "1.3.1")
    }

    /// Before the page has begun to load nothing is known of the interface: iOS may take long to start its process.
    @Test func timeBeforeThePageLoadsDoesNotCount() async throws {
        try offer()
        _ = try await check()
        interfaces = start()
        var ticks = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: { true }, page: {
            ticks += 1
            if ticks == 69 { self.interfaces.ready() }
            return ticks <= 50 ? .waiting : .begun
        }) { _ in Issue.record("went back") }
        #expect(!interfaces.isOnTrial && interfaces.state.good == "1.3.1" && interfaces.state.failed == [])
    }

    /// Else the person would look at nothing for ever, and no correction would be asked for.
    @Test func aPageThatNeverLoadsIsLeftAndIsNoMiss() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for _ in 1...4 {
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.2" && interfaces.isOnTrial)
            await interfaces.watch(tick: .milliseconds(1), isActive: { true }, page: { .waiting }) { _ in }
            #expect(text(of: interfaces) == "1.3.1" && !interfaces.isOnTrial)
            #expect(interfaces.state.tries == 0 && interfaces.state.failed == [])
        }
    }

    /// The page itself could not go on: that is no matter of time.
    @Test func aPageThatFailsIsAFailureAtOnce() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        interfaces = start()
        var ticks = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: { true }, page: {
            ticks += 1
            return ticks < 3 ? .begun : .failed
        }) { _ in }
        #expect(ticks == 3 && interfaces.state.failed == ["1.3.2"])
        #expect(text(of: interfaces) == "1.3.1" && text(of: start()) == "1.3.1")
    }

    /// Closed before it was in front for 12 seconds: that says nothing about the interface.
    /// Every other start shows the last good one, in case it is the new one that ends the app.
    @Test func aStartThatEndsEarlyCondemnsNothing() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for _ in 0..<5 {
            #expect(text(of: start()) == "1.3.2")
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.1" && !interfaces.isOnTrial)
            #expect(try await check() == nil)
        }
        interfaces = start()
        interfaces.ready()
        #expect(text(of: start()) == "1.3.2" && start().state.failed == [])
    }

    /// Closed by the person each time before the 20 seconds are over. The third time says enough.
    @Test func theThirdStartWithoutAWordIsAFailure() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for time in 1...3 {
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.2" && interfaces.isOnTrial)
            await close(afterSeen: 12)
            #expect(interfaces.state.tries == time)
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.1" && !interfaces.isOnTrial)
        }
        #expect(interfaces.state.failed == ["1.3.2"])
        #expect(try await check() == nil)
        expectUnchanged()
        try offer([Offer(version: "1.3.3")])
        _ = try await check()
        #expect(interfaces.state.tries == 0 && start().isOnTrial)
    }

    /// Three times 11 seconds, or in the background, are nothing; and a word at the third start is in time.
    @Test func aShortLookOrALateWordIsNoFailure() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for seconds in [0, 11, 11, 11, 12, 12] {
            interfaces = start()
            #expect(interfaces.isOnTrial)
            await close(afterSeen: seconds)
            interfaces = start()
        }
        interfaces = start()
        var seen = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: {
            seen += 1
            if seen == 19 { self.interfaces.ready() }
            return true
        }) { _ in Issue.record("went back") }
        #expect(text(of: start()) == "1.3.2" && start().state.failed == [] && start().state.tries == 0)
    }

    /// Without a network a good interface needs about 10 seconds to say `app.ready`: closed before that, it has not failed.
    @Test func oneThatReportsAfter10SecondsAndIsClosedAfter7HasNotFailed() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        for _ in 1...3 {
            interfaces = start()
            #expect(text(of: interfaces) == "1.3.2" && interfaces.isOnTrial)
            await close(afterSeen: 7)
            #expect(interfaces.state.tries == 0)
            _ = start()
        }
        interfaces = start()
        var seen = 0
        await interfaces.watch(tick: .milliseconds(1), isActive: {
            seen += 1
            if seen == 10 { self.interfaces.ready() }
            return true
        }) { _ in Issue.record("went back") }
        #expect(text(of: start()) == "1.3.2" && start().state.failed == [])
    }

    /// The word of the page, or that it did not come, is written down as soon as there is room again.
    @Test(arguments: [true, false]) func aFullDiskAtTheEndOfTheTrialForgetsNothing(_ isReady: Bool) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        let full = Switch()
        interfaces = start(disk: Disk(save: { data, file in
            if full.isOn { throw POSIXError(.ENOSPC) }
            try data.write(to: file, options: .atomic)
        }))
        full.isOn = true
        if isReady { interfaces.ready() } else { await fail(interfaces) }
        #expect(text(of: interfaces) == (isReady ? "1.3.2" : "1.3.1"))
        full.isOn = false
        let file = base.appending(path: "state.json")
        try await until("written") { (try? JSONDecoder().decode(Interfaces.State.self, from: Data(contentsOf: file))) == interfaces.state }
        #expect(interfaces.state.good == (isReady ? "1.3.2" : "1.3.1") && interfaces.state.failed == (isReady ? [] : ["1.3.2"]))
    }

    /// What cannot be written down before the trial is not tried: it could end the app at every start.
    @Test func withAFullDiskNothingNewIsTried() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        _ = try await check()
        let full = Switch()
        full.isOn = true
        interfaces = start(disk: Disk(save: { data, file in
            if full.isOn { throw POSIXError(.ENOSPC) }
            try data.write(to: file, options: .atomic)
        }))
        #expect(text(of: interfaces) == "1.3.1" && !interfaces.isOnTrial)
        // Room again, and something else is written: that must not say that there was a trial.
        full.isOn = false
        try interfaces.change { $0.serial = 9 }
        #expect(text(of: start()) == "1.3.2")
    }

    // MARK: What is refused

    @Test func aWrongSignatureIsRefused() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2, signedBy: Curve25519.Signing.PrivateKey())
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
        expectUnchanged()
        #expect(interfaces.state.serial == 1)
    }

    @Test func aListChangedAfterSigningIsRefused() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        let list = Data(#"{"platform":"ios","serial":9,"interfaces":[]}"#.utf8)
        var file = try signed(list)
        file.append(10)
        put(file)
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
        put(try signed(list).prefix(89) + Data(#"{"platform":"ios","serial":8,"interfaces":[]}"#.utf8))
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
        expectUnchanged()
    }

    /// The first line is the Base64 of the 64 bytes and nothing else, then one line feed. What follows is signed as it is.
    @Test func aFirstLineThatIsNotTheSignatureIsRefused() async throws {
        try await use("1.3.1")
        let list = Data((#"{"platform":"ios","serial":9,"interfaces":[]}"# + "\n").utf8)
        let signature = try key.signature(for: list), line = signature.base64EncodedString()
        // The same 64 bytes, written with a last character that has bits that count for nothing.
        let other = line.dropLast(3) + String(UnicodeScalar(line.dropLast(2).utf8.last! + 1)) + "=="
        let lines: [String] = ["", line, line + "\r\n", line + " \n", " " + line + "\n", line + "\n\n", String(line.dropLast(2)) + "\n",
                               String(line.dropLast()) + "\n", signature.dropLast().base64EncodedString() + "\n",
                               (signature + Data([0])).base64EncodedString() + "\n", other + "\n", "x\n"]
        for first in lines {
            put(Data(first.utf8) + list)
            await #expect(throws: InterfaceUpdates.Refusal.signature, "\(first.debugDescription)") { try await check() }
        }
        for file in [Data(), list, Data(line.utf8), signature + list] {
            put(file)
            await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
        }
        expectUnchanged()
        #expect(interfaces.state.serial == 1)
        // As it should be, with the line feed at the end signed too.
        put(Data((line + "\n").utf8) + list)
        #expect(try await check() == nil)
        #expect(interfaces.state.serial == 9)
    }

    @Test func aLowerSerialIsRefused() async throws {
        try await use("1.3.1")
        try offer([], serial: 5)
        _ = try await check()
        interfaces = start()
        try offer([Offer(version: "1.3.2")], serial: 4)
        await #expect(throws: InterfaceUpdates.Refusal.serial) { try await check() }
        expectUnchanged()
        #expect(interfaces.state.serial == 5)
    }

    @Test func aListForAnotherPlatformIsRefused() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 7, platform: "android")
        await #expect(throws: InterfaceUpdates.Refusal.platform) { try await check() }
        expectUnchanged()
        #expect(interfaces.state.serial == 1)
    }

    @Test(arguments: [("1.3.1", nil), ("1.4.0", nil), ("1.2.0", "1.3.0"), ("x", nil), ("1.3.0", "x")] as [(String, String?)])
    func anInterfaceForAnotherAppVersionIsNotTaken(_ from: String, _ before: String?) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.9", from: from, before: before)], serial: 2)
        #expect(try await check() == nil)
        #expect(!server.asked.contains("/app/ui/ios/1.3.9.zip"))
        expectUnchanged()
    }

    @Test func anInterfaceThatNeedsAnEngineIsNotTaken() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", engine: 1)])
        #expect(try await check() == nil)
        expectUnchanged()
    }

    @Test func theNewestForThisAppIsTaken() async throws {
        try offer([Offer(version: "1.2.6", from: "1.2.0", before: "1.3.0"), Offer(version: "1.3.9"), Offer(version: "1.3.10"), Offer(version: "1.4.1", from: "1.4.0")])
        #expect(try await check() == Version("1.3.10"))
    }

    @Test(arguments: ["1.3.0", "1.3.1", "1.2.9", "../1.4", "1.3.2-a"]) func anInterfaceThatIsNotNewerIsNotTaken(_ version: String) async throws {
        try await use("1.3.1")
        try offer([Offer(version: version, url: "/app/ui/ios/a.zip")])
        #expect(try await check() == nil)
        expectUnchanged()
    }

    @Test func aWrongHashIsRefused() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", sha256: String(repeating: "0", count: 64))])
        await #expect(throws: InterfaceUpdates.Refusal.hash) { try await check() }
        expectUnchanged()
    }

    @Test(arguments: [-1, 1]) func aWrongSizeIsRefused(_ more: Int) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", archive: archive(), size: archive().count + more)])
        await #expect(throws: InterfaceUpdates.Refusal.size) { try await check() }
        expectUnchanged()
    }

    /// The end is not waited for: no more is written than was signed.
    @Test func aServerThatSendsTooMuchIsCutOff() async throws {
        try await use("1.3.1")
        let written = Log()
        let disk = Disk(write: { try $0.write(contentsOf: $1); written.add(String($1.count)) })
        func bytes() -> Int { written.all.compactMap { Int($0) }.reduce(0, +) }
        try offer([Offer(version: "1.3.2", archive: Data(count: 5_000_000), size: 1000)])
        await #expect(throws: InterfaceUpdates.Refusal.size) { try await check(disk) }
        #expect(bytes() < 3000)
        try offer([Offer(version: "1.3.2", size: 100_000_001)])
        let before = fetched
        await #expect(throws: InterfaceUpdates.Refusal.size) { try await check(disk) }
        #expect(fetched == before)
        put(Data(count: 5_000_000))
        await #expect(throws: InterfaceUpdates.Refusal.size) { try await check(disk) }
        #expect(bytes() < 1_005_000)
        expectUnchanged()
    }

    @Test(arguments: [ZipMaker.Entry(name: "../../out", content: Data("x".utf8)), .init(name: "/tmp/petalbook-out", content: Data("x".utf8)),
                      .init(name: "a", content: Data("..".utf8), mode: 0o120777)])
    func anArchiveThatWritesOutsideItsFolderIsRefused(_ entry: ZipMaker.Entry) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", archive: ZipMaker.make([.init(name: "index.html"), entry]))])
        await #expect(throws: ZipArchive.Fault.self) { try await check() }
        expectUnchanged()
        #expect(!FileManager.default.fileExists(atPath: "/tmp/petalbook-out"))
        #expect(!FileManager.default.fileExists(atPath: base.deletingLastPathComponent().appending(path: "out").path(percentEncoded: false)))
    }

    @Test func anArchiveWithoutAStartPageIsRefused() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", archive: ZipMaker.make([.init(name: "dist/index.html")]))])
        await #expect(throws: InterfaceUpdates.Refusal.content) { try await check() }
        expectUnchanged()
    }

    /// The hash is right, so it would be as wrong the next time: it is not fetched again.
    @Test(arguments: [[ZipMaker.Entry(name: "dist/index.html")], [.init(name: "index.html"), .init(name: "../a")],
                      [.init(name: "index.html"), .init(name: "a"), .init(name: "a/b")], [.init(name: "index.html"), .init(name: "straße"), .init(name: "STRASSE")],
                      [.init(name: "index.html"), .init(name: String(repeating: "a", count: 300))], [.init(name: "index.html", content: Data([7]), deflated: true, isGarbled: true)]])
    func anArchiveWithAFaultOfItsOwnIsFetchedOnce(_ entries: [ZipMaker.Entry]) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", archive: ZipMaker.make(entries))])
        await #expect(throws: (any Error).self) { try await check() }
        expectUnchanged()
        let before = fetched
        interfaces = start()
        #expect(try await check() == nil)
        #expect(fetched == before && interfaces.state.failed == ["1.3.2"])
        try offer([Offer(version: "1.3.3")])
        #expect(try await check() == Version("1.3.3"))
    }

    @Test func onlyTheArchiveWaitsForAnotherNetworkInLowDataMode() {
        let url = server.url
        #expect(!InterfaceUpdates.request(url, app: Version("1.3.0")!, isArchive: true).allowsConstrainedNetworkAccess)
        #expect(InterfaceUpdates.request(url, app: Version("1.3.0")!, isArchive: false).allowsConstrainedNetworkAccess)
    }

    @Test(arguments: ["https://elsewhere.example/a.zip", "//elsewhere.example/a.zip", "a.zip", "/api/a.zip", "/app/ui/../../api/a.zip", "/app/ui/%2e%2e/a.zip"])
    func anArchiveFromElsewhereIsRefused(_ address: String) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2", url: address)])
        await #expect(throws: InterfaceUpdates.Refusal.address) { try await check() }
        expectUnchanged()
    }

    @Test func aRedirectIsNotFollowed() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        server.set("/app/ui/ios/1.3.2.zip", .redirect("/elsewhere.zip"))
        server.set("/elsewhere.zip", .data(archive("1.3.2")))
        await #expect(throws: InterfaceUpdates.Refusal.answer(302)) { try await check() }
        #expect(!server.asked.contains("/elsewhere.zip"))
        expectUnchanged()
    }

    // MARK: What goes wrong on the way

    @Test func aBrokenDownloadLeavesThePresentOneAndIsTriedAgain() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")])
        let whole = archive("1.3.2")
        server.set("/app/ui/ios/1.3.2.zip", .cut(whole.prefix(whole.count / 2), of: whole.count))
        await #expect(throws: (any Error).self) { try await check() }
        expectUnchanged()
        server.set("/app/ui/ios/1.3.2.zip", .data(whole))
        #expect(try await check() == Version("1.3.2"))
    }

    /// The disk is full at any moment: after so many writes that go well. They are: the list, `serial`, the archive,
    /// two files with one `sync` each, and `next`.
    @Test(arguments: 0...8) func aFullDiskLeavesThePresentOne(_ writes: Int) async throws {
        try await use("1.3.1")
        let left = Counter(writes)
        let disk = Disk(write: { try left.take(); try $0.write(contentsOf: $1) }, sync: { try left.take(); try $0.synchronize() },
                        save: { try left.take(); try $0.write(to: $1, options: .atomic) })
        let file = try Data(contentsOf: base.appending(path: "state.json"))
        interfaces = start(disk: disk)
        #expect(try Data(contentsOf: base.appending(path: "state.json")) == file, "no write at the start")
        try offer([Offer(version: "1.3.2")], serial: 2)
        do {
            // Enough for everything: then the update is there.
            #expect(try await check(disk) == Version("1.3.2"))
            #expect(writes >= 8)
        } catch {
            #expect(writes < 8)
            #expect((error as? POSIXError)?.code == .ENOSPC)
            #expect(onDisk == ["state.json", "1.3.1"], "at once, not only at the next start")
            #expect(interfaces.state.failed == [], "no fault of the interface")
            expectUnchanged()
        }
    }

    /// A disk that is really full: `TEST_RUNNER_PB_SMALL_DISK=<a volume of a few MB> xcodebuild test …`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PB_SMALL_DISK"] != nil)) func aDiskThatIsReallyFull() async throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["PB_SMALL_DISK"]!).appending(path: "ui")
        defer { try? FileManager.default.removeItem(at: disk) }
        func start() -> Interfaces { Interfaces(app: Version("1.3.0")!, build: "1", own: Version("1.3.0")!, packaged: Self.packaged, folder: disk, keys: keys) }
        interfaces = start()
        try offer()
        _ = try await check()
        interfaces = start()
        interfaces.ready()
        var random = SystemRandomNumberGenerator()
        let noise = Data((0..<8_000_000).map { _ in UInt8.random(in: 0...255, using: &random) }), zeros = Data(count: 60_000_000)
        // Too large to fetch, and too large only once it is unpacked.
        for (version, content) in [("1.3.2", noise), ("1.3.3", zeros)] {
            try offer([Offer(version: version, archive: ZipMaker.make([.init(name: "index.html"), .init(name: "a", content: content, deflated: true)]))])
            do {
                _ = try await check()
                Issue.record("the disk is not full")
            } catch {
                let cocoa = error as NSError
                #expect(cocoa.code == NSFileWriteOutOfSpaceError || cocoa.code == Int(ENOSPC), "\(error)")
            }
            #expect(text(of: interfaces) == "1.3.1" && text(of: start()) == "1.3.1" && start().state.next == nil)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: disk.path(percentEncoded: false))) == ["state.json", "1.3.1"])
        }
    }

    // MARK: What Core's tool makes

    /// `TEST_RUNNER_PB_TOOL_OUTPUT=<a folder> xcodebuild test …`: in `public/` what Core's tool made, `ios.list` and
    /// `ios/*.zip`, and a file `keys` with the two public keys, one on each line.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PB_TOOL_OUTPUT"] != nil)) func whatCoresToolMakesIsTaken() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["PB_TOOL_OUTPUT"]!)
        let lines = try String(contentsOf: folder.appending(path: "keys"), encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
        try #require(lines.count == 2)
        let source = try #require(UpdateSource(setting: "YES", key: lines[0], reserve: lines[1], lowest: "0", server: server.url))
        let file = try Data(contentsOf: folder.appending(path: "public/ios.list"))
        let list = try JSONDecoder().decode(InterfaceList.self, from: file.dropFirst(89))
        // As the newest app that anything in it is for.
        let newest = try #require(list.interfaces.filter { $0.engine ?? 0 <= 0 }.max { Version($0.app.from)! < Version($1.app.from)! })
        let app = try #require(Version(newest.app.from)), chosen = try #require(list.choose(for: app))
        let archive = try Data(contentsOf: folder.appending(path: "public/" + chosen.offer.url.dropFirst("/app/ui/".count)))

        /// A start on an empty disk, with these two on the server.
        func check(_ file: Data, _ archive: Data) async throws -> Version? {
            try? FileManager.default.removeItem(at: base)
            put(file)
            server.set(chosen.offer.url, .data(archive))
            interfaces = start(app: app.text, own: "0", keys: source.keys)
            return try await InterfaceUpdates(source: source, interfaces: interfaces).check()
        }
        /// With one byte changed, at the start, inside and at the end.
        func changed(_ data: Data, at places: [Int]) -> [Data] {
            (places + [data.count / 4, data.count / 2, data.count - 1]).map { place in
                var other = data
                other[place] ^= 1
                return other
            }
        }
        #expect(try await check(file, archive) == chosen.version)
        interfaces = start(app: app.text, own: "0", keys: source.keys)
        #expect(interfaces.running == chosen.version)
        #expect(try String(contentsOf: interfaces.files.appending(path: "version.txt"), encoding: .utf8) == chosen.version.text + "\n")
        #expect(FileManager.default.fileExists(atPath: interfaces.files.appending(path: "navEntries.json").path(percentEncoded: false)))
        // In the signature, its line feed and the list.
        for other in changed(file, at: [0, 40, 87, 88, 89]) {
            await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check(other, archive) }
        }
        for other in changed(archive, at: [0, 30]) {
            await #expect(throws: InterfaceUpdates.Refusal.hash) { try await check(file, other) }
            #expect(interfaces.state.next == nil && onDisk == ["state.json"])
        }
    }

    // MARK: The settings of the build

    @Test func updatesAreOnOnlyWithTheSettingAndBothKeys() {
        func hex(_ key: Curve25519.Signing.PrivateKey) -> String { key.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined() }
        let first = hex(key), second = hex(reserve)
        func on(_ setting: String?, _ key: String?, _ other: String?, _ lowest: String? = "0") -> UpdateSource? {
            UpdateSource(setting: setting, key: key, reserve: other, lowest: lowest, server: server.url)
        }
        #expect(on("YES", first, second) != nil)
        #expect(on("NO", first, second) == nil && on(nil, first, second) == nil && on("", first, second) == nil)
        for wrong in ["", nil, "00", String(repeating: "x", count: 64)] {
            #expect(on("YES", wrong, second) == nil && on("YES", first, wrong) == nil)
        }
        #expect(on("YES", first, first) == nil && on("YES", first, first.uppercased()) == nil, "no reserve")
        for wrong in [nil, "", "-1", "x"] { #expect(on("YES", first, second, wrong) == nil) }
        #expect(on("YES", first, second, "42")?.lowest == 42)
        #expect(on("YES", first, second)?.keys.first.rawRepresentation == key.publicKey.rawRepresentation)
        #expect(on("YES", first, second)?.keys.reserve.rawRepresentation == reserve.publicKey.rawRepresentation)
        #expect(UpdateSource.current == nil, "no key in the repository")
    }

    // MARK: The reserve key

    @Test func aListOfTheReserveKeyIsTaken() async throws {
        try offer(signedBy: reserve)
        #expect(try await check() == Version("1.3.1"))
        #expect(text(of: start()) == "1.3.1")
    }

    /// The one in use, one that did not start, and one that waits for its first start.
    private func useSome() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2)
        _ = try await check()
        interfaces = start()
        await fail(interfaces)
        try offer([Offer(version: "1.3.3")], serial: 900)
        _ = try await check()
    }

    @Test func theReserveKeyTakesOverAndNothingChangesUnderTheOpenPage() async throws {
        try await useSome()
        let before = fetched
        try offer([Offer(version: "1.3.4")], serial: 3, signedBy: reserve)
        #expect(try await check() == nil)
        #expect(fetched == before)
        #expect(onDisk == ["state.json", "1.3.1"], "the one that is running")
        #expect(text(of: interfaces) == "1.3.1")
        let state = interfaces.state
        #expect(state.serial == 3 && state.good == nil && state.next == nil && !state.isOpen && state.tries == 0 && state.failed == [])
        // Nothing more in this start.
        let asked = server.asked.count
        #expect(try await check() == nil)
        #expect(server.asked.count == asked)
        interfaces.ready()
        #expect(interfaces.state == state)

        interfaces = start()
        #expect(interfaces.files == Self.packaged)
        #expect(onDisk == ["state.json"])
        #expect(try await check() == Version("1.3.4"))
        #expect(text(of: start()) == "1.3.4")
    }

    @Test func theFirstKeyIsRefusedForGood() async throws {
        try await use("1.3.1")
        try offer([], serial: 2, signedBy: reserve)
        _ = try await check()
        func expectRefused(_ interfaces: Interfaces) async throws {
            self.interfaces = interfaces
            try offer([Offer(version: "9")], serial: 1_000_000)
            await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check() }
            #expect(interfaces.state.serial == 2 && interfaces.state.next == nil)
        }
        try await expectRefused(start())
        _ = startWithoutUpdates()
        try await expectRefused(start())
        try await expectRefused(start(app: "1.3.0", build: "2"))
        // The reserve counts on, and its own `serial` does not go back.
        try offer([], serial: 1, signedBy: reserve)
        await #expect(throws: InterfaceUpdates.Refusal.serial) { try await check() }
    }

    /// Who has the first key may have signed the largest numbers there are.
    @Test(arguments: [true, false]) func hugeNumbersOfTheFirstKeyDoNotStandInTheWayOfTheReserve(_ isStarted: Bool) async throws {
        let huge = "999999999.999999999"
        try offer([Offer(version: huge)], serial: Int.max)
        #expect(try await check() == Version(huge))
        if isStarted {
            interfaces = start()
            interfaces.ready()
        }
        try offer([Offer(version: "20261223.103000")], serial: 42, signedBy: reserve)
        #expect(try await check() == nil)
        #expect(interfaces.state.serial == 42)
        interfaces = start()
        #expect(interfaces.files == Self.packaged)
        #expect(try await check() == Version("20261223.103000"))
        interfaces = start()
        #expect(text(of: interfaces) == "20261223.103000")
    }

    @Test func theLowestSerialHoldsForBothKeys() async throws {
        try await use("1.3.1")
        try offer([], serial: 42, signedBy: reserve)
        await #expect(throws: InterfaceUpdates.Refusal.serial) { try await check(lowest: 42) }
        #expect(interfaces.state.serial == 1 && interfaces.state.good == "1.3.1")
        try offer([], serial: 43, signedBy: reserve)
        _ = try await check(lowest: 42)
        #expect(interfaces.state.serial == 43)
    }

    /// The trial goes on: the word keeps nothing, and without it the app's own comes back, not the one before.
    @Test(arguments: ["word", "nothing"]) func aTrialDuringTheChangeWritesNothingBack(_ end: String) async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2)
        _ = try await check()
        interfaces = start()
        // Counted, then the list of the reserve key comes.
        var seen = 0, isChanged = false, back: URL?
        let watching = Task { [interfaces = interfaces!] in
            await interfaces.watch(tick: .milliseconds(1), isActive: {
                if seen == 13 { return isChanged }
                seen += 1
                return true
            }) { back = $0 }
        }
        try await until("counted") { interfaces.state.tries == 1 }
        try offer([], serial: 3, signedBy: reserve)
        #expect(try await check() == nil)
        #expect(onDisk == ["state.json", "1.3.2"], "the one that is on trial")
        let state = interfaces.state
        #expect(state.good == nil && state.next == nil && state.tries == 0)
        if end == "word" { interfaces.ready() }
        isChanged = true
        await watching.value
        #expect(interfaces.state == state)
        #expect(back == (end == "word" ? nil : Self.packaged))
        #expect(interfaces.files == (end == "word" ? base.appending(path: "1.3.2") : Self.packaged))
        #expect(start().files == Self.packaged)
        #expect(onDisk == ["state.json"])
    }

    @Test func aStartThatHasNotCountedYetDoesNotCountAfterTheChange() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2)
        _ = try await check()
        interfaces = start()
        try offer([], serial: 3, signedBy: reserve)
        _ = try await check()
        await close(afterSeen: 12)
        #expect(interfaces.state.tries == 0)
    }

    @Test func aFullDiskAtTheChangeLeavesTheOldStateWhole() async throws {
        try await useSome()
        let file = base.appending(path: "state.json")
        let full = Switch()
        let disk = Disk(save: { data, file in
            if full.isOn { throw POSIXError(.ENOSPC) }
            try data.write(to: file, options: .atomic)
        })
        interfaces = start(disk: disk)
        let state = interfaces.state, before = try Data(contentsOf: file), there = onDisk
        full.isOn = true
        try offer([Offer(version: "1.3.4")], serial: 3, signedBy: reserve)
        await #expect(throws: POSIXError.self) { try await check(disk) }
        #expect(try Data(contentsOf: file) == before)
        #expect(onDisk == there && interfaces.state == state)
        // The first key still counts.
        full.isOn = false
        try offer([Offer(version: "1.3.5")], serial: 901)
        #expect(try await check(disk) == Version("1.3.5"))
    }

    /// Its keys: the reserve, and a new one.
    @Test func aLaterAppWithTheReserveAsItsFirstKeyKeepsWhatItKnows() async throws {
        try await use("1.3.1")
        try offer([Offer(version: "1.3.2")], serial: 2, signedBy: reserve)
        _ = try await check()
        interfaces = start()
        _ = try await check()
        interfaces = start()
        interfaces.ready()
        let new = Curve25519.Signing.PrivateKey(), later = keys(reserve, new)
        interfaces = start(keys: later)
        #expect(text(of: interfaces) == "1.3.2" && interfaces.state.serial == 2)
        interfaces = start(build: "2", keys: later)
        #expect(interfaces.state.serial == 2)
        try offer([Offer(version: "1.3.3")], serial: 1000)
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check(keys: later) }
        // And the new one takes over in the same way.
        try offer([Offer(version: "1.3.3")], serial: 1, signedBy: new)
        #expect(try await check(keys: later) == nil)
        interfaces = start(keys: later)
        try offer([Offer(version: "1.3.3")], serial: 2)
        await #expect(throws: InterfaceUpdates.Refusal.signature) { try await check(keys: later) }
        try offer([Offer(version: "1.3.3")], serial: 1, signedBy: new)
        #expect(try await check(keys: later) == Version("1.3.3"))
    }

    @Test func versions() {
        #expect(Version("1.3.10")! > Version("1.3.9")! && Version("1.3")! == Version("1.3.0")! && Version("2")! > Version("1.99")!)
        for text in ["", ".", "1.", ".1", "1..2", "1.-2", "1.+2", "1.a", "1.2.3.4.5", "1/2", "１", "9999999999"] { #expect(Version(text) == nil) }
    }
}

private final class Counter: @unchecked Sendable {
    private var left: Int
    private let lock = NSLock()
    init(_ left: Int) { self.left = left }
    func take() throws {
        try lock.withLock {
            left -= 1
            if left < 0 { throw POSIXError(.ENOSPC) }
        }
    }
}

private final class Log: @unchecked Sendable {
    private var entries: [String] = []
    private let lock = NSLock()
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
