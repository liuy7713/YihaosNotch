import Foundation

/// Where results go: the chosen folder, or Downloads when that can't be used, under a
/// name nothing there has yet; and how to say where they went.
extension ConvertService {
    /// Files inside another app's container, which macOS guards with its own prompt.
    nonisolated static func isInAnotherApp(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
    }

    /// Moves `made` into the chosen folder under a name nothing else has. A folder
    /// that can't be written to (a read-only disk, a mail attachment) falls back to
    /// Downloads, and says so.
    nonisolated static func place(_ made: URL, beside original: URL, destination: SaveLocation,
                                          folder: String) throws -> (url: URL, note: String?) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let preferred: URL = switch destination {
        case .downloads: downloads
        case .original: original.deletingLastPathComponent()
        case .folder: folder.isEmpty ? downloads : URL(fileURLWithPath: folder, isDirectory: true)
        }
        // "Next to the original" isn't for originals inside another app's storage, a
        // temporary folder macOS empties, or an app: those results go to Downloads.
        if destination == .original, isUnsuitableFolder(preferred) {
            return (try moveUnique(made, into: downloads), "The original is kept by another app or in a temporary folder.")
        }
        do {
            return (try moveUnique(made, into: preferred), nil)
        } catch where preferred.standardizedFileURL != downloads.standardizedFileURL {
            return (try moveUnique(made, into: downloads), "Your chosen folder couldn't be saved to.")
        }
    }

    nonisolated static func isUnsuitableFolder(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        return isInAnotherApp(folder) || path.hasPrefix(temporary) || path.hasPrefix("/private/var/folders/")
            || path.hasPrefix("/var/folders/") || path.contains(".app/")
    }

    /// Moves a file or folder into `folder` under a name nothing there has yet.
    nonisolated static func moveUnique(_ made: URL, into folder: URL) throws -> URL {
        let isFolder = (try? made.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let base = isFolder ? made.lastPathComponent : made.deletingPathExtension().lastPathComponent
        let url = OutputNaming.available(base: base, ext: isFolder ? "" : made.pathExtension, in: folder)
        try FileManager.default.moveItem(at: made, to: url)
        return url
    }

    /// Where `results` are, to follow "Saved": "to Downloads", "next to the
    /// original" (one of `sources`), "to Desktop", or "to 2 folders" when a batch went
    /// to several places (beside originals in different folders, some to Downloads).
    /// Goes by where they are, not by the setting, which may have changed since.
    nonisolated static func savedDescription(of results: [URL], from sources: [URL],
                                             downloads: URL = FileManager.default.urls(
                                                 for: .downloadsDirectory, in: .userDomainMask)[0]) -> String {
        func folder(_ url: URL) -> String { url.deletingLastPathComponent().standardizedFileURL.path }
        var folders: [String] = []
        for result in results where !folders.contains(folder(result)) { folders.append(folder(result)) }
        let originals = Set(sources.map(folder))
        let besideOriginals = sources.count > 1 ? "next to the originals" : "next to the original"
        guard let only = folders.first, folders.count == 1 else {
            if !folders.isEmpty, folders.allSatisfy(originals.contains) { return besideOriginals }
            return "to \(folders.count) folders"
        }
        if only == downloads.standardizedFileURL.path { return "to Downloads" }
        if originals.contains(only) { return besideOriginals }
        return "to \(FileManager.default.displayName(atPath: only))"
    }
}
