import AppKit
import SwiftUI

/// The second row under a document's formats.
struct AskButtons: View {
    @Environment(AskService.self) private var ask

    var body: some View {
        HStack(spacing: 8) {
            Button("Summarise") { ask.summarise() }
            Button("Ask…") { ask.open() }
        }
        .buttonStyle(PillButtonStyle())
        .fixedSize()
        .help("Apple's AI reads it on this Mac. Nothing is sent.")
    }
}

/// Takes the panel's body while a document is being asked about: the summary or answer,
/// over a box for the next question.
struct AskPanel: View {
    @Environment(AskService.self) private var ask
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let file: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                BackButton { ask.close() }
                Text(file.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 22)
            .padding(.leading, -6)
            .padding(.trailing, 30)
            FadingScroll { content }
            HStack(spacing: 8) {
                QuestionBox()
                if ask.isWorking {
                    Button("Stop") { ask.stop() }.buttonStyle(PillButtonStyle())
                } else if ask.phase == .asking {
                    Button("Summarise") { ask.summarise() }.buttonStyle(PillButtonStyle())
                } else if let text = ask.copyable {
                    CopyButton(text: text)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: ask.phase)
        // Out of sight (the usual cards, or a file dragged over): it can't keep the keyboard.
        .onDisappear { ask.panelHidden() }
        .onAppear { ask.appeared() }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let question = ask.shownQuestion {
                Text(question)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            switch ask.phase {
            case .closed:
                EmptyView()
            case .asking:
                if let note = ask.draftNote {
                    StatusLabel(note, needsLook: true)
                        .font(.system(size: 12, weight: .medium))
                }
                Text("Answered by Apple's AI on this Mac. Nothing is sent anywhere.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
            case .working(let work):
                if ask.growing.isEmpty || ask.isVerifying {
                    WorkView(work: work, file: file)
                } else {
                    // Fainter until it's done: the file is looked at once more then.
                    PointsView(points: ask.growing).opacity(0.6)
                    ThinkingDots()
                }
            case .summary where ask.isVerifying, .answer where ask.isVerifying, .failed where ask.isVerifying:
                ThinkingDots()
            case .summary(let points):
                PointsView(points: points)
                signNote
                scanNote
            case .answer(let answer):
                AnswerView(answer: answer)
                signNote
                scanNote
            case .failed(let message):
                StatusLabel(message, needsLook: true)
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .textSelection(.disabled)
    }

    @ViewBuilder
    private var signNote: some View {
        if let note = ask.signNote {
            Text(note)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.primary)
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var scanNote: some View {
        if ask.isFromScan {
            // Of the file, not the answer: a typed page can have a scanned stamp on it.
            Text("Some of this file is scanned, so check names and numbers.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .padding(.top, 2)
        }
    }
}

private struct PointsView: View {
    let points: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(points.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•").accessibilityHidden(true)
                    Text(points[index])
                }
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Theme.primary)
    }
}

private struct AnswerView: View {
    @Environment(AskService.self) private var ask
    let answer: Asker.Answer

    var body: some View {
        Text(answer.text ?? "I couldn't find an answer.")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.primary)
        if let line = answer.line {
            HStack(spacing: 9) {
                Capsule().fill(Theme.fillStrong).frame(width: 2)
                VStack(alignment: .leading, spacing: 2) {
                    // As it's in the file, so an answer can be checked against it. All of it:
                    // what's cut off could be the "CR" of an amount.
                    Text("The closest line in the file: “\(line.text)”")
                        .foregroundStyle(Theme.secondary)
                    if let page = line.page {
                        Text("Page \(page)").foregroundStyle(Theme.tertiary)
                    }
                }
                .font(.system(size: 12))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
            if let closest = ask.closestLine {
                HStack(spacing: 2) {
                    if closest.page != nil {
                        Button("Show page") { ask.showPage() }
                            .help("Opens the page this line is on, to read what's around it")
                    }
                    CopyLineButton(line: closest)
                }
                .buttonStyle(QuietButtonStyle())
                // In line with the text above.
                .padding(.leading, 3)
            }
        }
    }
}

private struct CopyLineButton: View {
    let line: ClosestLine
    @State private var copied: ClosestLine?

    var body: some View {
        Button(copied == line ? "Copied" : "Copy line") {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(line.copyText, forType: .string) { copied = line }
        }
        .help("With the file's name\(line.isNumbered ? " and the page" : "")")
    }
}

private struct WorkView: View {
    let work: AskService.Work
    let file: URL

    var body: some View {
        switch work {
        case .thinking:
            ThinkingDots()
        case .reading(let fraction):
            // Usually over at once: only a scan or a Pages file gets this far.
            progress("Reading the file…", fraction)
            if fraction == 0, let firstTimeHint {
                Text(firstTimeHint).font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(.top, 4)
            }
        case .part(let part, let total):
            progress("Reading part \(part) of \(total)…", (Double(part) - 0.5) / Double(total))
        }
    }

    /// As when converting: what makes the first time slower.
    private var firstTimeHint: String? {
        if ConvertCatalog.kind(of: file) == .pdf {
            return TextReading.hasWorked ? nil : "The first time can take half a minute."
        }
        guard let app = ConvertCatalog.app(for: file, to: .text, useWord: false), !app.hasWorked else { return nil }
        return "macOS may ask whether the notch can control \(app.name). Allow it."
    }

    private func progress(_ title: String, _ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.primary)
            ProgressBar(value: fraction).frame(width: 340)
        }
        .padding(.top, 4)
    }
}

/// Three dots taking turns, or still with Reduce Motion.
private struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.35, paused: reduceMotion)) { context in
            let lit = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle()
                        .fill(Theme.primary)
                        .frame(width: 5, height: 5)
                        .opacity(reduceMotion || index == lit ? 1 : 0.3)
                }
            }
            .animation(.easeOut(duration: 0.3), value: lit)
        }
        .padding(.top, 8)
        .accessibilityElement()
        .accessibilityLabel("Working")
    }
}

private struct QuestionBox: View {
    @Environment(AskService.self) private var ask
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var ask = ask
        TextField("Question", text: $ask.typed,
                  prompt: Text(ask.phase == .asking ? "What do you want to know?" : "Ask something else")
                      .foregroundStyle(Theme.tertiary))
            .labelsHidden()
            .focused($focused)
            .onSubmit {
                ask.submit()
                // Still there if it couldn't be asked yet.
                Task { NSApp.typeAfter(ask.typed) }
            }
            .onExitCommand { ask.escape() }
            .panelBox(isTyping: ask.isTyping)
            .onChange(of: ask.wantsKeyboard, initial: true) { _, wants in
                if wants { focused = true }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused, ask.wantsKeyboard { Task { NSApp.typeAfter(ask.typed) } }
            }
            .onChange(of: ask.isCheckingDraft) { _, isChecking in
                if !isChecking, focused, ask.wantsKeyboard { Task { NSApp.typeAfter(ask.typed) } }
            }
    }
}

struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 11)
        .help("Back to the formats")
        .accessibilityLabel("Back to the formats")
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied: String?

    var body: some View {
        Button(copied == text ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { copied = text }
        }
        .buttonStyle(PillButtonStyle())
    }
}

/// Scrolls when there's more than fits, fading out at the bottom to say so.
private struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var more = false

    var body: some View {
        ScrollView(.vertical) { content }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentSize.height - scroll.contentOffset.y - scroll.containerSize.height > 4
            } action: { more = $1 }
            .mask {
                LinearGradient(stops: [.init(color: .black, location: more ? 0.75 : 1),
                                       .init(color: more ? .clear : .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
    }
}
