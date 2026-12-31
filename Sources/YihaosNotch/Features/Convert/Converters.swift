import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

enum ConvertError: Error, CustomStringConvertible, Equatable {
    case unreadable(String)
    /// Text that isn't UTF-8, and it can't be told what it is instead.
    case unclearText(String)
    case locked(String)
    case noText(String)
    /// A photo in which nothing stands out from the background.
    case noSubject(String)
    case notSmaller(String)
    case failed(String)
    /// A PDF with no pages to add to another.
    case noPages(String)
    /// A PDF or scanned TIFF with a page that can't be read, so it can't be merged or converted whole.
    case badPage(String, number: Int)
    /// A PDF that lists more pages than are in it. Which one is missing isn't known:
    /// macOS moves the rest up, so it's always the last that comes up short.
    case missingPage(String)
    /// Kept by another app (dragged out of WeChat, Mail…): macOS asks once before
    /// letting this app read other apps' files, and refuses the read that asked.
    case otherApp(String)
    case unsupportedVideo(String, codec: String)
    case unsupportedAudio(String, codec: String)
    case tooLarge(String)
    /// Not enough free space for what's made of it, or to copy it from a removable or
    /// network disk first.
    case noSpace(String)
    case noSound(String)
    /// A video file that's only sound.
    case noPicture(String)
    /// More than 65,535 pixels one way.
    case tooLongForJPEG(String)
    /// An MKV whose tracks are encrypted.
    case encrypted(String)
    /// An MKV whose tracks are compressed inside the file (zlib and the like), which
    /// only header stripping isn't.
    case packed(String)
    /// A workbook whose visible sheets are all empty.
    case noCells(String)
    /// `app` is its full name: "Microsoft Excel", "Numbers".
    case appFailed(String, app: String)
    /// macOS was told not to let this app control `app`.
    case notAllowed(String, app: String)
    /// Another file was put in its place while it waited its turn.
    case replaced(String)
    /// The pages chosen were an earlier version's.
    case changed(String)
    /// Moved, renamed or deleted before what was made from it could be saved.
    case gone(String)
    /// On a disk that was pulled out or doesn't answer.
    case unreachable(String)

    var description: String {
        switch self {
        case .unreadable(let name): "Couldn't read \(name)."
        case .unclearText(let name): "Couldn't tell how the text in \(name) is stored. Save it as UTF-8 and try again."
        case .locked(let name): "\(name) is password-protected."
        case .noText(let name): "No text was found in \(name)."
        case .noSubject(let name): "Nothing in \(name) stands out enough to cut out."
        case .notSmaller(let name): "\(name) is already about as small as it gets."
        case .failed(let name): "Couldn't convert \(name)."
        case .noPages(let name): "\(name) has no pages, so nothing was made."
        case .badPage(let name, let number): "Page \(number) of \(name) can't be read, so nothing was made."
        case .missingPage(let name): "A page of \(name) is missing or damaged, so nothing was made."
        case .tooLarge(let name): "\(name) is too large to convert here."
        case .noSpace(let name): "There isn't enough free space on this Mac to convert \(name)."
        case .noSound(let name): "\(name) has no sound to save."
        case .noPicture(let name): "\(name) has only sound, no picture to make smaller."
        case .tooLongForJPEG(let name): "\(name) is too long for a JPEG, which can be 65,535 pixels at most. PNG and HEIC can be longer."
        case .encrypted(let name): "\(name) is encrypted, so it can't be converted."
        case .noCells(let name): "\(name) has no cells to save."
        case .packed(let name):
            "\(name) keeps its tracks compressed inside the file, which this app can't undo."
        case .appFailed(let name, let app): "\(app) couldn't convert \(name)."
        case .notAllowed(_, let app):
            "Allow Yihao's Notch to control \(app) in System Settings › Privacy & Security › Automation."
        case .replaced(let name): "\(name) was replaced by another file meanwhile, so it wasn't converted."
        case .changed(let name): "\(name) changed after its pages were counted, so nothing was made. Pick them again."
        case .gone(let name): "\(name) has moved or gone, so it wasn't converted."
        case .unreachable(let name): "\(name) can't be reached right now, so it wasn't converted."
        case .unsupportedVideo(let name, let codec):
            "\(name) has \(codec) video, which macOS can't convert. H.264 and HEVC videos work."
        case .unsupportedAudio(let name, let codec):
            "\(name) has \(codec) sound, which macOS can't convert."
        case .otherApp(let name):
            "macOS asked whether this app may open \(name) from another app. If you allowed it, choose the format again."
        }
    }
}

/// The conversions themselves, with macOS's own frameworks, and Office or iWork apps
/// for what macOS can't do (see `ConvertApp`). Each writes into a private temporary
/// folder; the service moves the result to where it's saved.
enum Converters {
    struct Options: Sendable {
        var stripLocation = true
        var useWord = true
        /// For `somePages`: which.
        var pages: PageSelection?
        /// The file they were chosen in.
        var pagesFrom: FileRevision?
    }

    typealias Progress = @Sendable (Double) -> Void

