import AppKit
import Testing

@testable import BilbyUI

@MainActor
@Suite(.serialized)
struct PointerZoneTests {
    private final class Reports {
        var all: [Bool] = []
    }

    private let reports = Reports()
    private let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    private let view: PointerView

    init() {
        view = PointerView { [reports] in reports.all.append($0) }
        window.contentView?.addSubview(view)
        view.show(true)
        view.show(true)
    }

    @Test func aPointerOnlyCountsOnceItMoves() throws {
        view.show(false)
        reports.all = []

        view.mouseEntered(with: try event(.mouseMoved))
        #expect(reports.all.isEmpty)

        view.mouseMoved(with: try event(.mouseMoved))
        #expect(reports.all == [true])
    }

    private func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0))
    }

    @Test func leavingTheWindowLetsThePointerGo() {
        view.removeFromSuperview()
        #expect(reports.all == [true, false])
    }

    @Test func aWindowPutAwayLetsThePointerGo() {
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: NSWindow())
        #expect(reports.all == [true])

        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(reports.all == [true, false])
    }

    @Test func goingToAnotherAppLetsThePointerGo() {
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(reports.all == [true, false])
    }
}
