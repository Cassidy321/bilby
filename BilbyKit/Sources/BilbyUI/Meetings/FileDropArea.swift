import AppKit
import SwiftUI

struct FileDropArea: NSViewRepresentable {
    let isEnabled: Bool
    let hover: ([URL]?) -> Bool
    let drop: ([URL]) -> Void

    func makeNSView(context: Context) -> FileDropView { FileDropView() }

    func updateNSView(_ view: FileDropView, context: Context) {
        view.isEnabled = isEnabled
        view.hover = hover
        view.drop = drop
    }
}

final class FileDropView: NSView {
    var isEnabled = false
    var hover: ([URL]?) -> Bool = { _ in false }
    var drop: ([URL]) -> Void = { _ in }
    private var operation: NSDragOperation = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        operation = isEnabled && hover(Self.files(of: sender)) ? .copy : []
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { leave() }

    override func draggingEnded(_ sender: any NSDraggingInfo) { leave() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = Self.files(of: sender)
        leave()
        drop(files)
        return true
    }

    private func leave() {
        operation = []
        _ = hover(nil)
    }

    private static func files(of drag: any NSDraggingInfo) -> [URL] {
        drag.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
