import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// A Keynote, Numbers or Pages file that iCloud has moved off the Mac is judged by its
/// name, without reading it (which would wait for the download).
struct IWorkDatalessTests {
    @Test func aDatalessFileIsntRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Text, which a read would turn down (a private key named .key, say).
        let text = folder.appendingPathComponent("Talk.key")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: text)
        let zip = folder.appendingPathComponent("Budget.numbers")
        try Data("PK\u{3}\u{4}".utf8).write(to: zip)

        nonisolated(unsafe) var asked: [String] = []
        let evicted: (URL) -> Bool = { asked.append($0.lastPathComponent); return true }
        let local: (URL) -> Bool = { _ in false }
        #expect(ConvertCatalog.isIWorkDocument(text, isDataless: evicted))
        #expect(asked == ["Talk.key"])
        #expect(!ConvertCatalog.isIWorkDocument(text, isDataless: local))
        #expect(ConvertCatalog.isIWorkDocument(zip, isDataless: local))
    }

    @Test func anOrdinaryFileIsntDataless() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).key")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(ConvertCatalog.isDataless(file) == false)
        #expect(ConvertCatalog.isDataless(file.appendingPathExtension("missing")) == nil)
    }

    /// A link named Talk.key to a file iCloud has moved off the Mac: the target is
    /// what's checked, and nothing is read.
    @Test func aLinkToADatalessFileIsntReadEither() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Cloud.bin")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: target)
        let link = folder.appendingPathComponent("Talk.key")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        nonisolated(unsafe) var checked: [String] = []
        nonisolated(unsafe) var read: [String] = []
        let reader: (URL) -> Data? = { read.append($0.lastPathComponent); return Data("--".utf8) }
        #expect(ConvertCatalog.isIWorkDocument(link, isDataless: { url in
            checked.append(url.lastPathComponent)
            return url.lastPathComponent == "Cloud.bin"
        }, firstBytes: reader))
        #expect(checked == ["Cloud.bin"])
        #expect(read.isEmpty)

        // Downloaded, the link is read through, and the text isn't a presentation.
        #expect(!ConvertCatalog.isIWorkDocument(link, isDataless: { _ in false }, firstBytes: reader))
        #expect(read == ["Cloud.bin"])
        // No telling: by name, unread.
        #expect(ConvertCatalog.isIWorkDocument(link, isDataless: { _ in nil }, firstBytes: reader))
        #expect(read == ["Cloud.bin"])
    }
}
