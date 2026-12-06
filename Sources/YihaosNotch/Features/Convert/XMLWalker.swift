import Foundation

/// Calls back for each element's start and end and its text, with namespace
/// prefixes taken off element and attribute names ("x:row" is "row", "r:id" is "id";
/// namespace declarations are left out). `start` returns false to stop, and parsing
/// also stops when the task is cancelled. External entities are never loaded.
/// Returns whether the whole document was read: false when it isn't well-formed XML,
/// or was stopped.
final class XMLWalker: NSObject, XMLParserDelegate {
    private let start: (String, [String: String]) -> Bool
    private let end: (String) -> Void
    private let text: (String) -> Void

    private init(start: @escaping (String, [String: String]) -> Bool, end: @escaping (String) -> Void,
                 text: @escaping (String) -> Void) {
        self.start = start
        self.end = end
        self.text = text
    }

    @discardableResult
    static func walk(_ data: Data, start: @escaping (String, [String: String]) -> Bool,
                     end: @escaping (String) -> Void = { _ in }, text: @escaping (String) -> Void = { _ in }) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        let walker = XMLWalker(start: start, end: end, text: text)
        parser.delegate = walker
        return parser.parse()
    }

    /// For callers that never stop early.
    @discardableResult
    static func walk(_ data: Data, start: @escaping (String, [String: String]) -> Void) -> Bool {
        walk(data, start: { element, attributes in
            start(element, attributes)
            return true
        })
    }

    private static func local(_ name: String) -> String {
        name.firstIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        var attributes: [String: String] = [:]
        for (key, value) in attributeDict where key != "xmlns" && !key.hasPrefix("xmlns:") {
            attributes[Self.local(key)] = value
        }
        if !start(Self.local(elementName), attributes) || Task.isCancelled { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        end(Self.local(elementName))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text(string)
    }
}
