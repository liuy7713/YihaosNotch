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

/// Puts another file in its place, made at the same moment or this much later. A folder
/// becomes one with the same names in it.
func swapForAnother(_ url: URL, nanoseconds: Int) throws {
    let files = FileManager.default
    let other = url.deletingLastPathComponent().appendingPathComponent(".other-\(UUID().uuidString)")
    if ConvertCatalog.isFolder(url) {
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: url.path) {
            try Data("someone else's".utf8).write(to: other.appendingPathComponent(name))
        }
    } else {
        try Data("someone else's".utf8).write(to: other)
    }
    try makeAsOld(other, as: url, nanoseconds: nanoseconds)
    try files.removeItem(at: url)
    try #require(rename(other.path, url.path) == 0)
}

/// Gives a file or folder the creation date of another, as exactly as the disk keeps it, or one this much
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
    let apart = (info.st_birthtimespec.tv_sec - born.tv_sec) * 1_000_000_000 + info.st_birthtimespec.tv_nsec - born.tv_nsec
    // On ExFAT it can only be set to the second.
    var disk = statfs()
    try #require(statfs(url.path, &disk) == 0)
    let isExact = withUnsafeBytes(of: disk.f_fstypename) { $0.starts(with: "apfs".utf8) }
    #expect(isExact ? apart == 0 : abs(apart) < 1_000_000_000)
}
