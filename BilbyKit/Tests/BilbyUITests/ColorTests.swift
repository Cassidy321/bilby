import AppKit
import Testing

@testable import BilbyUI

struct ColorTests {
    @Test func everyTokenHasAColor() {
        let resources: [ColorResource] = [
            .bg, .bgSidebar, .bgHover, .bgSelected, .bgCurrent, .separator, .controlBorder, .text, .text2, .text3,
            .saffron, .onAccent, .timeInk, .playingMark, .accentControl, .button, .onButton, .knob, .warnBg,
            .dangerInk, .record, .stop, .onStop, .statusOk,
        ]
        #expect(resources.count == 24)
    }

    @Test(arguments: [
        (ColorResource.bg, false, "FFFFFF100"),
        (.bg, true, "1E1E1E100"),
        (.text, false, "00000085"),
        (.timeInk, false, "00000085"),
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
