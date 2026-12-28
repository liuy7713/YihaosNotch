import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// What a dropped file is, as far as converting goes.
enum ConvertKind: String, Sendable, CaseIterable {
    case image, pdf, document, markdown, movie, audio, presentation, spreadsheet
}

/// A format the notch can make. Each is offered only for the kinds that can become it
/// (see `ConvertCatalog.targets`).
enum ConvertTarget: String, Sendable, CaseIterable, Identifiable {
    case jpeg, png, heic, pdf, smallerPDF, text, word, html, mp4, m4a, wav, powerPoint, excel, csv
    /// The same photo without its background, and the same video taking less space.
    case cutout, smallerVideo
    /// Some of a PDF's pages, which have to be chosen first, so it's never among the formats
    /// a file can become (see `PagePicker`).
    case somePages

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png, .cutout: "png"
        case .heic: "heic"
        case .pdf, .smallerPDF, .somePages: "pdf"
        case .text: "txt"
        case .word: "docx"
        case .html: "html"
        case .mp4, .smallerVideo: "mp4"
        case .m4a: "m4a"
        case .wav: "wav"
        case .powerPoint: "pptx"
        case .excel: "xlsx"
        case .csv: "csv"
        }
    }

    /// The button's label. `combining` is several files becoming one PDF.
    /// The button's name. A video's sound alone says what it is; for audio files
    /// "M4A" is enough.
    func label(combining: Bool = false, fromVideo: Bool = false) -> String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .pdf: combining ? "One PDF" : "PDF"
        case .smallerPDF: "Smaller PDF"
        case .text: "Text"
        case .word: "Word"
        case .html: "HTML"
        case .mp4: "MP4"
        case .m4a: fromVideo ? "Sound only (M4A)" : "M4A"
        case .wav: "WAV"
        case .powerPoint: "PowerPoint"
        case .excel: "Excel"
        case .csv: "CSV"
        case .cutout: "Remove background"
        case .smallerVideo: "Smaller video"
        case .somePages: "Pick pages…"
        }
    }

    /// Changes the file rather than its format, so it's offered apart from the formats,
    /// in a row of its own.
    var isEdit: Bool { self == .cutout || self == .smallerVideo }

    /// What the panel says while it's being made from files of `kind`.
    func progressTitle(from kind: ConvertKind?) -> String {
        switch self {
        case .cutout: "Removing the background…"
        case .smallerVideo: "Making the video smaller…"
        case .somePages: "Copying the pages…"
        case .text where kind == .image || kind == .pdf: "Reading the text…"
        default: "Converting to \(label())…"
        }
    }

    /// The type a file already in this format has, so it isn't offered again.
    var type: UTType? {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .pdf: .pdf
        case .text: .plainText
        case .word: UTType("org.openxmlformats.wordprocessingml.document")
        case .html: .html
        case .mp4: .mpeg4Movie
        case .m4a: .mpeg4Audio
        case .wav: .wav
        case .powerPoint: UTType("org.openxmlformats.presentationml.presentation")
        case .excel: UTType("org.openxmlformats.spreadsheetml.sheet")
        case .csv: .commaSeparatedText
        case .smallerPDF, .cutout, .smallerVideo, .somePages: nil
        }
    }
}

enum ConvertCatalog {
    static let wordTypes: [UTType] = [
        "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc",
        "org.oasis-open.opendocument.text", "com.microsoft.word.wordml",
    ].compactMap { UTType($0) }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    /// Opened by PowerPoint or Keynote (Keynote can't open .odp). Slide shows (.pps,
    /// .ppsx) and files with macros are left out: PowerPoint starts the show or asks
    /// about the macros.
    static let presentationTypes: [UTType] = [
        "org.openxmlformats.presentationml.presentation", "com.microsoft.powerpoint.ppt",
        "org.oasis-open.opendocument.presentation", "com.apple.iwork.keynote.key", "com.apple.iwork.keynote.sffkey",
    ].compactMap { UTType($0) }

    /// Opened by Excel or Numbers (Numbers can't open .ods; CSV only when one of them is
    /// there, otherwise it's text).
    static let spreadsheetTypes: [UTType] = [
        "org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls",
        "org.oasis-open.opendocument.spreadsheet", "com.apple.iwork.numbers.numbers",
        "com.apple.iwork.numbers.sffnumbers",
    ].compactMap { UTType($0) }

    static let pagesTypes: [UTType] = [
        "com.apple.iwork.pages.pages", "com.apple.iwork.pages.sffpages",
    ].compactMap { UTType($0) }

