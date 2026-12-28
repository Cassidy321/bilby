import AppKit
import SwiftUI
import Testing

@testable import BilbyUI

struct IconTests {
    private static let icons: [ImageResource] = [
        .waveform, .microphone, .microphoneOff, .speaker, .play, .pause, .back5, .forward5, .volume, .volumeLow,
        .volumeOff, .importFile, .copy, .check, .more, .pencil, .retry, .folder, .trash, .sliders, .plus, .minus,
        .close, .lock, .externalLink, .warning, .failure, .update, .chevronsUpDown, .chevronDown, .chevronRight,
        .chevronLeft, .arrowUp, .arrowDown, .list,
    ]

    @Test func everyIconIsListedOnce() {
        #expect(Self.icons.count == 35)
        #expect(Set(Self.icons).count == 35)
    }

    @Test(arguments: icons)
    func isDrawnFromTheCatalogInTheColorOfTheText(icon: ImageResource) throws {
        let image = NSImage(resource: icon)
        #expect(image.isTemplate)
        #expect(image.size == CGSize(width: 24, height: 24))
        #expect(try ink(of: image) > 0)
    }

    @Test(arguments: [IconSize.mark, IconSize.regular, IconSize.large])
    @MainActor
    func takesASquareOfItsSide(side: CGFloat) {
        #expect(size(of: Icon(.trash, side: side)) == CGSize(width: side, height: side))
    }

    @Test(arguments: [StatusBadge.warning, .failure, .testing])
    @MainActor
    func aStatusKeepsTheHeightOfItsLine(badge: StatusBadge) {
        let text = Text(verbatim: "Ég").textStyle(.body)
        let line = HStack(alignment: .firstTextBaseline) {
            StatusIcon(badge: badge)
            text
        }
        #expect(size(of: line).height == size(of: text).height)
    }

    @Test func shipsTheLicenseOfTheIcons() throws {
        let file = try #require(
            Bundle.module.url(forResource: "MingCute", withExtension: "txt", subdirectory: "Licenses"))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("https://github.com/mingcute-design/mingcute-icons"))
        #expect(text.contains("Apache License\n                           Version 2.0, January 2004"))
        #expect(text.contains("END OF TERMS AND CONDITIONS"))
    }

    @MainActor
    private func size(of view: some View) -> CGSize {
        NSHostingView(rootView: view).fittingSize
    }

    private func ink(of image: NSImage) throws -> Int {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 24, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(x: 0, y: 0, width: 24, height: 24))
        return (0..<576).count { (bitmap.colorAt(x: $0 % 24, y: $0 / 24)?.alphaComponent ?? 0) > 0.5 }
    }
}
