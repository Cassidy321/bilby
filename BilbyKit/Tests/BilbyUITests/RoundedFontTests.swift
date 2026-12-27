import AppKit
import SwiftUI
import Testing

@testable import BilbyUI

struct RoundedFontTests {
    @Test(arguments: RoundedFont.allCases)
    func isRegisteredUnderTheNameOfItsFile(face: RoundedFont) throws {
        #expect(RoundedFont.registered.contains(face))
        let file = try #require(Bundle.module.url(forResource: face.rawValue, withExtension: "ttf"))
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [NSFontDescriptor]
        #expect(descriptors?.map(\.postscriptName) == [face.rawValue])
        #expect(face.font(size: 13).fontName == face.rawValue)
        #expect(face.font(size: 13).familyName == "Bilby Rounded")
    }

    @Test(arguments: [11.5, 13, 16, 19, 25])
    @MainActor
    func takesTheLineHeightOfTheSystemFont(size: CGFloat) {
        for face in RoundedFont.allCases {
            let rounded = Font(face.font(size: size) as CTFont)
            #expect(height(of: rounded) == height(of: .system(size: size, weight: .bold)))
        }
    }

    @MainActor
    private func height(of font: Font) -> CGFloat {
        NSHostingView(rootView: Text(verbatim: "Ég").font(font)).fittingSize.height
    }

    @Test(arguments: [
        "Réunion d’été à Łódź, 12 €", "Re\u{301}union d’e\u{301}te\u{301}", "« Œuvre » – Žižek — A\u{30A}ngström",
        "11:47",
    ])
    func drawsLatinText(text: String) {
        for face in RoundedFont.allCases {
            #expect(fonts(drawing: text, with: face) == [face.rawValue])
        }
    }

    @Test(arguments: ["…", "Встреча", "Συνάντηση", "ệ"])
    func leavesTheRestToTheSystemFont(text: String) {
        for face in RoundedFont.allCases {
            let fonts = fonts(drawing: text, with: face)
            #expect(!fonts.isEmpty && fonts.allSatisfy { $0.hasPrefix(".SF") }, "\(fonts)")
        }
    }

    @Test(arguments: RoundedFont.allCases)
    func fallsBackToTheSystemFontWhenMissing(face: RoundedFont) {
        #expect(RoundedFont.register(from: .main).isEmpty)
        let system = NSFont.systemFont(ofSize: 13, weight: face == .bold ? .bold : .medium)
        #expect(face.font(size: 13, registered: []) == system)
    }

    @Test
    func registersTwiceWithoutFailing() {
        #expect(RoundedFont.register(from: .module) == Set(RoundedFont.allCases))
    }

    @Test
    func shipsItsLicense() throws {
        let file = try #require(
            Bundle.module.url(forResource: "BilbyRounded", withExtension: "txt", subdirectory: "Licenses"))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("Copyright 2016 The Rounded M+ Project Authors."))
        #expect(text.contains("SIL OPEN FONT LICENSE Version 1.1"))
        #expect(text.contains("M+ FONT LICENSE"))
    }

    private func fonts(drawing text: String, with face: RoundedFont) -> Set<String> {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: face.font(size: 13)]))
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return Set(
            runs.compactMap { run in
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any]
                return (attributes?[.font] as? NSFont)?.fontName
            })
    }
}
