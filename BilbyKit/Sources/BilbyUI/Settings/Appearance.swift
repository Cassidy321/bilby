import AppKit
import SwiftUI

enum Appearance: String, CaseIterable, Identifiable {
    case automatic
    case light
    case dark

    static let storageKey = "appearance"

    var id: Self { self }

    var appKit: NSAppearance? {
        switch self {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var caption: LocalizedStringKey {
        switch self {
        case .automatic: "Follows your Mac's appearance: Light or Dark."
        case .light: "Bilby stays light, whatever your Mac's setting."
        case .dark: "Bilby stays dark, whatever your Mac's setting."
        }
    }
}
