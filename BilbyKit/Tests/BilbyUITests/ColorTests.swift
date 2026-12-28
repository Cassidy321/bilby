import AppKit
import Testing

@testable import BilbyUI

struct ColorTests {
    private static let tokens = [
        (ColorResource.bg, "FFFFFF", "161615"),
        (.bgList, "FAFAF9", "1A1A19"),
        (.bgSidebar, "F1F1EF", "1E1E1D"),
        (.bgPanel, "FFFFFF", "242423"),
        (.bgRaised, "FFFFFF", "2D2D2B"),
        (.bgSunken, "F3F3F1", "0F0F0E"),
        (.bgHover, "1A1A18@4.5", "F2F1EE@5"),
        (.bgPress, "1A1A18@10", "F2F1EE@11"),
        (.bgSelected, "1A1A18@7.5", "F2F1EE@8.5"),
        (.bgCurrent, "F4C430@36", "F4C430@20"),
        (.separator, "1A1A18@9", "F2F1EE@8"),
        (.controlBorder, "1A1A18@17", "F2F1EE@15"),
        (.text, "1A1A18", "F2F1EE"),
        (.text2, "5C5B56", "A7A59F"),
        (.text3, "6E6D67", "8D8B85"),
        (.button, "1A1A18", "F2F1EE"),
        (.onButton, "FFFFFF", "161615"),
        (.saffron, "F4C430", "F4C430"),
        (.onAccent, "1A1A18", "1A1A18"),
        (.focus, "A67A00", "F4C430"),
        (.track, "1A1A18@16", "F2F1EE@18"),
        (.switchKnob, "FFFFFF", "FFFFFF"),
        (.shadow, "000000@10", "000000@35"),
        (.warnBg, "C48A00@11", "E9B44C@10"),
        (.warnInk, "8A5A00", "E9B44C"),
        (.dangerInk, "B3261E", "FF8A80"),
        (.record, "FF383C", "FF383C"),
        (.stop, "D70015", "D70015"),
        (.onStop, "FFFFFF", "FFFFFF"),
        (.stage, "141413", "0E0E0D"),
        (.stageRaised, "201F1D", "1A1A18"),
        (.onStage, "F2F1EE", "F2F1EE"),
        (.onStage2, "A7A59F", "A7A59F"),
        (.stageSeparator, "F2F1EE@11", "F2F1EE@11"),
        (.stageControl, "F2F1EE@7", "F2F1EE@7"),
        (.waveCall, "B4B2AD", "B4B2AD"),
        (.stageWarn, "E9B44C", "E9B44C"),
        (.stageDanger, "FF8A80", "FF8A80"),
        (.selectedLine, "B08000@35", "F4C430@55"),
        (.accentBorder, "785500@35", "785500@35"),
        (.earFlat, "3C2D14@30", "FFF0D7@28"),
    ]

    @Test func everyTokenHasAColor() {
        #expect(Self.tokens.count == 41)
    }

    @Test(arguments: tokens)
    func tokenValue(resource: ColorResource, light: String, dark: String) {
        #expect(srgb(NSColor(resource: resource), in: .aqua) == light)
        #expect(srgb(NSColor(resource: resource), in: .darkAqua) == dark)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func playerLinesStandOutOnTheStage(appearance: NSAppearance.Name) {
        #expect(srgb(.playerTrack, in: appearance) == "F2F1EE@20")
        #expect(srgb(.playerOutline, in: appearance) == "F2F1EE@22")
    }

    private func srgb(_ color: NSColor, in appearance: NSAppearance.Name) -> String {
        var result = ""
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            guard let color = color.usingColorSpace(.sRGB) else { return }
            let hex = [color.redComponent, color.greenComponent, color.blueComponent]
                .map { String(format: "%02X", Int(($0 * 255).rounded())) }
                .joined()
            let opacity = (color.alphaComponent * 1000).rounded() / 10
            result = opacity == 100 ? hex : hex + "@" + String(format: "%g", opacity)
        }
        return result
    }
}
