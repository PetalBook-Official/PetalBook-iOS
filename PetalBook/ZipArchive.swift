import Compression
import Foundation

/// Unpacks an update of the interface. iOS has no public way to read a zip, only to inflate what is in it, so this
/// reads the little that is needed: files and folders, stored or deflated. Everything else is refused as a whole.
/// The caller has checked the archive's hash, so the checksums inside are not looked at.
enum ZipArchive {
    enum Fault: Error { case malformed, unsupported, name, kind, tooLarge }

    private struct Entry {
        let path: String, isFolder: Bool, deflated: Bool, size: Int, content: Range<Int>
    }

    /// `folder` is new; what is left in it after an error is the caller's to delete.
    static func unpack(_ archive: URL, to folder: URL, limit: Int, disk: Disk = Disk()) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let entries = try entries(of: data)
        var total = 0
        for entry in entries {
            total += entry.size
            guard total <= limit else { throw Fault.tooLarge }
        }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for entry in entries {
            let place = folder.appending(path: entry.path)
            do { try files.createDirectory(at: entry.isFolder ? place : place.deletingLastPathComponent(), withIntermediateDirectories: true) } catch let error as CocoaError
                where [.fileWriteFileExists, .fileWriteInvalidFileName].contains(error.code) { throw Fault.name }
            if !entry.isFolder { try unpack(entry, of: data, to: place, disk) }
        }
    }

    private static func unpack(_ entry: Entry, of data: Data, to place: URL, _ disk: Disk) throws {
        // Only a file that is not there yet, and never through a link.
        let descriptor = open(place.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        // Not a full disk, but a name that the disk does not take or takes for another one.
        if descriptor < 0, [EEXIST, EISDIR, ENOTDIR, ENAMETOOLONG, EILSEQ].contains(errno) { throw Fault.name }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        if entry.deflated { try inflate(entry, of: data, to: file, disk) } else { try disk.write(file, data[entry.content]) }
        try disk.sync(file)
    }

    private static func inflate(_ entry: Entry, of data: Data, to file: FileHandle, _ disk: Disk) throws {
        var from = entry.content.lowerBound, written = 0
        let filter = try InputFilter(.decompress, using: .zlib) { count -> Data? in
            let part = data[from..<min(from + count, entry.content.upperBound)]
            from = part.endIndex
            return part.isEmpty ? nil : part
        }
        func next() throws -> Data? {
            do { return try filter.readData(ofLength: 65536) } catch { throw Fault.malformed }
        }
        while let part = try next(), !part.isEmpty {
            written += part.count
            guard written <= entry.size else { throw Fault.malformed }
            try disk.write(file, part)
        }
        guard written == entry.size else { throw Fault.malformed }
    }

    // MARK: The list of files, at the end of the archive

    private static func entries(of data: Data) throws -> [Entry] {
        let end = try endRecord(of: data)
        let count = try data.number(end + 10, 2), start = try data.number(end + 16, 4)
        // An archive in parts, or one with the larger numbers of Zip64.
        guard try data.number(end + 4, 4) == 0, try data.number(end + 8, 2) == count, count < 0xffff, start < 0xffff_ffff else { throw Fault.unsupported }
        var entries: [Entry] = [], names: Set<String> = [], at = start
        for _ in 0..<count {
            guard try data.number(at, 4) == 0x0201_4b50 else { throw Fault.malformed }
            let flags = try data.number(at + 8, 2), method = try data.number(at + 10, 2)
            let packed = try data.number(at + 20, 4), size = try data.number(at + 24, 4), offset = try data.number(at + 42, 4)
            let name = try data.part(at + 46, data.number(at + 28, 2))
            guard flags & 1 == 0, method == 0 || method == 8 else { throw Fault.unsupported }
            let kind = try data.number(at + 40, 2) & 0o170000
            // A link, a device or a pipe.
            guard [0, 0o100000, 0o040000].contains(kind) else { throw Fault.kind }
            let (path, isFolder) = try Self.path(name)
            // On some disks two names that differ only in case are one file.
            guard names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Fault.name }

            guard try data.number(offset, 4) == 0x0403_4b50, try data.part(offset + 30, data.number(offset + 26, 2)) == name else { throw Fault.malformed }
            let begin = try offset + 30 + name.count + data.number(offset + 28, 2)
            guard begin + packed <= start, method == 8 || packed == size, !isFolder || size == 0 else { throw Fault.malformed }
            entries.append(Entry(path: path, isFolder: isFolder, deflated: method == 8, size: size, content: begin..<begin + packed))
            at += try 46 + name.count + data.number(at + 30, 2) + data.number(at + 32, 2)
        }
        guard at <= end else { throw Fault.malformed }
        return entries
    }

    private static func endRecord(of data: Data) throws -> Int {
        // It ends with a comment of up to 65,535 bytes.
        var at = data.count - 22
        let last = max(0, at - 0xffff)
        while at >= last {
            if try data.number(at, 4) == 0x0605_4b50, try at + 22 + data.number(at + 20, 2) == data.count { return at }
            at -= 1
        }
        throw Fault.malformed
    }

    /// A path below the folder and nothing else. Judged by its bytes, as the disk does: to Swift a "/" with an accent
    /// is another letter.
    private static func path(_ name: Data) throws -> (String, isFolder: Bool) {
        let isFolder = name.last == UInt8(ascii: "/"), bytes = isFolder ? name.dropLast() : name
        guard let path = String(data: bytes, encoding: .utf8), !bytes.contains(where: { [0, UInt8(ascii: "\\"), UInt8(ascii: ":")].contains($0) }) else { throw Fault.name }
        for part in bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false) where part.isEmpty || part.elementsEqual(".".utf8) || part.elementsEqual("..".utf8) {
            throw Fault.name
        }
        return (path, isFolder)
    }
}

private extension Data {
    func part(_ at: Int, _ count: Int) throws -> Data {
        guard at >= 0, count >= 0, at + count <= self.count else { throw ZipArchive.Fault.malformed }
        return self[at..<at + count]
    }

    /// Little-endian, as everything in a zip.
    func number(_ at: Int, _ bytes: Int) throws -> Int {
        try part(at, bytes).reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}
