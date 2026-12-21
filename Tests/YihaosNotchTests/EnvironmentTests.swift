import Foundation
import Testing

/// Every service a view reads from the environment is put there: one left out builds fine
/// and only fails when that view first appears.
struct EnvironmentTests {
    private static let sources = VersionBumpTests.root.appending(path: "Sources/YihaosNotch")

    private static func matches(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    @Test func everyServiceTheViewsReadIsProvided() throws {
        var read: Set<String> = []
        let files = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)?.allObjects ?? []
        for case let file as URL in files where file.pathExtension == "swift" {
            read.formUnion(try Self.matches(#"@Environment\((\w+)\.self\)"#, in: String(contentsOf: file, encoding: .utf8)))
        }
        #expect(read.contains("NotchViewModel"))

        let delegate = try String(contentsOf: Self.sources.appending(path: "App/AppDelegate.swift"), encoding: .utf8)
        // `let name = Type(`, `var name = Type(`, `name = Type.shared` and `var name: Type!`.
        var types: [String: String] = [:]
        for line in delegate.split(separator: "\n").map(String.init) {
            if let match = try Self.declaration(line) { types[match.name] = match.type }
        }
        let provided = Set(try Self.matches(#"\.environment\((\w+)\)"#, in: delegate).compactMap { types[$0] })
        #expect(read.subtracting(provided).isEmpty, "Not provided: \(read.subtracting(provided).sorted())")
    }

    private static func declaration(_ line: String) throws -> (name: String, type: String)? {
        let regex = try NSRegularExpression(
            pattern: #"(?:let|var)\s+(\w+)\s*(?::\s*(\w+)!?)?\s*(?:=\s*(\w+)(?:\.shared|\())?"#)
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let name = Range(match.range(at: 1), in: line).map({ String(line[$0]) }) else { return nil }
        let type = [2, 3].compactMap { Range(match.range(at: $0), in: line).map { String(line[$0]) } }.first
        return type.map { (name, $0) }
    }
}
