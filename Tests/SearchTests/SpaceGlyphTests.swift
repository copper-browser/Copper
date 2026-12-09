import Testing
@testable import Search

// What a space's chip wears and what its header says, for names that start
// with an emoji (Fork/Spaces.swift `emoji`, `title`).

@Test func chipWearsTheWholeEmojiAndTitleDropsOnlyThat() {
    // Chip wears the whole emoji.
    #expect(Space(name: "👩‍💻 Work", hue: nil).emoji == "👩‍💻")
    #expect(Space(name: "🇯🇵 Japan", hue: nil).emoji == "🇯🇵")
    #expect(Space(name: "👍🏽 Fit", hue: nil).emoji == "👍🏽")
    #expect(Space(name: "🏠 Home", hue: nil).emoji == "🏠")
    #expect(Space(name: "Work", hue: nil).emoji == nil)

    // Title drops only the chip's emoji.
    #expect(Space(name: "👩‍💻 Work", hue: nil).title == "Work")
    #expect(Space(name: "🇯🇵 Japan", hue: nil).title == "Japan")
    #expect(Space(name: "🚀🔥✨", hue: nil).title == "🚀🔥✨")
    #expect(Space(name: "🏠", hue: nil).title == "🏠")
    #expect(Space(name: "Jo", hue: nil).title == "Jo")
}
