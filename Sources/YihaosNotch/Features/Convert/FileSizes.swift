import Foundation

/// How big the dropped files and the results are, folders included.
extension ConvertService {
    nonisolated static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    @concurrent
    nonisolated static func measure(_ urls: [URL]) async -> Int64 {
        size(of: urls)
    }

    /// Files, and folders with everything in them, added up as it goes; cut short when
    /// it's cancelled.
    nonisolated static func size(of urls: [URL]) -> Int64 {
        var total: Int64 = 0
        for url in urls {
            if Task.isCancelled { break }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard values?.isDirectory == true else {
                total += Int64(values?.fileSize ?? 0)
                continue
            }
            guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
            else { continue }
            for case let item as URL in items {
                if Task.isCancelled { break }
                total += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
}
