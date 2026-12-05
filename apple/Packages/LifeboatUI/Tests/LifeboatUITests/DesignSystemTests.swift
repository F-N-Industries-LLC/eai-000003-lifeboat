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
}
