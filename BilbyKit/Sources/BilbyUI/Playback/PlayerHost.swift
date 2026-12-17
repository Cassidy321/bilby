import AppKit
import SwiftUI

final class PlayerHost: NSHostingView<AnyView> {
    nonisolated private static let space = "player"
    private var bar = CGRect.zero

    convenience init() {
        self.init(rootView: AnyView(EmptyView()))
        sizingOptions = []
        safeAreaRegions = []
    }

    func show(_ player: some View) {
        rootView = AnyView(
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    stops: [.init(color: Color(.bg).opacity(0), location: 0), .init(color: Color(.bg), location: 0.6)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: PlayerSize.fade)
                player
                    .frame(maxWidth: PlayerSize.maxWidth)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(Self.space))
                    } action: { [weak self] in
                        self?.bar = $0
                    }
                    .padding(.horizontal, PlayerSize.side)
                    .padding(.bottom, PlayerSize.bottom)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .coordinateSpace(.named(Self.space)))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bar.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
    }
}
