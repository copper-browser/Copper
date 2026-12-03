import Testing
@testable import Search

// ⌘1–⌘9 (Fork/TabNumber.swift): the digit a key stands for on any layout,
// and which tab it picks.

@Suite("⌘1–⌘9")
struct TabNumberTests {
    @Test("US, Dvorak and Colemak type the digit itself")
    func typed() {
        for n in 1...9 { #expect(TabNumber.digit("\(n)", keyCode: 49) == n) } // whatever the code, the digit wins
    }

    @Test("AZERTY's and Czech's digit row types no digit unshifted: its place does")
    func layouts() {
        let azerty = ["&", "é", "\"", "'", "(", "§", "è", "!", "ç"]
        let czech = ["+", "ě", "š", "č", "ř", "ž", "ý", "á", "í"]
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (i, code) in codes.enumerated() {
            #expect(TabNumber.digit(azerty[i], keyCode: code) == i + 1)
            #expect(TabNumber.digit(czech[i], keyCode: code) == i + 1)
        }
    }

    @Test("The keypad's digits too; 0 and letters are no tab")
    func others() {
        #expect(TabNumber.digit("1", keyCode: 83) == 1)
        #expect(TabNumber.digit(nil, keyCode: 92) == 9)
        #expect(TabNumber.digit("0", keyCode: 29) == nil)
        #expect(TabNumber.digit("à", keyCode: 29) == nil) // AZERTY's 0
        #expect(TabNumber.digit("a", keyCode: 0) == nil)
        #expect(TabNumber.digit("12", keyCode: 49) == nil)
    }

    @Test("⌘N is the Nth, ⌘9 the last however many, past the end nothing")
    func index() {
        #expect(TabNumber.index(1, count: 3) == 0)
        #expect(TabNumber.index(3, count: 3) == 2)
        #expect(TabNumber.index(4, count: 3) == nil)
        #expect(TabNumber.index(9, count: 3) == 2)
        #expect(TabNumber.index(9, count: 20) == 19)
        #expect(TabNumber.index(8, count: 20) == 7)
        #expect(TabNumber.index(1, count: 0) == nil)
        #expect(TabNumber.index(9, count: 0) == nil)
    }
}