    /// Converts `input`, writing `<base>.<ext>` (or a folder of pages) into `folder`.
    /// Returns what it made and, when it's worth saying, a note.
    static func convert(_ input: URL, to target: ConvertTarget, options: Options, into folder: URL,
                        progress: @escaping Progress) async throws -> (url: URL, note: ConvertNote?) {
        let name = input.lastPathComponent
        let base = OutputNaming.fitting(input.deletingPathExtension().lastPathComponent)
        let out = folder.appendingPathComponent(base).appendingPathExtension(target.fileExtension)
        let kind = ConvertCatalog.kind(of: input)
        // The app would ask for the password in a window of its own.
        if [.presentation, .spreadsheet, .document].contains(kind), ConvertApp.isPasswordProtected(input) {
            throw ConvertError.locked(name)
        }
        switch (kind, target) {
        case (.image, .jpeg), (.image, .png), (.image, .heic):
            return try await photo(input, to: target, stripLocation: options.stripLocation, folder: folder, base: base,
                                   progress: progress)
        case (.image, .pdf), (.pdf, .pdf):
            return (out, try await combinedPDF([input], out: out, stripLocation: options.stripLocation))
        case (.image, .text):
            return (out, try await TextReading.photo(input, out: out, progress: progress))
        case (.image, .cutout):
            let cut = folder.appendingPathComponent("\(base) (no background).png")
            try await Cutout.make(input, out: cut)
            return (cut, nil)
        case (.pdf, .png), (.pdf, .jpeg):
            return (try await pdfPages(input, to: target, folder: folder, base: base, progress: progress), nil)
        case (.pdf, .text):
            return (out, try await TextReading.pdf(input, out: out, progress: progress))
        case (.pdf, .smallerPDF):
            let smaller = folder.appendingPathComponent("\(base) (smaller).pdf")
            try await smallerPDF(input, out: smaller)
            return (smaller, nil)
        case (.pdf, .somePages):
            guard let pages = options.pages else { throw ConvertError.failed(name) }
            let some = folder.appendingPathComponent("\(base) (\(pages.fileSuffix)).pdf")
            return (some, try await somePages(pages.pages, of: input, as: options.pagesFrom, out: some))
        case (.movie, _) where input.pathExtension.lowercased() == "mkv":
            // Copying from a removable or network disk is the first quarter of the bar.
            let source = try Staging.stage(input, in: folder) { progress($0 / 4) }
            let staged = source != input
            defer { if staged { try? FileManager.default.removeItem(at: source) } }
            guard target == .smallerVideo else {
                let note = try await MatroskaConverter.convert(source, to: target, out: out, name: name) {
                    progress(staged ? 0.25 + $0 * 0.75 : $0)
                }
                return (out, note)
            }
            // macOS can't read MKV, so it's copied into an MP4 first (quick), then made
            // smaller from that.
            let copy = folder.appendingPathComponent(".\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: copy) }
            let note = try await MatroskaConverter.convert(source, to: .mp4, out: copy, name: name) {
                progress(staged ? 0.25 + $0 / 20 : $0 / 20)
            }
            let smaller = folder.appendingPathComponent("\(base) (smaller).mp4")
            // (The copy never has its subtitles, which `note` says already.)
            try await SmallerVideo.make(copy, out: smaller, name: name, stripLocation: options.stripLocation) {
                progress(staged ? 0.3 + $0 * 0.7 : 0.05 + $0 * 0.95)
            }
            return (smaller, note)
        case (.movie, .smallerVideo):
            let smaller = folder.appendingPathComponent("\(base) (smaller).mp4")
            let note = try await SmallerVideo.make(input, out: smaller, name: name, stripLocation: options.stripLocation,
                                                   progress: progress)
            return (smaller, note)
        case (.movie, _):
            try await export(input, to: target, out: out, stripLocation: options.stripLocation, progress: progress)
        case (.audio, .m4a), (.audio, .wav):
            let joined = try JoinedMP3.look(at: input)
            let whole = try joined?.note.map { try JoinedMP3.copy(of: input, without: $0, in: folder) }
            defer { if let whole { try? FileManager.default.removeItem(at: whole) } }
            try await renaming(whole == nil ? nil : name) {
                if target == .wav {
                    try await wav(whole ?? input, out: out, lasting: joined?.seconds, progress: progress)
                } else {
                    try await export(whole ?? input, to: target, out: out, stripLocation: options.stripLocation, progress: progress)
                }
            }
            if let joined {
                return (out, joined.missing(from: try await AVURLAsset(url: out).load(.duration).seconds))
            }
        case (.document, _) where ConvertCatalog.iWorkExtensions[input.pathExtension.lowercased()] == .pages:
            try await IWorkAutomation.convert(input, with: .pages, to: target == .pdf ? .pdf : target == .word ? .word : .text,
                                              out: out)
        case (.document, _), (.markdown, _):
            let note = try await Documents.convert(input, to: target, useWord: options.useWord, out: out)
            return (out, note.map { .init(kind: .withoutApp, text: $0) })
        case (.presentation, .pdf), (.presentation, .powerPoint):
            try await slides(input, to: target, out: out)
        case (.presentation, .png), (.presentation, .jpeg):
            // The app makes a PDF; the slides are drawn from it like PDF pages.
            let slides = folder.appendingPathComponent(".\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: slides) }
            try await self.slides(input, to: .pdf, out: slides)
            return (try await renamingErrors(name) {
                try await pdfPages(slides, to: target, folder: folder, base: base, progress: progress)
            }, nil)
        case (.spreadsheet, .pdf), (.spreadsheet, .excel):
            let csv = try csv(input)
            try await spreadsheet(input, csv: csv, to: target, out: out)
            if let csv, CSV.hasNumbersThatChange(csv.text) {
                return (out, .init(kind: .unchecked, text: "Numbers that begin with 0 or have over 15 digits may have changed: spreadsheets shorten them."))
            }
        case (.spreadsheet, .csv):
            if XLSX.canRead(input) {
                return try await XLSX.csv(input, name: name, folder: folder, base: base)
            }
            if ConvertCatalog.iWorkExtensions[input.pathExtension.lowercased()] == .numbers {
                return (try await IWorkAutomation.csv(input, folder: folder, base: base), nil)
            }
            // Older and OpenDocument spreadsheets, and CSV: Excel or Numbers saves an
            // .xlsx to read, which keeps the values as they are (Numbers' own CSV has
            // them as it shows them, which for some imported files is rounded).
            let book = folder.appendingPathComponent(".\(UUID().uuidString).xlsx")
            defer { try? FileManager.default.removeItem(at: book) }
            try await spreadsheet(input, csv: csv(input), to: .excel, out: book)
            return try await XLSX.csv(book, name: name, folder: folder, base: base)
        default:
            throw ConvertError.failed(name)
        }
        return (out, nil)
    }

    /// Slides to PDF or PowerPoint with PowerPoint, or Keynote without it.
    private static func slides(_ input: URL, to target: ConvertTarget, out: URL) async throws {
        switch ConvertCatalog.app(for: input, to: target, useWord: false) {
        case .powerPoint: try await PowerPointAutomation.convert(input, to: target, out: out)
        case .keynote: try await IWorkAutomation.convert(input, with: .keynote, to: target == .pdf ? .pdf : .powerPoint, out: out)
        default: throw ConvertError.failed(input.lastPathComponent)
        }
    }

    /// Spreadsheets to PDF or Excel with Excel, or Numbers without it.
    private static func spreadsheet(_ input: URL, csv: CSV.File?, to target: ConvertTarget, out: URL) async throws {
        switch ConvertCatalog.app(for: input, to: target, useWord: false) {
        case .excel: try await ExcelAutomation.convert(input, csv: csv?.forExcel, to: target, out: out)
        case .numbers: try await IWorkAutomation.convert(input, csv: csv?.forNumbers, with: .numbers, to: target == .pdf ? .pdf : .excel, out: out)
        default: throw ConvertError.failed(input.lastPathComponent)
        }
    }

    /// What a CSV says, read once for the app that converts it and for what's said about it.
    private static func csv(_ input: URL) throws -> CSV.File? {
        guard input.pathExtension.lowercased() == "csv" else { return nil }
        do { return try CSV.File(input) } catch { throw ConvertError.unreadable(input.lastPathComponent) }
    }

    /// Errors about an intermediate file name the file that was dropped instead.
    static func renamingErrors<T>(_ name: String, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch is ConvertError {
            throw ConvertError.failed(name)
        }
    }

    /// `renamingErrors`, where a copy with another name was read.
    private static func renaming(_ name: String?, _ work: () async throws -> Void) async throws {
        if let name { try await renamingErrors(name, work) } else { try await work() }
    }

    // MARK: Images

    /// A photo as a file. A TIFF of several pages (a scan) becomes a folder of numbered
    /// pictures, as a PDF does: every page, or none.
    @concurrent
    static func photo(_ input: URL, to target: ConvertTarget, stripLocation: Bool, folder: URL, base: String,
                      progress: @escaping Progress) async throws -> (url: URL, note: ConvertNote?) {
        let name = input.lastPathComponent
        guard let file = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(file) > 0
        else { throw ConvertError.unreadable(name) }
        let (source, indices, isTIFF, checked) = try pictures(in: file, of: input, named: name)
        let whole = CutShort.check(input)
        guard whole != .unusable else { throw ConvertError.unreadable(name) }
        let single = indices.count == 1
        let ext = target.fileExtension
        let made = folder.appendingPathComponent(single ? "\(base).\(ext)" : folderName(base, of: "pages"))
        if !single { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        for (done, index) in indices.enumerated() {
            try Task.checkCancellation()
            // Tens of megabytes each until they're compressed: let go of one before the next.
            try autoreleasepool {
                guard let image = orientedImage(source, at: index) else {
                    throw isTIFF ? ConvertError.badPage(name, number: index + 1) : .unreadable(name)
                }
                if whole == .cut, CutShort.isBlank(image) { throw ConvertError.unreadable(name) }
                try write(image, at: index, of: source, to: target, stripLocation: stripLocation, named: name,
                          out: single ? made : made.appendingPathComponent("\(base) \(done + 1).\(ext)"))
            }
            progress(Double(done + 1) / Double(indices.count))
        }
        if whole == .cut { return (made, .init(kind: .incomplete, text: cutShortText("It"))) }
        if checked { return (made, animationNote(source)) }
        return (made, .init(kind: .unchecked, text: single ? "It couldn't be checked for damage, so have a look at it."
                            : "Its pages couldn't be checked for damage, so make sure nothing's missing."))
    }

    /// Only one frame of an animation is kept. Other files with several pictures (an icon's
    /// sizes, a phone's extra ones) have a main one, which is what was asked for.
    private static func animationNote(_ source: CGImageSource) -> ConvertNote? {
        animationFrames(source).map { .init(kind: .leftOut, text: animatedText("It's", frames: $0)) }
    }

    private static func cutShortText(_ what: String) -> String {
        "\(what) isn't all there (an unfinished download or copy?), so part of the picture is missing."
    }

    private static func animatedText(_ whatIs: String, frames: Int) -> String {
        "\(whatIs) animated: only the first of its \(frames) frames was kept."
    }

    /// How many frames an animation has; nil for anything else.
    private static func animationFrames(_ source: CGImageSource) -> Int? {
        let frames = CGImageSourceGetCount(source)
        guard frames > 1, let type = CGImageSourceGetType(source) as String?,
              [UTType.gif, .png, .webP].map(\.identifier).contains(type) else { return nil }
        return frames
    }

    /// `image` as a file, with what `source` says about it: when it was taken, by whom, and
    /// with what camera.
    private static func write(_ image: CGImage, at index: Int, of source: CGImageSource, to target: ConvertTarget,
                              stripLocation: Bool, named name: String, out: URL) throws {
        var image = image
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]) ?? [:]
        // The pixels are already turned upright.
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if stripLocation { removeLocation(from: &properties) }
        guard target != .jpeg || max(image.width, image.height) <= 65_535 else { throw ConvertError.tooLongForJPEG(name) }
        properties[kCGImageDestinationLossyCompressionQuality] = 0.9
        // JPEG has no transparency; without this, transparent areas turn black.
        if target == .jpeg, hasAlpha(image), let flat = flattened(image) { image = flat }

        let type: UTType = switch target {
        case .png: .png
        case .heic: .heic
        default: .jpeg
        }
        // Written from memory: on a full disk ImageIO leaves an empty HEIC and says it's done.
        let heic = target == .heic ? NSMutableData() : nil
        guard let destination = heic.map({ CGImageDestinationCreateWithData($0, type.identifier as CFString, 1, nil) })
                ?? CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil)
        else { throw ConvertError.failed(name) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed(name) }
        do { try heic?.write(to: out) } catch {
            throw WholeFile.failure(in: out.deletingLastPathComponent(), named: name)
        }
    }