    /// Keynote, Numbers and Pages documents, by extension: the types are only known on
    /// a Mac that has the apps.
    static let iWorkExtensions: [String: ConvertApp] = ["key": .keynote, "numbers": .numbers, "pages": .pages]

    /// Word documents Pages opens, when Word isn't there to.
    static let pagesOpensExtensions: Set<String> = ["doc", "docx"]

    static func kind(of url: URL) -> ConvertKind? {
        let ext = url.pathExtension.lowercased()
        if markdownExtensions.contains(ext) { return .markdown }
        // macOS can't play MKV; MatroskaConverter copies what's inside into an MP4.
        if ext == "mkv" { return .movie }
        if let app = iWorkExtensions[ext] {
            // A .key file may also be a private key (text), not a presentation.
            guard isIWorkDocument(url) else { return nil }
            return switch app {
            case .keynote: .presentation
            case .numbers: .spreadsheet
            default: .document
            }
        }
        guard let type = UTType(filenameExtension: ext) else { return nil }
        return kind(of: type)
    }

    static func kind(of type: UTType) -> ConvertKind? {
        if type.conforms(to: .pdf) { return .pdf }
        if presentationTypes.contains(where: type.conforms(to:)) { return .presentation }
        if spreadsheetTypes.contains(where: type.conforms(to:)) { return .spreadsheet }
        if type.conforms(to: .commaSeparatedText), ConvertApp.isInstalled(.excel) || ConvertApp.isInstalled(.numbers) {
            return .spreadsheet
        }
        if pagesTypes.contains(where: type.conforms(to:)) { return .document }
        if let markdown = UTType("net.daringfireball.markdown"), type.conforms(to: markdown) { return .markdown }
        // Images ImageIO can read: not SVG, which is an image to UTType but not to ImageIO.
        if type.conforms(to: .image) { return imageTypes.contains(type.identifier) ? .image : nil }
        if wordTypes.contains(where: type.conforms(to:)) || type.conforms(to: .rtf) || type.conforms(to: .rtfd)
            || type.conforms(to: .html) || type.conforms(to: .plainText) {
            return .document
        }
        let playable = audiovisualTypes.contains(type.identifier)
        if type.conforms(to: .movie), playable { return .movie }
        if type.conforms(to: .audio), playable { return .audio }
        return nil
    }

    /// The same for each of many files. The extension says it all but for Keynote, Numbers and
    /// Pages documents, so it's worked out once for each: a drop can be thousands of files.
    static func kinds(of urls: [URL]) -> [ConvertKind?] {
        var known: [String: ConvertKind?] = [:]
        return urls.map { url in
            let ext = url.pathExtension.lowercased()
            if let kind = known[ext] { return kind }
            let kind = kind(of: url)
            if iWorkExtensions[ext] == nil { known.updateValue(kind, forKey: ext) }
            return kind
        }
    }

    /// A Keynote, Numbers or Pages document is a zip or a package folder. One that
    /// can't be read (yet) counts: it's judged by its name. So does one whose contents
    /// iCloud has moved off this Mac: reading it would wait for the download, and this
    /// runs as the pointer moves over the notch.
    /// A link is judged by the file it points to, so the check and the read look at
    /// the same file. `isDataless` and `firstBytes` are for tests.
    static func isIWorkDocument(_ url: URL, isDataless: (URL) -> Bool? = isDataless,
                                firstBytes: (URL) -> Data? = firstBytes) -> Bool {
        let target = url.resolvingSymlinksInPath()
        if (try? target.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { return true }
        // Not downloaded, or no telling: by name.
        guard isDataless(target) == false, let bytes = firstBytes(target) else { return true }
        return bytes == Data("PK".utf8)
    }

    /// The file is in iCloud Drive but not downloaded: only its name and size are here.
    /// Asks the file system, which never downloads it. nil if it can't be told.
    static func isDataless(_ url: URL) -> Bool? {
        var info = stat()
        // stat, not lstat: whatever a link points to is what would be read.
        guard stat(url.path, &info) == 0 else { return nil }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }

    private static func firstBytes(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 2)
    }

