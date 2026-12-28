import SwiftUI

struct Icon: View {
    private let image: ImageResource
    private let side: CGFloat

    init(_ image: ImageResource, side: CGFloat) {
        self.image = image
        self.side = side
    }

    var body: some View {
        Image(image)
            .resizable()
            .frame(width: side, height: side)
            .centeredOnCapitals()
            .accessibilityHidden(true)
    }
}

extension View {
    func centeredOnCapitals() -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + IconSize.aboveBaseline }
    }
}
