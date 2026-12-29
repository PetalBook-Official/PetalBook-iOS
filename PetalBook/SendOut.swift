import LinkPresentation
import UIKit

/// What the page sends to another app: `share.open`, Core's `docs/design/apps.md` §7.11. Payloads are checked here.
struct SendOut: Equatable {
    struct File: Equatable {
        /// Below `petalbook://app/`: nothing else is fetched.
        var url: URL
        /// What the other app is told it is called.
        var name: String
    }
    enum Content: Equatable {
        case words(text: String?, url: URL?)
        case files([File])
    }
    /// Names it for the sheet, and is not part of the text.
    var title: String?
    var content: Content
    /// What was pressed, in CSS px of the page.
    var at: CGRect

    /// Of all the files together.
    static let mostBytes = 100 * 1024 * 1024
    private static let mostFiles = 20

    /// Nil: not what the contract allows. `pdf` is not taken, as `share.open.pdf` is not listed.
    static func read(_ payload: [String: Any]) -> SendOut? {
        func given(_ name: String) -> Any? { payload[name].flatMap { $0 is NSNull ? nil : $0 } }
        /// Characters are counted as code points, as the web cuts them.
        func text(_ value: Any, _ most: Int) -> String? { (value as? String).flatMap { $0.unicodeScalars.count <= most ? $0 : nil } }
        guard let at = rect(payload["at"]), given("pdf") == nil else { return nil }

        var title: String?
        if let value = given("title") {
            guard let said = text(value, 300) else { return nil }
            title = said.isEmpty ? nil : said
        }
        var words: String?, address: URL?
        if let value = given("text") {
            guard let said = text(value, 50_000), !said.isEmpty else { return nil }
            words = said
        }
        if let value = given("url") {
            guard let said = text(value, 4096), let url = URL(string: said), ["http", "https"].contains(url.scheme?.lowercased()),
                  url.host()?.isEmpty == false else { return nil }
            address = url
        }
        if let value = given("files") {
            guard words == nil, address == nil, let all = value as? [[String: Any]], (1...mostFiles).contains(all.count) else { return nil }
            var files: [File] = []
            for one in all {
                guard let path = one["path"] as? String, let url = Self.address(path),
                      let name = one["name"] as? String, !name.isEmpty, name.utf8.count <= 4096 else { return nil }
                files.append(File(url: url, name: name))
            }
            return SendOut(title: title, content: .files(files), at: at)
        }
        guard words != nil || address != nil else { return nil }
        return SendOut(title: title, content: .words(text: words, url: address), at: at)
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let all = value as? [String: Any] else { return nil }
        let four = ["x", "y", "width", "height"].compactMap { name -> Double? in
            // A truth value is a number to `NSNumber`, and not one here.
            guard let number = all[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
            return number.doubleValue
        }
        guard four.count == 4, four[2] >= 0, four[3] >= 0 else { return nil }
        return CGRect(x: four[0], y: four[1], width: four[2], height: four[3])
    }

    /// The address a file is fetched from: a file of a space or of a page shared on its own, or the export of one page.
    /// No host, no `..`, no query but the export's. Nil for anything else.
    static func address(_ path: String) -> URL? {
        guard path.utf8.count <= 8192, path.hasPrefix("/"), !path.contains("#"), !path.contains("\\"),
              let url = URL(string: "petalbook://app" + path, encodingInvalidCharacters: false) else { return nil }
        let cut = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var parts = cut[0].split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        let isPlain = parts.allSatisfy { part in
            guard !part.isEmpty, let read = part.removingPercentEncoding else { return false }
            return read != "." && read != ".." && !read.contains("/") && !read.contains("\0")
        }
        guard isPlain else { return nil }
        // The fixed words only as they are written here.
        let isDevice = parts.first == "device"
        if isDevice { parts.removeFirst() }
        guard parts.first == "api" else { return nil }
        parts.removeFirst()
        let query = cut.count > 1 ? String(cut[1]) : nil
        if parts.count >= 4, parts[0] == "spaces", parts[2] == "files" { return query == nil ? url : nil }
        if parts.count >= 5, !isDevice, parts[0] == "shared", parts[3] == "files" { return query == nil ? url : nil }
        guard parts.count == 3, parts[0] == "spaces", parts[2] == "export",
              query?.wholeMatch(of: /page=[^&=]+&format=(md|html)/) != nil else { return nil }
        return url
    }

    /// The last part of a name, without what is not seen or turns the direction of the text, and no longer than the system
    /// takes: 255 bytes, its ending kept.
    static func fileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let clean = String(String.UnicodeScalarView(last.unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }))
        if ["", ".", "..", "/"].contains(clean) { return "file" }
        guard clean.utf8.count > 255 else { return clean }
        let ending = (clean as NSString).pathExtension
        let kept = ending.isEmpty || ending.utf8.count > 20 ? "" : "." + ending
        var stem = String(clean.dropLast(kept.count))
        while stem.utf8.count + kept.utf8.count > 255 { stem.removeLast() }
        return stem + kept
    }

    /// Where the sheet points, in the web view. `at` is of the page's layout, and the part of it in view can begin elsewhere
    /// (`offset`, `scale`: the page's `visualViewport`). Never outside the view, and never of no size.
    static func anchor(_ at: CGRect, offset: CGPoint, scale: CGFloat, in bounds: CGRect) -> CGRect {
        let x = (at.minX - offset.x) * scale, y = (at.minY - offset.y) * scale
        let left = min(max(x, bounds.minX), bounds.maxX - 1), top = min(max(y, bounds.minY), bounds.maxY - 1)
        let right = min(max(x + at.width * scale, left + 1), bounds.maxX), bottom = min(max(y + at.height * scale, top + 1), bounds.maxY)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Nil: the answer is the file. `body`: the start of what came in its place.
    static func refusal(status: Int, body: Data = Data()) -> ShellBridge.Refusal? {
        struct Said: Decodable { let error: String }
        return switch status {
        case 200: nil
        case 404: .gone
        case 413: .tooLarge
        case 507: .diskFull
        case 503 where (try? JSONDecoder().decode(Said.self, from: body))?.error == "not_cached": .offline
        default: .failed
        }
    }

    /// Why nothing was sent, in the contract's words.
    static func refusal(_ error: any Error) -> ShellBridge.Refusal {
        if let refusal = error as? ShellBridge.Refusal { return refusal }
        if let failure = error as? Engine.Failure {
            return failure.code == .offline ? .offline : failure.code == .diskFull ? .diskFull : .failed
        }
        if let error = error as? URLError {
            let offline: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                                            .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff, .callIsActive]
            return offline.contains(error.code) ? .offline : .failed
        }
        let error = error as NSError
        let isFull = error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError
            || error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)
        return isFull ? .diskFull : .failed
    }
}

