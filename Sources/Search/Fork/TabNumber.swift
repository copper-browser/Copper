import AppKit

// ⌘1–⌘9, as Safari and Chrome have them: the Nth tab, favourites first (a
// window's `tabs` is the pins, then its space's row, in the order drawn), and
// ⌘9 the last one however many there are — on any keyboard.
//
// The key monitor used to read the digit from `charactersIgnoringModifiers`,
// which is what the layout types unshifted: "&" for ⌘1 on AZERTY, "ě" on
// Czech or Slovak, so those keyboards reached no tab at all.
@MainActor
enum TabNumber {
    /// The digit row's keys (they are 1–9 wherever the layout puts its
    /// digits, shifted or not) and the keypad's.
    private nonisolated static let codes: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9,
    ]

    /// The 1–9 a key stands for: the digit it types, or else the digit its
    /// place on the keyboard is (AZERTY's & key is ⌘1, as Safari has it).
    nonisolated static func digit(_ characters: String?, keyCode: UInt16) -> Int? {
        if let characters, characters.count == 1, let n = Int(characters), (1...9).contains(n) { return n }
        return codes[keyCode]
    }

    /// Which of `count` tabs a digit picks: the Nth, or the last for 9.
    nonisolated static func index(_ digit: Int, count: Int) -> Int? {
        let index = digit == 9 ? count - 1 : digit - 1
        return (0..<count).contains(index) ? index : nil
    }

    /// ⌘1–⌘9 (no ⇧, ⌥ or ⌃): picks the tab and says the key was used, even
    /// when there is no tab with that number, as Safari does.
    static func take(_ event: NSEvent, in browser: Browser) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command, let digit = digit(event.charactersIgnoringModifiers, keyCode: event.keyCode) else { return false }
        if let index = index(digit, count: browser.tabs.count) { browser.select(index: index) }
        return true
    }
}
