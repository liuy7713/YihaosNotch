import Foundation

extension XLSX {
    /// One part of the zip, or nil if it isn't there. Names match whatever their case,
    /// as in Office files.
    static func part(_ path: String, in archive: URL, name: String, limit: Int = partLimit) throws -> Data? {
        guard !path.isEmpty, !path.hasPrefix("-") else { return nil }
        guard let (archive, link) = plainlyNamed(archive) else { throw ConvertError.unreadable(name) }
        defer { if let link { try? FileManager.default.removeItem(at: link) } }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // unzip treats [ ] * ? in names as wildcards.
        let escaped = path.replacingOccurrences(of: #"([\[\]*?\\])"#, with: #"\\$1"#, options: .regularExpression)
        process.arguments = ["-p", "-C", archive.path, escaped]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ConvertError.unreadable(name)
        }
        let handle = pipe.fileHandleForReading
        var data = Data()
        while true {
            if Task.isCancelled || data.count > limit {
                process.terminate()
                process.waitUntilExit()
                if Task.isCancelled { throw CancellationError() }
                throw ConvertError.tooLarge(name)
            }
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0, 1: return data   // 1 is a warning, such as bytes before the zip
        case 11: return nil      // no such part
        default: throw ConvertError.unreadable(name)
        }
    }

    /// unzip takes these signs in the archive's own name for a pattern too, and may then read the
    /// file next to it: such a file is given to it through a link, which goes afterwards.
    private static func plainlyNamed(_ archive: URL) -> (archive: URL, link: URL?)? {
        guard archive.lastPathComponent.contains(where: { "[]*?\\".contains($0) }) else { return (archive, nil) }
        let link = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard symlink(archive.path, link.path) == 0 else { return nil }
        return (link, link)
    }
}
