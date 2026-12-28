import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Suites that change where conversions are saved. The settings are shared, so these run
/// one after another, never side by side.
@Suite(.serialized)
enum ConvertServiceSuites {}

/// A 60×40 PNG at `url`.
func writePNG(_ url: URL) throws {
    let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(destination))
}

/// Gives a file or folder the creation date of another, to the nanosecond, or one this much
/// later: files made together can have either.
func makeAsOld(_ url: URL, as other: URL, nanoseconds: Int) throws {
    var info = stat()
    try #require(stat(other.path, &info) == 0)
    var born = info.st_birthtimespec
    born.tv_nsec += nanoseconds
    if born.tv_nsec >= 1_000_000_000 { (born.tv_sec, born.tv_nsec) = (born.tv_sec + 1, born.tv_nsec - 1_000_000_000) }
    var wanted = attrlist()
    wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    wanted.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
    try #require(setattrlist(url.path, &wanted, &born, MemoryLayout<timespec>.size, 0) == 0)
    try #require(stat(url.path, &info) == 0)
    #expect(info.st_birthtimespec.tv_sec == born.tv_sec && info.st_birthtimespec.tv_nsec == born.tv_nsec)
}