    /// Where a photo was taken: its coordinates, and the address that Lightroom and other
    /// programs write in words. ImageIO gives the same names to what's in IPTC and in XMP.
    /// The caption, the author and the author's own address stay.
    private static func removeLocation(from properties: inout [CFString: Any]) {
        properties.removeValue(forKey: kCGImagePropertyGPSDictionary)
        guard var words = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] else { return }
        for key in [
            kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState,
            kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCCountryPrimaryLocationCode,
            kCGImagePropertyIPTCContentLocationName, kCGImagePropertyIPTCContentLocationCode,
            kCGImagePropertyIPTCExtLocationCreated, kCGImagePropertyIPTCExtLocationShown,
        ] { words.removeValue(forKey: key) }
        properties[kCGImagePropertyIPTCDictionary] = words
    }

    /// The primary image at full size, turned the way the camera says it was held.
    static func orientedImage(_ source: CGImageSource, at index: Int? = nil) -> CGImage? {
        let index = index ?? CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        guard orientation != 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return CGImageSourceCreateImageAtIndex(source, index, nil) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let turned = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        // An upright iPhone photo comes back as one that may be transparent, which it isn't.
        guard hasAlpha(turned), let stored = CGImageSourceCreateImageAtIndex(source, index, nil), !hasAlpha(stored)
        else { return turned }
        return opaque(turned) ?? turned
    }

    /// The same pixels, said to have no transparency.
    private static func opaque(_ image: CGImage) -> CGImage? {
        let info: CGImageAlphaInfo = switch image.alphaInfo {
        case .premultipliedLast, .last: .noneSkipLast
        case .premultipliedFirst, .first: .noneSkipFirst
        default: image.alphaInfo
        }
        guard info != image.alphaInfo, let space = image.colorSpace, let pixels = image.dataProvider else { return nil }
        let rest = image.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                       bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: rest | info.rawValue), provider: pixels,
                       decode: nil, shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// On white, for formats without transparency.
    private static func flattened(_ image: CGImage) -> CGImage? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
        // Vivid colours keep a space that has them. HDR ones don't fit in 8 bits.
        let wide = image.colorSpace.flatMap { space in
            space.model == .rgb && space.supportsOutput && space.isWideGamutRGB
                && !CGColorSpaceUsesITUR_2100TF(space) && !CGColorSpaceUsesExtendedRange(space) ? space : nil
        }
        // Otherwise sRGB: a grey or indexed image's own space can't take this layout, and
        // transparency would turn black.
        guard let context = wide.flatMap(context) ?? context(CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(.white)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    // MARK: PDF

    /// Photos and PDFs, in order, as the pages of one PDF. Each photo gets a page of
    /// its own shape, A4-sized along its longer side; a TIFF of several pages (a scan)
    /// gets them all. Every page of every file, or none: anything that can't be included
    /// fails the whole PDF rather than going missing from it. Returns anything about it
    /// worth saying. `pictureAdded` is for tests.
    ///
    /// With photos alone, each page is in the file before the next photo is read. PDFKit,
    /// which PDFs' own pages need, keeps them all in memory until it writes them at the end.
    @concurrent @discardableResult
    static func combinedPDF(_ inputs: [URL], out: URL, stripLocation: Bool,
                            pictureAdded: @Sendable () -> Void = {}) async throws -> ConvertNote? {
        let photosAlone = inputs.allSatisfy { ConvertCatalog.kind(of: $0) != .pdf }
        let document = PDFDocument(), file = photosAlone ? PDFFile(out) : nil
        var isWritten = false
        defer { if file != nil, !isWritten { try? FileManager.default.removeItem(at: out) } }
        var unchecked: [String] = [], animated: [(name: String, frames: Int)] = [], cut: [String] = []
        var drewForms = false
        var expected = 0
        let names = HeldNames(inputs)
        // The next photo is made ready beside the one that's waited for: two at once take little
        // more than half the time.
        var ahead: Task<Picture?, Never>?
        defer { ahead?.cancel() }
        for (number, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let name = names.name(of: input), readied = ahead
            ahead = photosAlone && number + 1 < inputs.count && isModest(input) && isModest(inputs[number + 1])
                ? ready(inputs[number + 1]) : nil
            let ready = await readied?.value
            try Task.checkCancellation()
            if ConvertCatalog.kind(of: input) == .pdf {
                guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
                guard !pdf.isLocked else { throw ConvertError.locked(name) }
                try eachPage(of: pdf, named: name) { page, isDrawn in
                    if isDrawn { drewForms = true }
                    document.insert(page, at: document.pageCount)
                }
                expected += pdf.pageCount
                continue
            }
            guard let photo = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(photo) > 0
            else { throw ConvertError.unreadable(name) }
            let (source, indices, isTIFF, checked) = try pictures(in: photo, of: input, named: name)
            let whole = CutShort.check(input), isCut = whole == .cut
            guard whole != .unusable else { throw ConvertError.unreadable(name) }
            if isCut { cut.append(name) }
            if !checked { unchecked.append(name) }
            if let frames = animationFrames(source) { animated.append((name, frames)) }
            for index in indices {
                try Task.checkCancellation()
                // A scanned page is tens of megabytes until it's compressed: let go of each
                // before the next.
                try autoreleasepool {
                    if isCut, let image = orientedImage(source, at: index), CutShort.isBlank(image) {
                        throw ConvertError.unreadable(name)
                    }
                    if let file, let picture = ready ?? picture(source, at: index) { return add(picture, to: file) }
                    guard let image = orientedImage(source, at: index) else {
                        throw isTIFF ? ConvertError.badPage(name, number: index + 1) : .unreadable(name)
                    }
                    let scale = 842 / CGFloat(max(image.width, image.height))
                    let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                    guard let file else {
                        guard let page = page(of: image, size: size) else { throw ConvertError.failed(name) }
                        return document.insert(page, at: document.pageCount)
                    }
                    guard let picture = jpeg(of: image) ?? drawing(of: image).flatMap(PDFFile.Picture.init(clear:))
                    else { throw ConvertError.failed(name) }
                    file.add(picture, size: size, placed: CGAffineTransform(scaleX: size.width, y: size.height))
                }
                expected += 1
                if file?.problem == ENOSPC { throw ConvertError.noSpace(name) }
                pictureAdded()
            }
        }
        try Task.checkCancellation()
        // Counted again in what was written, not only in what was asked for.
        let first = inputs.first?.lastPathComponent ?? "the files"
        let isComplete = file?.close()
        if file?.problem == ENOSPC { throw ConvertError.noSpace(names.name(of: inputs[inputs.count - 1])) }
        guard expected > 0, isComplete ?? (document.pageCount == expected && document.write(to: out))
        else { throw ConvertError.failed(first) }
        try WholeFile.checkPDF(out, named: first)
        guard PDFDocument(url: out)?.pageCount == expected else { throw ConvertError.failed(first) }
        isWritten = true
        // One of several is named, or it wouldn't say which.
        let still = switch animated.count {
        case 0: String?.none
        case 1: animatedText(inputs.count == 1 ? "It's" : "\(animated[0].name) is", frames: animated[0].frames)
        default: "\(animated.map(\.name).joined(separator: ", ")) are animated: only the first frame of each was kept."
        }
        let form = drewForms ? "Its pages with boxes to tick can't be filled in any more, so that every answer stays as it was." : nil
        let missing = cut.isEmpty ? nil : cutShortText(inputs.count == 1 ? "It" : cut.joined(separator: ", "))
        let look = unchecked.isEmpty ? nil
            : "Look through the pages of \(unchecked.joined(separator: ", ")): they couldn't be checked for damage."
        let said = [missing, look, still, form].compactMap(\.self)
        guard !said.isEmpty else { return nil }
        return .init(kind: missing != nil ? .incomplete : look != nil ? .unchecked : .leftOut, text: said.joined(separator: " "))
    }

    /// Which of a file's pictures count, and where to get them: every page of a TIFF (a scan)
    /// but the previews of others, and only the main one of anything else. Throws for a TIFF
    /// with a page that isn't all in the file, which ImageIO leaves out or gives as black;
    /// not `checked` when that can't be told.
    static func pictures(in source: CGImageSource, of input: URL, named name: String) throws
        -> (source: CGImageSource, indices: [Int], isTIFF: Bool, checked: Bool) {
        let found = try unweighed(in: source, of: input, named: name)
        for index in found.indices { try checkSize(of: found.source, at: index, named: name) }
        return found
    }

    /// The most pixels a picture may have, 25 times a good phone's: as much memory as 2 GB. A file of
    /// half a megabyte can say it has billions.
    static let mostPixels = 500_000_000

    static func checkSize(of source: CGImageSource, at index: Int, named name: String, most: Int = mostPixels) throws {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, let height = properties?[kCGImagePropertyPixelHeight] as? Int
        else { return }
        if Double(width) * Double(height) > Double(most) { throw ConvertError.tooLarge(name) }
    }

    private static func unweighed(in source: CGImageSource, of input: URL, named name: String) throws
        -> (source: CGImageSource, indices: [Int], isTIFF: Bool, checked: Bool) {
        guard (CGImageSourceGetType(source) as String?) == UTType.tiff.identifier else {
            return (source, [CGImageSourceGetPrimaryImageIndex(source)], false, true)
        }
        var source = source
        guard let data = try? Data(contentsOf: input, options: .mappedIfSafe), let scan = try TIFFPages.read(data) else {
            return (source, Array(0..<CGImageSourceGetCount(source)), true, false)
        }
        let pages = scan.states.count, count = CGImageSourceGetCount(source)
        // The same pages ImageIO sees? If not, it's no better than not knowing.
        var agrees = count == pages
        if !agrees, !scan.marks.isEmpty {
            if count == pages - scan.marks.count, scan.marks.keys.allSatisfy({ $0 >= count && scan.previews.contains($0) }) {
                // It left out the previews at the end, as wanted.
                agrees = true
            } else if let all = CGImageSourceCreateWithData(TIFFPages.unmarked(data, scan) as CFData, nil),
                      CGImageSourceGetCount(all) == pages {
                // It doesn't count those marked, but still gives them, in place of as many
                // full pages at the end.
                (source, agrees) = (all, true)
            }
        }
        let previews = agrees ? scan.previews : []
        let indices = (0..<CGImageSourceGetCount(source)).filter { !previews.contains($0) }
        switch scan.verdict(leavingOut: previews) {
        case .damaged(let page): throw ConvertError.badPage(name, number: page)
        case .intact: return (source, indices, true, agrees)
        case .unknown: return (source, indices, true, false)
        }
    }

    /// Adds a photo to a PDF that's being written, turned by the page rather than in its pixels.
    private static func add(_ picture: Picture, to file: PDFFile) {
        let image = picture.image, turn = picture.turn
        let scale = 842 / CGFloat(max(image.width, image.height))
        let box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let page = turn < 5 ? box.size : CGSize(width: box.height, height: box.width)
        // From how it's stored to how it was held: see EXIF's Orientation.
        let upright: CGAffineTransform = switch turn {
        case 2: .init(a: -1, b: 0, c: 0, d: 1, tx: page.width, ty: 0)
        case 3: .init(a: -1, b: 0, c: 0, d: -1, tx: page.width, ty: page.height)
        case 4: .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height)
        case 5: .init(a: 0, b: -1, c: -1, d: 0, tx: page.width, ty: page.height)
        case 6: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: page.height)
        case 7: .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: .init(a: 0, b: 1, c: -1, d: 0, tx: page.width, ty: 0)
        default: .identity
        }
        file.add(image, size: page, placed: CGAffineTransform(scaleX: box.width, y: box.height).concatenating(upright))
    }

    /// A photo's pixels as a new JPEG, as they're stored, and how they were held.
    private struct Picture: Sendable {
        let image: PDFFile.Picture
        let turn: Int
    }

    /// Nil if it's transparent, which a JPEG can't be, or can't be read.
    private static func picture(_ source: CGImageSource, at index: Int) -> Picture? {
        guard let stored = CGImageSourceCreateImageAtIndex(source, index, nil),
              !hasAlpha(stored), let image = jpeg(of: stored) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        return Picture(image: image, turn: properties[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// Makes a photo ready out of the way; nil if it has to be done, or refused, in its turn.
    private static func ready(_ photo: URL) -> Task<Picture?, Never> {
        Task.detached(priority: Task.currentPriority) {
            autoreleasepool {
                guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(photo as CFURL, nil) else { return nil }
                return picture(source, at: CGImageSourceGetPrimaryImageIndex(source))
            }
        }
    }

    /// Whether two like it can be in memory at once: a photo of 25 megapixels, as most phones
    /// take, is about 200 MB while it's made ready. A TIFF can have many pages, and is looked
    /// through for damage first.
    private static func isModest(_ photo: URL) -> Bool {
        guard ConvertCatalog.kind(of: photo) == .image, let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
              CGImageSourceGetType(source) as String? != UTType.tiff.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return false }
        return Double(width) * Double(height) <= 25_000_000
    }

    /// Nothing but the pixels, drawn afresh in one of macOS's own colour profiles. A photo's
    /// own profile has words in it too, which a new JPEG or PDF would take along, and so could
    /// anything else that isn't the picture. Vivid colours, and those of print, go in the wider
    /// profile.
    static func pixels(of image: CGImage) -> CGImage? { drawing(of: image)?.makeImage() }

    /// The same, before it's a picture again.
    private static func drawing(of image: CGImage) -> CGContext? {
        let space = image.colorSpace, isClear = hasAlpha(image)
        let isGrey = space?.model == .monochrome && !isClear
        let isPlainRGB = space.map { $0.model == .rgb && !$0.isWideGamutRGB || $0.model == .monochrome } ?? true
        let name = isGrey ? CGColorSpace.genericGrayGamma2_2 : isPlainRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3
        let layout: CGImageAlphaInfo = isGrey ? .none : isClear ? .premultipliedLast : .noneSkipLast
        guard let known = CGColorSpace(name: name),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: known, bitmapInfo: layout.rawValue) else { return nil }
        // One pixel for each: nothing to work out in between.
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
    }

    /// `image` as a JPEG; nil if it has transparency, which a JPEG can't.
    private static func jpeg(of image: CGImage) -> PDFFile.Picture? {
        let jpeg = NSMutableData()
        guard !hasAlpha(image), let image = pixels(of: image),
              let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return PDFFile.Picture(jpeg: jpeg as Data, of: image)
    }

    /// The same, to be drawn.
    private static func compressed(_ image: CGImage) -> CGImage? {
        guard let jpeg = jpeg(of: image)?.bytes, let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A page holding `image`, compressed there and then. (Not one of PDFKit's own: it keeps the
    /// whole bitmap until the document is written, which for a long scan is gigabytes. One that's
    /// partly clear it also puts in small, with a margin, and paler than it is.)
    private static func page(of image: CGImage, size: CGSize) -> PDFPage? {
        var box = CGRect(origin: .zero, size: size)
        let pdf = NSMutableData()
        guard let drawn = compressed(image) ?? pixels(of: image), let consumer = CGDataConsumer(data: pdf),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.draw(drawn, in: box)
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: pdf as Data)?.page(at: 0)
    }

    /// Hands over a copy of each of a PDF's pages in turn, or a drawing of it where that's needed
    /// (see `drawingForm`); throws if it has none, if any
    /// can't be had, or when it's stopped.
    static func eachPage(of pdf: PDFDocument, named name: String, _ take: (_ page: PDFPage, _ isDrawn: Bool) -> Void) throws {
        guard pdf.pageCount > 0 else { throw ConvertError.noPages(name) }
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            let original = try page(index, of: pdf, named: name)
            // Not of the copy, which can show another "pick one" answer than the page does.
            if let drawn = try drawingForm(of: original, named: name) { take(drawn, true); continue }
            guard let page = original.copy() as? PDFPage else { throw ConvertError.badPage(name, number: index + 1) }
            take(page, false)
        }
    }

    /// The page at `index`; throws if it can't be had.
    static func page(_ index: Int, of pdf: PDFDocument, named name: String) throws -> PDFPage {
        // For a page that's listed but not in the file, PDFKit gives a blank one.
        if let file = pdf.documentRef, file.page(at: index + 1) == nil { throw ConvertError.missingPage(name) }
        guard let page = pdf.page(at: index) else { throw ConvertError.badPage(name, number: index + 1) }
        return page
    }

    /// How many pages a PDF has. Throws if one is missing: macOS moves the rest up, so any
    /// number typed could then mean another page.
    @concurrent
    static func pageCount(of input: URL) async throws -> Int { try openWhole(input).pageCount }

    /// The same, and which version of the file that is.
    @concurrent
    static func countPages(of input: URL, with count: PagePicker.Counter) async throws -> (count: Int, revision: FileRevision) {
        let folder: URL
        do { folder = try WorkFolder.convert.make() } catch { throw ConvertError.unreadable(input.lastPathComponent) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try await FileSnapshot.take(input, in: folder)
        return (try await count(copy.url), copy.revision)
    }

    /// A PDF whose pages are all there.
    private static func openWhole(_ input: URL) throws -> PDFDocument {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        guard pdf.pageCount > 0 else { throw ConvertError.noPages(name) }
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            _ = try page(index, of: pdf, named: name)
        }
        return pdf
    }

    /// The pages of `input` as it was when they were chosen (`was`), or none.
    static func somePages(_ pages: [Int], of input: URL, as was: FileRevision?, out: URL,
                          copying: (URL, URL) async throws -> FileSnapshot = { try await FileSnapshot.take($0, in: $1) })
        async throws -> ConvertNote? {
        // From a copy, so that every page is of that version: the file can be edited, and even
        // put back, while they're being taken out.
        let copy = try await copying(input, out.deletingLastPathComponent())
        defer { copy.remove() }
        if let was, copy.revision.digest != was.digest { throw ConvertError.changed(input.lastPathComponent) }
        let note = try await somePages(pages, of: copy.url, out: out)
        // Nor is a file made that's already out of date.
        if let was, !(await was.isCurrent(input)) { throw ConvertError.changed(input.lastPathComponent) }
        return note
    }

    /// A new PDF with `pages` (counted from 1) in that order. Nothing of the others goes
    /// with them: a link to a page that's left out goes too, and so do the bookmarks.
    @concurrent @discardableResult
    static func somePages(_ pages: [Int], of input: URL, out: URL) async throws -> ConvertNote? {
        let name = input.lastPathComponent
        let pdf = try openWhole(input)
        let made = PDFDocument()
        var drewForms = false
        for number in pages {
            try Task.checkCancellation()
            // Fewer pages than when they were chosen.
            guard (1...pdf.pageCount).contains(number) else { throw ConvertError.failed(name) }
            let original = try page(number - 1, of: pdf, named: name)
            // PDFKit's copy of a "pick one" can show another answer than the page does.
            if let drawn = try drawingForm(of: original, named: name) {
                made.insert(drawn, at: made.pageCount)
                drewForms = true
                continue
            }
            guard let page = original.copy() as? PDFPage else {
                throw ConvertError.badPage(name, number: number)
            }
            // Links within the file: PDFKit doesn't point them at the copies.
            for link in page.annotations where link.type == "Link" && link.url == nil { page.removeAnnotation(link) }
            made.insert(page, at: made.pageCount)
        }
        guard !pages.isEmpty, made.write(to: out) else { throw ConvertError.failed(name) }
        try WholeFile.checkPDF(out, named: name)
        guard PDFDocument(url: out)?.pageCount == pages.count else { throw ConvertError.failed(name) }
        return drewForms ? .init(kind: .leftOut, text: "Its pages with boxes to tick can't be filled in any more, so that every answer stays as it was.") : nil
    }

    /// One image per page at 144 dpi (twice screen size): a single page as a file, more
    /// as a folder of numbered images.
    @concurrent
    static func pdfPages(_ input: URL, to target: ConvertTarget, folder: URL, base: String,
                         progress: @escaping Progress) async throws -> URL {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input), pdf.pageCount > 0 else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        let ext = target.fileExtension
        let type: UTType = target == .png ? .png : .jpeg
        let single = pdf.pageCount == 1
        let pagesFolder = folder.appendingPathComponent(folderName(base, of: "pages"))
        if !single { try FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true) }

        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            // A page is several megabytes as a picture: let go of each before the next.
            try autoreleasepool {
                let page = try page(index, of: pdf, named: name)
                let image: CGImage
                switch render(page, scale: 2) {
                case .image(let made): image = made
                case .tooLarge: throw ConvertError.tooLarge(name)
                case .failed: throw ConvertError.failed(name)
                }
                let url = single
                    ? folder.appendingPathComponent("\(base).\(ext)")
                    : pagesFolder.appendingPathComponent("\(base) \(index + 1).\(ext)")
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
                else { throw ConvertError.failed(name) }
                CGImageDestinationAddImage(destination, image,
                                           [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed(name) }
            }
            progress(Double(index + 1) / Double(pdf.pageCount))
        }
        return single ? folder.appendingPathComponent("\(base).\(ext)") : pagesFolder
    }

    /// The most one page's bitmap may take: 400 MB.
    static let pageBitmapBudget = 400_000_000

    enum PageImage {
        case image(CGImage)
        case tooLarge
        case failed
    }

    /// A page as it shows in Preview (its crop box, which is the whole page unless it
    /// was cropped or has a bleed), on white, upright whatever its rotation.
    static func render(_ page: PDFPage, scale: CGFloat, leavingOut hidden: [CGRect] = []) -> PageImage {
        let size: PageImageSize
        switch pageImageSize(page.bounds(for: .cropBox).size, rotation: page.rotation, scale: scale) {
        case .fits(let fitting): size = fitting
        case .tooLarge: return .tooLarge
        case .invalid: return .failed
        }
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return .failed }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        context.scaleBy(x: size.scale, y: size.scale)
        // Moves the crop box's corner to the origin and turns the page upright.
        page.draw(with: .cropBox, to: context)
        if !hidden.isEmpty {
            page.transform(context, for: .cropBox)
            context.setFillColor(.white)
            context.fill(hidden)
        }
        return context.makeImage().map { .image($0) } ?? .failed
    }

    struct PageImageSize: Equatable {
        let width: Int
        let height: Int
        let scale: CGFloat
    }

    enum PageImageFit: Equatable {
        case fits(PageImageSize)
        /// Over the memory budget even at 1×.
        case tooLarge
        /// A damaged PDF can claim any page size, including none.
        case invalid
    }

    /// The bitmap for a page of `points` (before `rotation`) at `scale`, or at a lower
    /// scale, down to 1×, when that would take more than `budget` bytes.
    static func pageImageSize(_ points: CGSize, rotation: Int, scale: CGFloat,
                              budget: Int = pageBitmapBudget) -> PageImageFit {
        let turned = abs(rotation) % 180 == 90
        let size = turned ? CGSize(width: points.height, height: points.width) : points
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1, scale >= 1
        else { return .invalid }
        func pixels(_ scale: CGFloat) -> (Int, Int)? {
            let width = (size.width * scale).rounded(), height = (size.height * scale).rounded()
            guard width <= 30_000, height <= 30_000 else { return nil }
            return (Int(width), Int(height))
        }
        // Four bytes a pixel; rows are padded to 64 bytes at most.
        func bytes(_ size: (Int, Int)) -> Int { (size.0 * 4 + 64) * size.1 }
        if let wanted = pixels(scale), bytes(wanted) <= budget {
            return .fits(PageImageSize(width: wanted.0, height: wanted.1, scale: scale))
        }
        // The bytes go with the square of the scale; a little under, for the rounding.
        let withinBudget = (Double(budget) / (Double(size.width * size.height) * 4)).squareRoot() * 0.99
        let withinSides = 30_000 / max(size.width, size.height)
        var lower = max(1, min(scale, withinBudget, withinSides))
        // The row padding can still tip it over, on a small budget.
        while lower > 1, let fitted = pixels(lower), bytes(fitted) > budget { lower = max(1, lower * 0.98) }
        guard let fitted = pixels(lower), bytes(fitted) <= budget else { return .tooLarge }
        return .fits(PageImageSize(width: fitted.0, height: fitted.1, scale: lower))
    }

    /// macOS's own "Reduce File Size" filter (as in Preview's Export): images are
    /// recompressed and scaled down; text and drawings stay sharp.
    @concurrent
    static func smallerPDF(_ input: URL, out: URL) async throws {
        let name = input.lastPathComponent
        guard let pdf = PDFDocument(url: input) else { throw ConvertError.unreadable(name) }
        guard !pdf.isLocked else { throw ConvertError.locked(name) }
        // Written with a page missing, it would have a blank one in its place.
        for index in 0..<pdf.pageCount { _ = try page(index, of: pdf, named: name) }
        guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")),
              pdf.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
        else { throw ConvertError.failed(name) }
        try WholeFile.checkPDF(out, named: name)
        let before = (try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        if Double(after) > Double(before) * 0.95 {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError.notSmaller(name)
        }
    }

    // MARK: Video and audio

    /// MP4 (copied without re-encoding when it can be) or the soundtrack as M4A.
    static func export(_ input: URL, to target: ConvertTarget, out: URL, stripLocation: Bool,
                       progress: @escaping Progress) async throws {
        let name = input.lastPathComponent
        // Sound that doesn't say how long it is (some MP3s and AAC) is otherwise guessed at, and cut
        // off where the guess ends.
        let isSound = ConvertCatalog.kind(of: input) == .audio
        let file = AVURLAsset(url: input, options: isSound ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
        var (asset, metadata): (AVAsset, [AVMetadataItem]?) = (file, nil)
        if stripLocation {
            do { (asset, metadata) = try await VideoLocation.removed(from: file) } catch {
                try Task.checkCancellation()
                throw ConvertError.unreadable(name)
            }
        }
        // A video without sound would otherwise fail with no reason given.
        if target == .m4a, (try? await asset.loadTracks(withMediaType: .audio))?.isEmpty == true {
            throw ConvertError.noSound(name)
        }
        let type: AVFileType = target == .mp4 ? .mp4 : .m4a
        var preset = target == .mp4 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A
        if target == .mp4,
           await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough,
                                                    with: asset, outputFileType: .mp4) {
            preset = AVAssetExportPresetPassthrough
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConvertError.unreadable(name)
        }
        // Without any set, all that's in the file comes along.
        if let metadata { session.metadata = metadata }
        session.outputURL = out
        session.outputFileType = type
        // Asked for, not followed with `states`: that can end the app when the export fails or is
        // stopped just as following it begins (seen on macOS 27.3).
        nonisolated(unsafe) let exporting = session
        do {
            try await reporting(progress, of: { Double(exporting.progress) }) {
                let export: any SteadyExport = exporting
                try await SteadyStart.run(export.begin) { exporting.cancelExport() }
                try export.checkOutcome()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ConvertError.failed(name)
        }
    }

    /// Reports how far some work is every quarter of a second, until it ends or is stopped: macOS
    /// may take long to end what was stopped, or never do it.
    static func reporting(_ progress: @escaping Progress, of current: @escaping @Sendable () -> Double,
                          while work: @Sendable () async throws -> Void) async throws {
        let watcher = Task {
            while true {
                try await Task.sleep(for: .milliseconds(250))
                let fraction = current()
                try Task.checkCancellation()
                progress(fraction)
            }
        }
        defer { watcher.cancel() }
        try await withTaskCancellationHandler(operation: work) { watcher.cancel() }
    }

    /// 16-bit WAV, at the source's own sample rate and channels. macOS may not know how long
    /// some files are, or end before that. Whoever says how many `seconds` it should be gets what
    /// can be read of it, and has to look at how much that was.
    @concurrent
    static func wav(_ input: URL, out: URL, lasting seconds: Double? = nil, progress: @escaping Progress) async throws {
        let name = input.lastPathComponent
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: input) } catch { throw ConvertError.unreadable(name) }
        let format = file.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        do {
            let output = try AVAudioFile(forWriting: out, settings: settings,
                                         commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else {
                throw ConvertError.failed(name)
            }
            // Counted here: asking a file macOS can open but not decode for its
            // `framePosition` ends the app, while reading it only throws.
            var done: AVAudioFramePosition = 0
            repeat {
                try Task.checkCancellation()
                do { try file.read(into: buffer) } catch {
                    guard seconds != nil, done > 0 else { throw error }
                    break
                }
                // Over before its end, or it doesn't say where that is: there's no telling
                // that this is all of it.
                let length = seconds.map { $0 * format.sampleRate } ?? Double(file.length)
                guard buffer.frameLength > 0, length > 0 else { throw ConvertError.failed(name) }
                try output.write(from: buffer)
                done += AVAudioFramePosition(buffer.frameLength)
                progress(min(Double(done) / length, 1))
            } while seconds != nil || done < file.length
        } catch {
            // What there is of it isn't the sound that was asked for.
            try? FileManager.default.removeItem(at: out)
            throw error is CancellationError ? error : ConvertError.failed(name)
        }
    }
}
