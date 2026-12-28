import CoreGraphics

struct MenuLayout: Equatable {
    static let padding: CGFloat = 5

    let height: CGFloat
    private let spans: [Range<CGFloat>]

    init(_ entries: [MenuEntry]) {
        var top = Self.padding
        spans = entries.map { entry in
            let start = top
            top += Self.height(of: entry)
            return start..<top
        }
        height = top + Self.padding
    }

    static func height(of entry: MenuEntry) -> CGFloat {
        switch entry {
        case .header: 25
        case .separator: 11
        case .item: 27
        }
    }

    func frame(of index: Int, width: CGFloat) -> CGRect {
        let span = spans[index]
        return CGRect(
            x: Self.padding, y: span.lowerBound, width: width - Self.padding * 2,
            height: span.upperBound - span.lowerBound)
    }

    func index(at y: CGFloat) -> Int? {
        spans.firstIndex { $0.contains(y) }
    }
}

enum MenuEdge {
    case above
    case below
}

struct MenuPlacement {
    var edge: MenuEdge
    var gap: CGFloat
    var minWidth: CGFloat = 0
    var fitsContent = false
    var endsAtAnchor = false

    static let field = MenuPlacement(edge: .below, gap: 4, minWidth: 180)
    static let engineButton = MenuPlacement(edge: .above, gap: 6)
    static let speedButton = MenuPlacement(
        edge: .above, gap: 6 + (PlayerSize.height - PlayerSize.outlinedButton) / 2, minWidth: 96)
    static let volumeButton = MenuPlacement(
        edge: .above, gap: 6 + (PlayerSize.height - PlayerSize.button) / 2)
    static let actionsButton = MenuPlacement(edge: .below, gap: 4, fitsContent: true, endsAtAnchor: true)
    static let readerPanel = MenuPlacement(edge: .below, gap: 5, fitsContent: true)

    func frame(anchor: CGRect, contentHeight: CGFloat, contentWidth: CGFloat = 0, screen: CGRect) -> CGRect {
        let roomAbove = screen.maxY - anchor.maxY - gap
        let roomBelow = anchor.minY - gap - screen.minY
        let preferred = edge == .above ? roomAbove : roomBelow
        let other = edge == .above ? roomBelow : roomAbove
        let flips = contentHeight > preferred && other > preferred
        let opensAbove = (edge == .above) != flips
        let height = min(contentHeight, max(0, flips ? other : preferred))
        let width = min(max(anchor.width, minWidth, contentWidth), screen.width)
        let left = endsAtAnchor ? anchor.maxX - width : anchor.minX
        return CGRect(
            x: min(max(left, screen.minX), screen.maxX - width),
            y: opensAbove ? anchor.maxY + gap : anchor.minY - gap - height,
            width: width, height: height)
    }
}
