import Foundation
import Testing
@testable import PetalBook

/// Each test has a folder of its own; the archive is to stay in `new` inside it.
final class ZipArchiveTests {
    private let base = URL.temporaryDirectory.appending(path: "zip \(UUID().uuidString)")
    private var new: URL { base.appending(path: "new") }

    init() throws { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: base) }

    private func unpack(_ archive: Data, limit: Int = 1_000_000) throws {
        let file = base.appending(path: "a.zip")
        try archive.write(to: file)
        try ZipArchive.unpack(file, to: new, limit: limit)
    }

    @Test func filesComeOutAsTheyWere() throws {
        let long = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try unpack(ZipMaker.make([.init(name: "index.html", content: Data("<p>".utf8)), .init(name: "assets/", mode: 0o040755),
                                  .init(name: "assets/a.js", content: long, deflated: true), .init(name: "empty"), .init(name: "none", deflated: true),
                                  .init(name: "无/é.txt", content: Data("x".utf8), mode: 0)]))
        #expect(FileManager.default.files(in: new).count == 5)
        #expect(try Data(contentsOf: new.appending(path: "assets/a.js")) == long)
        #expect(try Data(contentsOf: new.appending(path: "index.html")) == Data("<p>".utf8))
        #expect(try Data(contentsOf: new.appending(path: "无/é.txt")) == Data("x".utf8))
        #expect(try Data(contentsOf: new.appending(path: "none")).isEmpty)
    }

    @Test(arguments: ["../out", "a/../../out", "/out", "//out", "a//b", "./out", "..", "a\\..\\..\\out", "C:\\out", "C:out", "a\u{0}b", "", "/",
                      "../\u{301}out", "../\u{301}d/../\u{301}out", "a\\\u{301}out", "C:\u{301}out"])
    func aNameThatLeadsOutOfTheFolderIsRefused(_ name: String) {
        #expect(throws: ZipArchive.Fault.name) { try unpack(ZipMaker.make([.init(name: "index.html"), .init(name: name, content: Data("x".utf8))])) }
        // Refused as a whole, before the first file.
        #expect(FileManager.default.files(in: base) == ["a.zip"])
    }

    @Test func anAbsolutePathIsRefused() {
        let target = base.appending(path: "out").path(percentEncoded: false)
        #expect(throws: ZipArchive.Fault.name) { try unpack(ZipMaker.make([.init(name: target, content: Data("x".utf8))])) }
        #expect(!FileManager.default.fileExists(atPath: target))
    }

    /// A link that points out of the folder, and then a file written through it.
    @Test func aLinkIsRefused() {
        #expect(throws: ZipArchive.Fault.kind) {
            try unpack(ZipMaker.make([.init(name: "a", content: Data("..".utf8), mode: 0o120777), .init(name: "a/out", content: Data("x".utf8))]))
        }
        #expect(FileManager.default.files(in: base) == ["a.zip"])
    }

    @Test(arguments: [UInt32(0o020644), 0o060644, 0o010644, 0o140644]) func aDeviceOrPipeIsRefused(_ mode: UInt32) {
        #expect(throws: ZipArchive.Fault.kind) { try unpack(ZipMaker.make([.init(name: "a", mode: mode)])) }
    }

    @Test func twoNamesForOneFileAreRefused() {
        for second in ["a.js", "A.js"] {
            #expect(throws: ZipArchive.Fault.name) { try unpack(ZipMaker.make([.init(name: "a.js"), .init(name: second)])) }
        }
    }

    @Test func theTwoNamesOfAnEntryMustAgree() {
        #expect(throws: ZipArchive.Fault.malformed) { try unpack(ZipMaker.make([.init(name: "a", localName: "b")])) }
    }

    @Test func moreThanTheLimitIsRefused() {
        #expect(throws: ZipArchive.Fault.tooLarge) { try unpack(ZipMaker.make([.init(name: "a", content: Data(count: 2000), deflated: true)]), limit: 1000) }
    }

    @Test(arguments: [10, 3000]) func aFileOfAnotherSizeThanSaidIsRefused(_ said: Int) {
        for deflated in [true, false] {
            #expect(throws: (any Error).self) { try unpack(ZipMaker.make([.init(name: "a", content: Data(count: 2000), deflated: deflated, size: said)])) }
        }
    }

    @Test func anEncryptedFileIsRefused() {
        #expect(throws: ZipArchive.Fault.unsupported) { try unpack(ZipMaker.make([.init(name: "a", flags: 1)])) }
    }

    /// Cut off: an error. Damaged: never a crash and nothing outside, but perhaps other content; that is for the hash to find.
    @Test func brokenArchivesDoNoHarm() {
        let whole = ZipMaker.make([.init(name: "index.html", content: Data("some text".utf8), deflated: true), .init(name: "b", content: Data("b".utf8))])
        for length in 0..<whole.count { #expect(throws: (any Error).self) { try unpack(whole.prefix(length)) } }
        for place in 0..<whole.count {
            var broken = whole
            broken[place] ^= 0xff
            try? FileManager.default.removeItem(at: new)
            try? unpack(broken)
            #expect(FileManager.default.files(in: base).allSatisfy { $0 == "a.zip" || $0.hasPrefix("new/") })
        }
    }
}
