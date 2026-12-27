import SwiftUI

enum TextStyle {
    case counter
    case title
    case heading
    case column
    case sheet
    case read
    case body
    case control
    case strong
    case small
    case smallStrong

    var font: Font {
        switch self {
        case .counter: .system(size: 60, weight: .semibold, design: .rounded)
        case .title: .system(size: 25, weight: .bold)
        case .heading: .system(size: 19, weight: .bold)
        case .column: .system(size: 16, weight: .bold)
        case .sheet: .system(size: 16, weight: .bold)
        case .read: .system(size: 14)
        case .body: .system(size: 13)
        case .control: .system(size: 13, weight: .medium)
        case .strong: .system(size: 13, weight: .semibold)
        case .small: .system(size: 11.5)
        case .smallStrong: .system(size: 11.5, weight: .semibold)
        }
    }

    var tracking: CGFloat {
        switch self {
        case .counter: -0.9
        case .title: -0.3
        case .heading: -0.23
        case .column: -0.19
        case .sheet: -0.19
        default: 0
        }
    }
}

extension View {
    func textStyle(_ style: TextStyle) -> some View {
        font(style.font).tracking(style.tracking)
    }
}

extension Image {
    func icon(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight)).imageScale(.medium)
    }
}
