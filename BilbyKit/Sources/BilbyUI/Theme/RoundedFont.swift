import AppKit
import CoreText
import SwiftUI
import os

enum RoundedFont: String, CaseIterable {
    case medium = "BilbyRounded-Medium"
    case bold = "BilbyRounded-Bold"

    static let title = bold.swiftUI(size: 25)
    static let heading = bold.swiftUI(size: 19)
    static let column = bold.swiftUI(size: 16)
    static let control = medium.swiftUI(size: 13)
    static let strong = bold.swiftUI(size: 13)
    static let smallControl = medium.swiftUI(size: 11.5)
    static let smallStrong = bold.swiftUI(size: 11.5)

    static let registered = register(from: .module)
    private static let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "fonts")

    static func register(from bundle: Bundle) -> Set<RoundedFont> {
        Set(allCases.filter { $0.register(from: bundle) })
    }

    func font(size: CGFloat, registered: Set<RoundedFont> = Self.registered) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        guard registered.contains(self) else { return system }
        let descriptor = NSFontDescriptor(fontAttributes: [
            .name: rawValue, .cascadeList: [system.fontDescriptor],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    private var weight: NSFont.Weight {
        switch self {
        case .medium: .medium
        case .bold: .bold
        }
    }

    private func swiftUI(size: CGFloat) -> Font {
        Font(font(size: size) as CTFont)
    }

    private func register(from bundle: Bundle) -> Bool {
        guard let file = bundle.url(forResource: rawValue, withExtension: "ttf") else {
            Self.logger.error("\(rawValue, privacy: .public) is missing from the app")
            return false
        }
        var error: Unmanaged<CFError>?
        guard !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else { return true }
        let problem = error?.takeRetainedValue()
        if problem.map(CFErrorGetCode) == CTFontManagerError.alreadyRegistered.rawValue { return true }
        let reason = problem?.localizedDescription ?? "unknown error"
        Self.logger.error("\(rawValue, privacy: .public) couldn’t be registered: \(reason, privacy: .public)")
        return false
    }
}
