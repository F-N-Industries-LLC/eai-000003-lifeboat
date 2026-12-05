import Foundation
import Testing
@testable import LifeboatUI

@Suite("Design system")
struct DesignSystemTests {
    @Test("the Space tint is about 7 percent in light and 11 percent in dark, over an opaque base")
    func tint() {
        let blue = RGB(hex: "#3B82F6")!
        let light = LifeboatTheme(isDark: false, spaceColor: blue)
        let dark = LifeboatTheme(isDark: true, spaceColor: blue)
        #expect(light.base == light.neutralBase.mixed(with: blue, 0.07))
        #expect(dark.base == dark.neutralBase.mixed(with: blue, 0.11))
        #expect(light.tintAmount == 0.07)
        #expect(dark.tintAmount == 0.11)
    }

    @Test("text stays readable on every Space colour, in light, dark and increased contrast")
    func contrast() {
        for hex in ["#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B", "#FFFFFF", "#000000", "#FFFF00"] {
            for isDark in [false, true] {
                for isHighContrast in [false, true] {
                    let theme = LifeboatTheme(isDark: isDark, isHighContrast: isHighContrast, spaceHex: hex)
                    #expect(theme.textPrimary.contrast(with: theme.base) >= 7, "primary on base, \(hex) dark=\(isDark)")
                    #expect(theme.textSecondary.contrast(with: theme.base) >= 4.5, "secondary on base, \(hex) dark=\(isDark)")
                    #expect(theme.textPrimary.contrast(with: theme.raised) >= 7, "primary on raised, \(hex)")
                    #expect(theme.textTertiary.contrast(with: theme.base) >= 3, "quiet text on base, \(hex) dark=\(isDark)")
                    #expect(theme.tileInk.contrast(with: theme.tileFill) >= 3, "tile letter, \(hex) dark=\(isDark)")
                    #expect(theme.onAccent.contrast(with: theme.accentFill) >= 3, "button label, \(hex) dark=\(isDark)")
                    if isHighContrast {
                        #expect(theme.textSecondary.contrast(with: theme.base) >= 7, "secondary in increased contrast, \(hex)")
                        #expect(theme.activeOutline != nil)
                    }
                }
            }
        }
    }

    @Test("colours are read from and written as hex")
    func hex() {
        #expect(RGB(hex: "#3B82F6")?.hex == "#3B82F6")
        #expect(RGB(hex: "3b82f6")?.hex == "#3B82F6")
        #expect(RGB(hex: "#FFF") == RGB(hex: "#FFFFFF"))
        #expect(RGB(hex: "not a colour") == nil)
        #expect(RGB(hex: "#000000")!.contrast(with: RGB(hex: "#FFFFFF")!) > 20.9)
    }

    @Test("a tile shows the first letter of the site's name")
    func letters() {
        #expect(SiteIcon.letter(title: "Inbox", url: "https://mail.google.com/mail/u/0") == "G")
        #expect(SiteIcon.letter(title: "News", url: "https://www.bbc.co.uk/news") == "B")
        #expect(SiteIcon.letter(title: "", url: "https://open.spotify.com/collection") == "S")
        #expect(SiteIcon.letter(title: "", url: "http://localhost:5173/") == "L")
        #expect(SiteIcon.letter(title: "", url: "http://192.168.1.1/admin") == "1")
        #expect(SiteIcon.letter(title: "Notes", url: "") == "N")
        #expect(SiteIcon.letter(title: "", url: "") == "•")
    }

    @Test("stored icons are understood: none, an emoji, a symbol from the fixed vocabulary")
    func icons() {
        #expect(StoredIcon(nil) == .none)
        #expect(StoredIcon("") == .none)
        #expect(StoredIcon("🚀") == .emoji("🚀"))
        #expect(StoredIcon("symbol:briefcase") == .symbol(SymbolVocabulary.systemName(for: "briefcase")))
        // Every symbol offered in the Space editor has a picture and a spoken name.
        #expect(SymbolVocabulary.offered.count == 30)
        for name in SymbolVocabulary.offered {
            #expect(SymbolVocabulary.table[name] != nil, "no picture for \(name)")
            #expect(!SymbolVocabulary.spokenName(for: name).isEmpty)
        }
        // A name from an import that is not in the vocabulary still draws something.
        #expect(!SymbolVocabulary.systemName(for: "no-such-icon").isEmpty)
    }

    @Test("spacing and type follow one scale")
    func tokens() {
        #expect(LBSpacing.xs < LBSpacing.s && LBSpacing.s < LBSpacing.m && LBSpacing.m < LBSpacing.l && LBSpacing.l < LBSpacing.xl)
        let standard = SidebarMetrics.standard
        #expect(standard.rowPitch == 32)
        // Larger text makes taller rows, so nothing is clipped.
        #expect(SidebarMetrics(scale: 1.5, isCompact: false).rowPitch > standard.rowPitch)
        #expect(standard.favoriteColumns(forWidth: 180) == 3)
        #expect(standard.favoriteColumns(forWidth: 260) == 4)
        #expect(standard.favoriteColumns(forWidth: 480) == 6)
    }

    @Test("with reduced motion nothing slides: movement becomes a short fade")
    func reducedMotion() {
        #expect(LBMotion.move(reduceMotion: true) == .easeOut(duration: LBMotion.quick))
        #expect(LBMotion.move(reduceMotion: false) != LBMotion.move(reduceMotion: true))
    }

    @Test("an action's title reads as done once it has happened")
    @MainActor func pastTense() {
        #expect(ToastCenter.pastTense("Delete Space “Reading”") == "Deleted Space “Reading”")
        #expect(ToastCenter.pastTense("Clear") == "Cleared")
        #expect(ToastCenter.pastTense("Unpin “Mail”") == "Unpinned “Mail”")
        #expect(ToastCenter.pastTense("Something else") == "Something else")
        #expect(ToastCenter.deservesToast("Delete folder"))
        #expect(!ToastCenter.deservesToast("Rename “Mail”"))
    }
}
