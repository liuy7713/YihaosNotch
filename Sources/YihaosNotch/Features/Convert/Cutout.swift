import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A photo's people, animals or things without what's behind them, found by macOS on
/// this Mac.
enum Cutout {
    /// Writes a PNG with a transparent background, trimmed to what's left. Nothing about
    /// the photo (place, camera, date) goes with it.
    @concurrent
    static func make(_ input: URL, out: URL) async throws {
        let name = input.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(source) > 0
        else { throw ConvertError.unreadable(name) }
        try Converters.checkSize(of: source, at: CGImageSourceGetPrimaryImageIndex(source), named: name)
        guard let image = Converters.orientedImage(source) else { throw ConvertError.unreadable(name) }
        try Task.checkCancellation()
        let mask: CGImage
        do {
            guard let found = try subjectMask(of: image) else { throw ConvertError.noSubject(name) }
            mask = found
        } catch let error as ConvertError {
            throw error
        } catch {
            throw ConvertError.failed(name)
        }
        try Task.checkCancellation()
        guard let cut = apply(mask, to: image) else { throw ConvertError.noSubject(name) }
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw ConvertError.failed(name) }
        CGImageDestinationAddImage(destination, cut, nil)
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed(name) }
    }

    /// White where the subjects are, black elsewhere, as large as the photo; nil when
    /// nothing stands out from the background.
    private static func subjectMask(of image: CGImage) throws -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { return nil }
        return grey(try found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler))
    }

    /// Vision's mask (a 0–1 float per pixel) as an 8-bit grey image.
    private static func grey(_ buffer: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var bytes = Data(count: width * height)
        bytes.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                let row = (base + y * rowBytes).assumingMemoryBound(to: Float.self)
                for x in 0..<width { out[y * width + x] = UInt8(min(max(row[x], 0), 1) * 255) }
            }
        }
        return greyImage(bytes, width: width, height: height)
    }

    static func greyImage(_ bytes: Data, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// `image` where `mask` is white, trimmed to that part; nil when the mask is all
    /// black. In the photo's own colours, unless they're ones a bitmap can't be drawn in.
    static func apply(_ mask: CGImage, to image: CGImage) -> CGImage? {
        guard let box = bounds(of: mask) else { return nil }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let context = own.flatMap(context) ?? context(sRGB) else { return nil }
        // Drawing counts from the bottom, `box` from the top.
        let whole = CGRect(x: -box.minX, y: box.maxY - CGFloat(image.height),
                           width: CGFloat(image.width), height: CGFloat(image.height))
        context.clip(to: whole, mask: mask)
        context.draw(image, in: whole)
        return context.makeImage()
    }

    /// The part of a mask that isn't (nearly) black, from the top left.
    static func bounds(of mask: CGImage) -> CGRect? {
        guard let data = mask.dataProvider?.data as Data? else { return nil }
        let width = mask.width, height = mask.height, rowBytes = mask.bytesPerRow
        var left = width, right = -1, top = height, bottom = -1
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width where bytes[y * rowBytes + x] > 8 {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = y
                }
            }
        }
        return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