/// The folders that hold what was fetched to be sent, one for each time. Not removed as the sheet closes: the other app may
/// still read. They go at the next start and after a day.
enum SendFolder {
    static let prefix = "share-out-"
    static let kept: TimeInterval = 24 * 60 * 60

    static func make(in temporary: URL = .temporaryDirectory) throws -> URL {
        let folder = temporary.appending(path: prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Those older than a day. `now` nil: all of them, as at a start.
    static func sweep(_ temporary: URL, now: Date?) {
        for folder in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where folder.lastPathComponent.hasPrefix(prefix) {
            if let now, let made = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, now.timeIntervalSince(made) < kept { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// While the app goes on: after a day, also one in which it was suspended.
    static func removeLater(_ folder: URL) {
        Task.detached {
            try? await Task.sleep(for: .seconds(kept))
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// The first thing of the sheet where it has a title, which names it: the title is the subject of a message and the sheet's own heading.
final class SentItem: NSObject, UIActivityItemSource {
    private let item: Any
    private let title: String

    init(_ item: Any, title: String) {
        self.item = item
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { item }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { item }
    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { title }

    /// The symbol drawn into a bitmap of its own: handed over as it is, a symbol is drawn in no color the sheet can show.
    private static func pageIcon() -> UIImage? {
        let symbol = UIImage(systemName: "doc.text", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44))?
            .withTintColor(.systemGray, renderingMode: .alwaysOriginal)
        guard let symbol else { return nil }
        let side: CGFloat = 80
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            symbol.draw(at: CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2))
        }
    }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let data = LPLinkMetadata()
        data.title = title
        if let url = item as? URL { data.originalURL = url }
        // A text has no picture of its own: the system would draw an empty one. A file and a link keep theirs.
        if item is String, let page = Self.pageIcon() { data.iconProvider = NSItemProvider(object: page) }
        return data
    }
}
