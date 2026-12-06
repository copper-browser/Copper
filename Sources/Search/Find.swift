import SwiftUI

/// Looking for a word on the page. A pill in the top corner, the same white and
/// hairline as everything else that floats, and gone the moment it isn't wanted.
struct FindBar: View {
    @Bindable var browser: Browser

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                if browser.needle.isEmpty {
                    Text("Find on page")
                        .foregroundStyle(Palette.placeholder) // Fork (find-missed): ink at 0.3 was ~2:1
                }
                TextField("", text: $browser.needle)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Palette.ink)
                    .focused($focused)
                    .onSubmit { browser.look(forward: true) }
                    // Fork (find-keys): ⇧↩ steps back, as in Safari and Chrome
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        browser.look(forward: false)
                        return .handled
                    }
            }
            .font(.system(size: 12.5))
            .frame(width: 160)

            // Fork (find-missed): a miss said in words, not only by a faint red outline
            if browser.missed, !browser.needle.isEmpty { // a late answer after ⎋ must not greet the next ⌘F
                Text("No results")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.danger)
                    .fixedSize()
            }
            step("chevron.up", "Previous Match") { browser.look(forward: false) }
            step("chevron.down", "Next Match") { browser.look(forward: true) }
            step("xmark", "Close Find") { browser.closeFind() }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Palette.ground, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                browser.missed ? Color.red.opacity(0.35) : Palette.hairline,
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.10), radius: 18, y: 5)
        .padding(.top, 12)
        .padding(.trailing, 14)
        .animation(Motion.quick, value: browser.missed)
        .onAppear { focused = true }
        .onChange(of: browser.findFocus) { _, _ in
            // Fork (find-keys): ⌘F on an open bar takes the keyboard back from the page (focused was still true,
            // so setting it did nothing) and selects the word, so typing replaces it
            focused = false
            DispatchQueue.main.async {
                focused = true
                DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil) } // never the page
            }
        }
    }

    private func step(_ icon: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Palette.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}
