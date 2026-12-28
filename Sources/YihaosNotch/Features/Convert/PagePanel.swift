import AppKit
import SwiftUI

/// Takes the panel's body while some of a PDF's pages are being chosen.
struct PagePanel: View {
    @Environment(ConvertService.self) private var convert
    let file: URL

    var body: some View {
        let picker = convert.picker
        let message = picker.message
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                BackButton { picker.close() }
                Text(file.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 22)
            .padding(.leading, -6)
            .padding(.trailing, 30)
            VStack(alignment: .leading, spacing: 10) {
                Text("Which pages?")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                HStack(spacing: 8) {
                    PageBox(picker: picker) { convert.takePages() }
                        .frame(width: 260)
                    Button("Make PDF") { convert.takePages() }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .disabled(picker.selection == nil)
                        .opacity(picker.selection == nil ? 0.4 : 1)
                }
                Group {
                    if message.needsLook {
                        StatusLabel(message.text, needsLook: true)
                    } else {
                        Text(message.text).foregroundStyle(Theme.secondary)
                    }
                }
                .font(.system(size: 12))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                Text("Saves \(convert.destinationDescription). The original stays as it is.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Out of sight, it can't keep the keyboard.
        .onDisappear { picker.hidden() }
        .onAppear { picker.appeared() }
    }
}

private struct PageBox: View {
    let picker: PagePicker
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var picker = picker
        TextField("Pages", text: $picker.typed, prompt: Text(verbatim: "1, 4-6").foregroundStyle(Theme.tertiary))
            .labelsHidden()
            .focused($focused)
            .onSubmit {
                submit()
                Task { NSApp.typeAfter(picker.typed) }
            }
            .onExitCommand { picker.close() }
            .panelBox(isTyping: picker.isTyping)
            .help("Counted from the first page, whatever numbers are printed on them")
            .onChange(of: picker.wantsKeyboard, initial: true) { _, wants in
                if wants { focused = true }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused, picker.wantsKeyboard { Task { NSApp.typeAfter(picker.typed) } }
            }
            .onChange(of: picker.isChecking) { _, isChecking in
                if !isChecking, focused, picker.wantsKeyboard { Task { NSApp.typeAfter(picker.typed) } }
            }
    }
}

extension NSApplication {
    /// Taking the keyboard selects everything in a box, and so does Return. With something in
    /// it that was brought back, or that isn't finished, the next key would wipe it.
    func typeAfter(_ draft: String) {
        guard !draft.isEmpty else { return }
        for window in windows {
            guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.string == draft else { continue }
            editor.setSelectedRange(NSRange(location: (draft as NSString).length, length: 0))
        }
    }
}

extension View {
    /// A box to type in, as the panel draws it.
    func panelBox(isTyping: Bool) -> some View {
        textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.primary)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .background(Capsule().fill(Theme.fill))
            .overlay(Capsule().strokeBorder(Theme.secondary, lineWidth: 1).opacity(isTyping ? 1 : 0))
            // The insertion point and selection are drawn for a dark background.
            .environment(\.colorScheme, .dark)
    }
}
