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
        case .counter: .system(size: 48, weight: .bold, design: .rounded)
        case .title: .system(size: 28, weight: .heavy, design: .rounded)
        case .heading: .system(size: 21, weight: .heavy, design: .rounded)
        case .column: .system(size: 17, weight: .bold, design: .rounded)
        case .sheet: .system(size: 15, weight: .bold, design: .rounded)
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
        case .counter: -0.96
        case .title: -0.7
        case .heading: -0.5
        case .column: -0.34
        case .sheet: -0.22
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
