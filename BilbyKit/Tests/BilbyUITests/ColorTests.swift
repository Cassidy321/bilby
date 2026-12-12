import AppKit
import Testing

@testable import BilbyUI

struct ColorTests {
    @Test func everyTokenHasAColor() {
        let resources: [ColorResource] = [
            .bg, .bgSidebar, .bgPanel, .bgRaised, .bgSunken, .bgHover, .bgPress, .bgSelected, .selectedLine,
            .selectedIcon, .bgCurrent, .separator, .controlBorder, .text, .text2, .text3, .saffron, .onAccent,
            .accentBorder, .focus, .track, .earFlat, .switchKnob, .shadow, .timeInk, .playingMark, .button, .onButton,
            .knob, .warnBg, .warnInk, .dangerInk, .record, .stop, .onStop,
        ]
        #expect(resources.count == 35)
    }

    @Test(arguments: [
        (ColorResource.bg, false, "FFFFFF100"),
        (.bg, true, "27251F100"),
        (.bgSidebar, false, "F4F3EF100"),
        (.bgSidebar, true, "2E2C26100"),
        (.bgSelected, false, "F4C43030"),
        (.bgSelected, true, "FFF0D710"),
        (.selectedIcon, false, "6B655C100"),
        (.selectedIcon, true, "F4C430100"),
        (.text, false, "23201B100"),
        (.text, true, "F8F5EE100"),
        (.focus, false, "9C7400100"),
        (.focus, true, "F4C430100"),
        (.timeInk, false, "23201B100"),
        (.timeInk, true, "F4C430100"),
        (.playingMark, false, "F4C430100"),
        (.playingMark, true, "0000000"),
        (.saffron, false, "F4C430100"),
    ])
    func tokenValue(resource: ColorResource, dark: Bool, expected: String) {
        #expect(srgb(resource, dark: dark) == expected)
    }

    private func srgb(_ resource: ColorResource, dark: Bool) -> String {
        var result = ""
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let color = NSColor(resource: resource).usingColorSpace(.sRGB) else { return }
            let channels = [color.redComponent, color.greenComponent, color.blueComponent].map {
                Int(($0 * 255).rounded())
            }
            result =
                channels.map { String(format: "%02X", $0) }.joined()
                + String(Int((color.alphaComponent * 100).rounded()))
        }
        return result
    }
}
