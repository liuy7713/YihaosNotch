import Foundation

/// Something worth knowing about one file that was made.
struct ConvertNote: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// The video came out without its sound.
        case noSound
        /// Made without the app that does it best: the layout may differ, or its pictures
        /// are missing.
        case withoutApp
        /// Part of the file itself is missing or damaged, so part of what was made is too.
        case incomplete
        /// Its pages couldn't be checked for damage.
        case unchecked
        /// The words were read from pictures: always so for a scan, so nothing went wrong.
        case readFromPictures
        /// Part of it has no place in what was made, or was hidden: other sound tracks, the
        /// rest of an animation. Always so for such a file.
        case leftOut
    }

    let kind: Kind
    let text: String

    /// It isn't quite what was asked for.
    var needsLook: Bool { kind != .readFromPictures && kind != .leftOut }
}

/// What a finished conversion says about itself. Worked out from what happened, never from
/// the lines shown, so the panel, the closed notch and the last conversion always agree.
struct ConvertReport: Equatable, Sendable {
    /// "3 JPEGs saved", "2 of 3 converted", "Video saved without audio", "Saved to Downloads".
    let title: String
    /// Anything but a clean success: an amber triangle rather than a green tick.
    let needsLook: Bool
    /// Every line worth knowing, most important first: what failed, what each file lost,
    /// then where they went instead.
    let details: [String]

    /// `place` is where they went: "to Downloads", "to 2 folders".
    init(_ outcome: ConvertService.Outcome, target: ConvertTarget, place: String) {
        let made = outcome.converted, failed = outcome.failures.count
        let silent = outcome.warnings.filter { $0.note.kind == .noSound }.count
        let what = if outcome.madeFolders > 0 {
            made == 1 ? "Folder of \(target.resultName(2))" : "\(made) results"
        } else {
            made == 1 ? target.resultName(1).capitalizedFirst : "\(made) \(target.resultName(made))"
        }
        // The first that applies leads; the details have them all.
        title = if failed > 0 {
            "\(made) of \(made + failed) converted"
        } else if silent > 0 {
            silent == made ? "\(what) saved without audio" : "\(what) saved, \(silent) without audio"
        } else if !outcome.notes.isEmpty {
            "Saved \(place)"
        } else {
            "\(what) saved"
        }
        needsLook = failed > 0 || !outcome.notes.isEmpty || outcome.warnings.contains { $0.note.needsLook }

        var failures = outcome.failures.map(\.description)
        if let last = failures.last, !outcome.failedInputs.isEmpty {
            failures[failures.count - 1] = last + (outcome.failedInputs.count == 1 ? " It's still held." : " They're still held.")
        }
        details = failures
            + outcome.warnings.map { warning in warning.file.map { "\($0) – \(warning.note.text)" } ?? warning.note.text }
            + outcome.notes
    }
}

extension ConvertTarget {
    /// What one of these is called once it's made, or several: "JPEG", "Word documents".
    func resultName(_ count: Int) -> String {
        let one = switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC photo"
        case .pdf: "PDF"
        case .smallerPDF: "smaller PDF"
        case .text: "text file"
        case .word: "Word document"
        case .html: "HTML file"
        case .mp4: "video"
        case .m4a: "M4A file"
        case .wav: "WAV file"
        case .powerPoint: "presentation"
        case .excel: "spreadsheet"
        case .csv: "CSV file"
        case .cutout: "cut-out"
        case .smallerVideo: "smaller video"
        case .somePages: "PDF"
        }
        return count == 1 ? one : one + "s"
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
