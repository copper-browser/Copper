import AppKit
import Testing
@testable import Search

// Fork (ui-system): the palette's words must read. Every pair that carries
// text — secondary ink on the ground and on the wash, words on the copper
// accent, the accent as a word, the danger red, the field's prompt — clears
// its bar in both appearances. `faint` is decoration only and isn't held to it.

private func luminance(_ color: NSColor, _ name: NSAppearance.Name) -> Double {
    var result = 0.0
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
        let c = color.usingColorSpace(.sRGB)!
        func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        result = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }
    return result
}

private func contrast(_ a: NSColor, _ b: NSColor, _ name: NSAppearance.Name) -> Double {
    let (x, y) = (luminance(a, name), luminance(b, name))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

// Fork (uitype): measured off the pictures, 11–12 pt secondary words lose
// up to a fifth of their contrast to antialiasing — 0.40 grey (5.7:1 on
// paper, 4.9 on the wash) drew 3.4–4.4:1. Small words need ~5.5:1 on paper
// to read AA on screen; the danger red is held to the same, on the ground
// and the wash. Big words and the accent as a word are held to WCAG AA
// (4.5:1). Fork (hc6): a prompt is words — held to 5:1 on the wash so it
// still reads ≥4.5 once antialiased. Fork (uib): words on a filled pill
// drew 4.1:1 at #BD522B.
@Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
func paletteWordsKeepTheirContrast(_ look: NSAppearance.Name) {
    let ns = Palette.NS.self
    let pairs: [(NSColor, NSColor, Double, String)] = [
        (ns.ink, ns.ground, 4.5, "ink on ground"),
        (ns.accent, ns.ground, 4.5, "accent on ground"),
        (ns.muted, ns.ground, 5.5, "muted on ground"),
        (ns.muted, ns.wash, 5.5, "muted on wash"),
        (ns.danger, ns.ground, 5.5, "danger on ground"),
        (ns.danger, ns.wash, 5.5, "danger on wash"),
        (ns.onAccent, ns.accent, 5.5, "words on accent / a filled pill"),
        (ns.placeholder, ns.wash, 5.0, "placeholder on wash"),
    ]
    for (ink, ground, bar, what) in pairs {
        let ratio = contrast(ink, ground, look)
        #expect(ratio >= bar, "\(what) in \(look.rawValue): \(ratio)")
    }
}
