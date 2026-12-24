import Foundation

/// Development aid: with `--preview-ask`, made-up answers instead of Apple's, for looking
/// at the panel on a Mac without Apple Intelligence. It answers with the line of the file
/// that matches best, so the rest works as it would, or finds nothing for a question that
/// ends in "??".
enum AskPreview: AskModel {
    case standIn

    static let model: (any AskModel)? = CommandLine.arguments.contains("--preview-ask") ? AskPreview.standIn : nil

    var limit: Int { 4096 }

    func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
        let parts = prompt.components(separatedBy: "\n\nQuestion: ")
        let text = FileText(pages: [String(parts[0].dropFirst("Document:\n".count))])
        let reply = parts.count > 1 ? (parts[1].hasSuffix("??") ? nil : text.closest(to: parts[1])?.text) ?? "NOT FOUND"
            : text.passages.prefix(3).map { "• \($0.text)" }.joined(separator: "\n")
        return AsyncThrowingStream { continuation in
            let task = Task {
                try? await Task.sleep(for: .seconds(0.8))
                for length in stride(from: 12, to: reply.count + 12, by: 12) where !Task.isCancelled {
                    continuation.yield(String(reply.prefix(length)))
                    try? await Task.sleep(for: .milliseconds(30))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
