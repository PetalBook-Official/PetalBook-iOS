import Foundation
import Testing
@testable import PetalBook

struct OriginTests {
    let origin = Origin("https://app.example.org")!

    @Test(arguments: ["https://app.example.org/s/a?b#c", "https://app.example.org:443/", "HTTPS://APP.example.org/"])
    func inside(_ url: String) { #expect(origin.classify(URL(string: url)!) == .inside) }

    @Test(arguments: ["http://app.example.org/", "https://app.example.org:8443/", "https://app.example.org.evil.test/", "mailto:a@example.org"])
    func external(_ url: String) { #expect(origin.classify(URL(string: url)!) == .external) }

    @Test(arguments: ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,a", "tel:1", "https://user:pw@app.example.org/"])
    func dropped(_ url: String) { #expect(origin.classify(URL(string: url)!) == .drop) }

    @Test func builtOriginIsHTTPS() { #expect(Origin(BuiltOrigin.server)?.url.scheme == "https") }
}