    /// Everything the files can all become, in the order of the first file's kind.
    /// A format every file is already in is left out, except that several files can
    /// still become one PDF.
    static func targets(for urls: [URL]) -> [ConvertTarget] {
        let kinds = kinds(of: urls)
        guard !kinds.isEmpty, kinds.allSatisfy({ $0 != nil }) else { return [] }
        let several = urls.count > 1
        var result = available(targets(for: kinds[0]!, several: several), for: urls[0])
        // Files with the same extension, all of a kind it knows, can become the same.
        var extensions: Set = [urls[0].pathExtension.lowercased()]
        for (url, kind) in zip(urls, kinds).dropFirst() where extensions.insert(url.pathExtension.lowercased()).inserted {
            let allowed = Set(available(targets(for: kind!, several: several), for: url))
            result = result.filter(allowed.contains)
        }
        let types = extensions.map { UTType(filenameExtension: $0) }
        return result.filter { target in
            if target == .pdf, several { return true }
            guard let targetType = target.type else { return true }
            return !types.allSatisfy { $0?.conforms(to: targetType) == true }
        }
    }

    static func targets(for kind: ConvertKind, several: Bool) -> [ConvertTarget] {
        switch kind {
        case .image: [.jpeg, .png, .heic, .pdf, .text, .cutout]
        case .pdf: several ? [.pdf, .png, .jpeg, .text] : [.png, .jpeg, .text, .smallerPDF]
        case .document: [.pdf, .word, .text]
        case .markdown: [.pdf, .word, .html]
        case .movie: [.mp4, .m4a, .smallerVideo]
        case .audio: [.m4a, .wav]
        case .presentation: [.pdf, .png, .jpeg, .powerPoint]
        case .spreadsheet: [.pdf, .excel, .csv]
        }
    }

    /// The apps that can turn `url` into `target`, best first, one of which has to be
    /// installed; empty when macOS does it alone. Office comes first: it knows its own
    /// files best. Word documents aren't here: without Word or Pages, macOS's text
    /// system converts them (see `app(for:to:useWord:)`).
    static func apps(for url: URL, to target: ConvertTarget) -> [ConvertApp] {
        let ext = url.pathExtension.lowercased()
        if let app = iWorkExtensions[ext], kind(of: url) != nil { return [app] }
        switch kind(of: url) {
        case .presentation:
            return ext == "odp" ? [.powerPoint] : [.powerPoint, .keynote]
        case .spreadsheet:
            // An .xlsx becomes CSV here; others are saved as one by the app first.
            if target == .csv, XLSX.canRead(url) { return [] }
            return ext == "ods" ? [.excel] : [.excel, .numbers]
        default:
            return []
        }
    }

    /// The app that converts `url` to `target`, or nil when macOS does it. Word or
    /// Pages makes PDFs and Word files from documents when the setting allows: Word
    /// from anything it reads, Pages from Word files.
    static func app(for url: URL, to target: ConvertTarget, useWord: Bool) -> ConvertApp? {
        let needed = apps(for: url, to: target)
        if !needed.isEmpty { return needed.first(where: ConvertApp.isInstalled) }
        guard useWord, target == .pdf || target == .word,
              [.document, .markdown].contains(kind(of: url))
        else { return nil }
        if ConvertApp.isInstalled(.word) { return .word }
        let pages = kind(of: url) == .document && pagesOpensExtensions.contains(url.pathExtension.lowercased())
        return pages && ConvertApp.isInstalled(.pages) ? .pages : nil
    }

    /// Leaves out what needs an app that isn't installed. An .xlsx still becomes CSV.
    static func available(_ targets: [ConvertTarget], for url: URL) -> [ConvertTarget] {
        targets.filter { target in
            let needed = apps(for: url, to: target)
            return needed.isEmpty || needed.contains(where: ConvertApp.isInstalled)
        }
    }

    /// The apps a file needs, one of them, when none is installed and that's why
    /// nothing is offered.
    static func missingApps(for url: URL) -> [ConvertApp]? {
        guard let kind = kind(of: url), available(targets(for: kind, several: false), for: url).isEmpty else {
            return nil
        }
        let needed = apps(for: url, to: .pdf)
        return needed.isEmpty ? nil : needed
    }

    /// Whether `target` turns all of `urls` into a single file.
    static func combines(_ urls: [URL], into target: ConvertTarget) -> Bool {
        // One of each extension: they're all pictures and PDFs or none is.
        var seen: Set<String> = []
        return target == .pdf && urls.count > 1 && urls.allSatisfy {
            !seen.insert($0.pathExtension.lowercased()).inserted || [.image, .pdf].contains(kind(of: $0))
        }
    }

    /// "3 photos", "2 PDFs", "4 files".
    static func describe(_ urls: [URL]) -> String {
        guard urls.count > 1 else { return urls.first?.lastPathComponent ?? "" }
        let kinds = kinds(of: urls)
        let noun = Set(kinds).count == 1 ? kinds[0].map(noun) ?? "files" : "files"
        return "\(urls.count) \(noun)"
    }

