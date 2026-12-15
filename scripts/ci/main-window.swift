import CoreGraphics
import Foundation

let narrowestMainWindow = 600.0

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    print("usage: main-window.swift pid")
    exit(2)
}

let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let sizes = listed.compactMap { window -> CGSize? in
    guard window[kCGWindowOwnerPID as String] as? Int == pid,
        window[kCGWindowLayer as String] as? Int == 0,
        let bounds = window[kCGWindowBounds as String] as? [String: Double],
        let width = bounds["Width"], let height = bounds["Height"]
    else { return nil }
    return CGSize(width: width, height: height)
}

for size in sizes {
    print("window on screen: \(Int(size.width)) x \(Int(size.height))")
}
exit(sizes.contains { $0.width >= narrowestMainWindow } ? 0 : 1)
