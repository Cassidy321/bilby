import SwiftUI

extension View {
    func allowsQuitting() -> some View {
        background(QuitsWithSheet().accessibilityHidden(true))
    }
}

private struct QuitsWithSheet: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SheetView()
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class SheetView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
}
