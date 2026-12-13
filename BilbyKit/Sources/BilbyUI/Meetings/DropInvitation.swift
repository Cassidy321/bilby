import BilbyEngines
import SwiftUI

struct DropInvitation: Equatable {
    let title: String
    let message: String

    init(_ hover: FileHover, engine: Engine?, place: String?) {
        guard hover.canDrop else {
            let isAlone = hover.refused.count == 1
            title = isAlone ? localized("Bilby can’t read this file") : localized("Bilby can’t read these files")
            message =
                isAlone
                ? localized("\(hover.refused.first?.name ?? "") is neither audio nor video.")
                : localized("It needs audio or video files.")
            return
        }
        let count = hover.accepted.count
        let meetings = count > 1 ? localized("\(Wording.spelledCount(count)) meetings, one per file.") : nil
        let ignored: String? =
            switch hover.refused.count {
            case 0: nil
            case 1: localized("\(hover.refused[0].name) will be ignored.")
            default: localized("\(Wording.spelledCount(hover.refused.count)) files will be ignored.")
            }
        let next: String
        if let engine, let place {
            title = localized("Drop to transcribe with \(engine.name)")
            next = localized("The audio will go to \(place).")
        } else {
            title = localized("Drop to import")
            next = localized("You’ll choose the engine that transcribes right after.")
        }
        message = [meetings, next, ignored].compactMap { $0 }.joined(separator: " ")
    }
}

extension MeetingsModel {
    var invitation: DropInvitation? {
        hover.map { hover in
            let engine = engines.defaultEngine
            return DropInvitation(
                hover, engine: engine, place: engine.flatMap(engines.account).map(AudioRoute.place))
        }
    }

    func follow(_ files: [URL]?) -> Bool {
        guard let files, !files.isEmpty else {
            if hover != nil { hover = nil }
            return false
        }
        let hover = FileHover(files)
        self.hover = hover
        Task {
            let measured = await MediaFile.measured(hover.accepted)
            if self.hover == hover { self.hover?.accepted = measured }
        }
        return hover.canDrop
    }
}

struct DropBorder: View {
    let hover: FileHover?

    var body: some View {
        if let hover {
            RoundedRectangle(cornerRadius: Radius.window)
                .strokeBorder(
                    hover.canDrop ? Color(.focus) : Color(.controlBorder), lineWidth: hover.canDrop ? 3 : 2
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
