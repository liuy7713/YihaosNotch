import CoreGraphics
import Foundation

/// A PDF whose pages go to the disk as they're drawn. Core Graphics can write to a file by
/// itself, but says nothing when the disk is full, and what's left looks like a whole PDF
/// with pictures missing.
final class PDFFile {
    let context: CGContext
    private let output: Output

    /// Nil if there can't be a file at `url`.
    init?(_ url: URL) {
        guard let file = fopen(url.path, "w") else { return nil }
        output = Output(file)
        var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
            Unmanaged<Output>.fromOpaque(info!).takeUnretainedValue().write(bytes, count)
        }, releaseConsumer: { Unmanaged<Output>.fromOpaque($0!).release() })
        let info = Unmanaged.passRetained(output)
        guard let consumer = CGDataConsumer(info: info.toOpaque(), cbks: &callbacks) else {
            info.release()
            return nil
        }
        guard let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        self.context = context
    }

    /// Begins the next page, of `size` points.
    func beginPage(_ size: CGSize) {
        var box = CGRect(origin: .zero, size: size)
        context.beginPage(mediaBox: &box)
    }

    /// Why something couldn't be written, as an `errno`; nil so far.
    var problem: Int32? { output.problem }

    /// Ends the PDF. Whether every byte of it is in the file: see `problem` if not.
    func close() -> Bool {
        context.closePDF()
        output.close()
        return problem == nil
    }

    private final class Output {
        private var file: UnsafeMutablePointer<FILE>?
        private(set) var problem: Int32?

        init(_ file: UnsafeMutablePointer<FILE>) { self.file = file }

        deinit { close() }

        /// Once something is missing, nothing after it is worth writing.
        func write(_ bytes: UnsafeRawPointer, _ count: Int) -> Int {
            guard let file, problem == nil else { return 0 }
            let written = fwrite(bytes, 1, count, file)
            if written < count { problem = errno }
            return written
        }

        func close() {
            guard let file else { return }
            self.file = nil
            if fclose(file) != 0, problem == nil { problem = errno }
        }
    }
}
