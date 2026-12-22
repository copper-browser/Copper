import AppKit
import SwiftUI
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

// The square is narrower than an emoji's advance; Text held to it lost the
// right side (🟣 drew 15 pt wide and 18 tall).
@MainActor @Test(arguments: [13, 14, 16, 20] as [CGFloat])
func emojiIsDrawnWhole(size: CGFloat) throws {
    let glyph = SpaceGlyph(space: Space(name: "BSQ", hue: nil, icon: "🟣"), size: size, dark: true, bare: true)
    let renderer = ImageRenderer(content: glyph.padding(size))
    renderer.scale = 2
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    var xs: [Int] = [], ys: [Int] = []
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
            xs.append(x); ys.append(y)
        }
    }
    let wide = try #require(xs.max()) - xs.min()!, tall = try #require(ys.max()) - ys.min()!
    #expect(abs(wide - tall) <= 2, "a circle \(wide) px wide and \(tall) px tall")
}