    /// Why a drop can't be converted: the kind of file isn't supported (yet), some of
    /// the files can't be converted, it needs an app that isn't installed, or the
    /// files can't become any one format together. Nil when they can be converted.
    struct Refusal: Equatable, Sendable {
        let title: String
        let detail: String
    }

    static func refusal(for urls: [URL]) -> Refusal? {
        guard !urls.isEmpty, targets(for: urls).isEmpty else { return nil }
        let kinds = kinds(of: urls)
        let unknown = zip(urls, kinds).filter { $0.1 == nil }.map(\.0)
        if unknown.count == urls.count { return unsupported(urls) }
        // Files that need an app that isn't installed come first: dropping them on
        // their own wouldn't help.
        var needs: [String: Bool] = [:]
        let needing = zip(urls, kinds).filter { url, kind in
            guard kind != nil else { return false }
            let ext = url.pathExtension.lowercased()
            let isNeeding = needs[ext] ?? (missingApps(for: url) != nil)
            needs[ext] = isNeeding
            return isNeeding
        }.map(\.0)
        if let first = needing.first {
            let title = needing.count == 1 ? "Can't convert \(first.lastPathComponent)"
                : needing.count == urls.count ? "Can't convert these files"
                : "Can't convert \(needing.count) of these files"
            return Refusal(title: title, detail: neededAppsDetail(needing))
        }
        if !unknown.isEmpty {
            let known = kinds.compactMap { $0 }
            let nouns = Set(known.map(noun))
            let others: String = switch (known.count, nouns.count == 1 ? nouns.first : nil) {
            case (1, let plural?): "the \(singular(plural))"
            case (let count, let plural?): "the \(count) \(plural)"
            case (1, nil): "the other file"
            default: "the other files"
            }
            let detail = known.count == 1 ? "Drop \(others) on its own." : "Drop \(others) without \(unknown.count == 1 ? "it" : "them")."
            return Refusal(title: unknown.count == 1 ? "Can't convert \(unknown[0].lastPathComponent)"
                               : "Can't convert \(unknown.count) of these files",
                           detail: detail)
        }
        var nouns: [String] = []
        for kind in kinds.compactMap({ $0 }) where !nouns.contains(noun(kind)) { nouns.append(noun(kind)) }
        guard nouns.count == 2 else {
            return Refusal(title: "Can't convert these together",
                           detail: "They need different formats. Drop each kind separately.")
        }
        return Refusal(title: "Can't convert these together",
                       detail: "\(nouns[0].prefix(1).uppercased() + nouns[0].dropFirst()) and \(nouns[1]) need different formats. Drop them separately.")
    }

    /// Why files can't join the ones already held, or nil when they can.
    static func refusal(adding added: [URL], to held: [URL]) -> Refusal? {
        guard !added.isEmpty, targets(for: held + added).isEmpty else { return nil }
        if let own = refusal(for: added) { return own }
        return Refusal(title: added.count == 1 ? "Can't add \(added[0].lastPathComponent)" : "Can't add these files",
                       detail: "\(added.count == 1 ? "It needs" : "They need") a different format from what's here.")
    }

    /// "Converting slides needs Microsoft PowerPoint or Keynote." Files that need
    /// different apps: "Converting them needs Microsoft PowerPoint or Keynote, and
    /// Microsoft Excel or Numbers."
    private static func neededAppsDetail(_ needing: [URL]) -> String {
        var choices: [[ConvertApp]] = []
        for url in needing {
            if let apps = missingApps(for: url), !choices.contains(apps) { choices.append(apps) }
        }
        let shared = choices.dropFirst().reduce(choices.first ?? []) { result, apps in result.filter(apps.contains) }
        func phrase(_ apps: [ConvertApp]) -> String { apps.map(\.fullName).joined(separator: " or ") }
        guard !shared.isEmpty else {
            return "Converting them needs \(choices.map(phrase).joined(separator: ", and "))."
        }
        let extensions = Set(needing.map { $0.pathExtension.lowercased() })
        let kinds = Set(needing.map(kind(of:)))
        let subject: String = if kinds == [.presentation], extensions.isDisjoint(with: ["key", "odp"]) {
            "slides"
        } else if extensions.count == 1, let ext = extensions.first {
            "\(iWorkExtensions[ext]?.name ?? ext.uppercased()) files"
        } else if kinds == [.spreadsheet] {
            "these spreadsheets"
        } else {
            "them"
        }
        return "Converting \(subject) needs \(phrase(shared))."
    }

