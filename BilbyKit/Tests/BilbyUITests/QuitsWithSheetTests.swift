import AppKit
import SwiftUI
import Testing

@testable import BilbyUI

@MainActor
struct QuitsWithSheetTests {
    @Test func aSheetThatAllowsQuittingDoesNotHoldTheApp() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        #expect(window.preventsApplicationTerminationWhenModal)

        let content = NSHostingView(rootView: Text(verbatim: "Settings").allowsQuitting())
        window.contentView = content
        content.layoutSubtreeIfNeeded()

        #expect(!window.preventsApplicationTerminationWhenModal)
    }
}