    /// Nothing in the drop is a kind of file the notch converts.
    private static func unsupported(_ urls: [URL]) -> Refusal {
        if urls.allSatisfy(isFolder) {
            return Refusal(title: "Folders can't be converted",
                           detail: "Open \(urls.count == 1 ? "it" : "them") and drop the files inside.")
        }
        if urls.allSatisfy({ $0.pathExtension.lowercased() == "app" }) {
            return Refusal(title: "Apps can't be converted",
                           detail: "The notch converts photos, PDFs, documents, slides, spreadsheets, videos and audio.")
        }
        let extensions = Set(urls.map { isFolder($0) ? "/" : $0.pathExtension.lowercased() })
        let title: String
        var detail = "The notch converts photos, PDFs, documents, slides, spreadsheets, videos and audio."
        if extensions.count == 1, let ext = extensions.first, ext != "/", !ext.isEmpty {
            title = "\(ext.uppercased()) files aren't supported yet"
            if let hint = hints[ext] { detail = hint }
        } else {
            title = urls.count == 1 ? "This file isn't supported yet" : "These files aren't supported yet"
        }
        return Refusal(title: title, detail: detail)
    }

    /// What to do instead, for files people often have.
    private static let hints: [String: String] = [
        "pps": "It's a slide show. Open it in PowerPoint or Keynote and save a presentation (.pptx) first.",
        "ppsx": "It's a slide show. Open it in PowerPoint or Keynote and save a presentation (.pptx) first.",
        "pptm": "It has macros. Save a copy without them (.pptx) first.",
        "xlsm": "It has macros. Save a copy without them (.xlsx) first.",
        "zip": "Unzip it and drop the files inside.",
    ]

    /// A folder, not a package such as an app or an RTFD document.
    static func isFolder(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    /// Where a big batch goes, so it doesn't spill across Downloads: "Converted to JPEG".
    static func folderName(for target: ConvertTarget) -> String {
        switch target {
        case .cutout: "Without background"
        case .smallerVideo: "Smaller videos"
        default: "Converted to \(target.label())"
        }
    }

    private static func singular(_ plural: String) -> String {
        switch plural {
        case "audio files": "audio file"
        default: String(plural.dropLast())
        }
    }

    private static func noun(_ kind: ConvertKind) -> String {
        switch kind {
        case .image: "photos"
        case .pdf: "PDFs"
        case .document, .markdown: "documents"
        case .movie: "videos"
        case .audio: "audio files"
        case .presentation: "presentations"
        case .spreadsheet: "spreadsheets"
        }
    }

    private static let imageTypes = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
    private static let audiovisualTypes = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))
}

/// Finder-style names that never replace an existing file: "Photo.jpg", then
/// "Photo 2.jpg", "Photo 3.jpg"…
enum OutputNaming {
    /// `base`, or as much of it as leaves room for what's added (" (no background)", a number, the
    /// extension): macOS takes 255 UTF-16 units, and a name of nearly that many couldn't be saved.
    static func fitting(_ base: String) -> String { shortened(base, to: 220, length) }

    /// As it's saved: "é" and "한" as two characters, or more.
    private static func length(_ name: String) -> Int { name.decomposedStringWithCanonicalMapping.utf16.count }
    private static func bytes(_ name: String) -> Int { name.decomposedStringWithCanonicalMapping.utf8.count }

    /// Whole characters only, as `length` counts them.
    private static func shortened(_ base: String, to longest: Int, _ length: (String) -> Int) -> String {
        guard length(base) > longest else { return base }
        var short = base
        while length(short) > longest { short.removeLast() }
        while short.last == " " || short.last == "." { short.removeLast() }
        return short
    }

    /// The whole name fits, number and extension included: in 255 UTF-16 units, or with
    /// `inBytes` in 255 bytes of UTF-8, which is all that some servers and other disks take.
    static func available(base: String, ext: String, in folder: URL, inBytes: Bool = false,
                          exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let name = base.isEmpty ? "Converted" : base
        for index in 1... {
            let end = (index == 1 ? "" : " \(index)") + (ext.isEmpty ? "" : ".\(ext)")
            let count = inBytes ? bytes : length
            let candidate = folder.appendingPathComponent(shortened(name, to: 255 - count(end), count) + end)
            if !exists(candidate) { return candidate }
        }
        fatalError("unreachable")
    }
}
