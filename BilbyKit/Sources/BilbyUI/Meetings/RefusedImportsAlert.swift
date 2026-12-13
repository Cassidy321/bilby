import BilbyStorage
import SwiftUI

struct RefusalText: Equatable {
    let title: String
    let message: String

    init(_ refused: [RefusedImport]) {
        guard refused.count == 1, let only = refused.first else {
            title = localized("\(refused.count) files were not imported")
            message =
                refused.prefix(Self.shown).map { "\($0.fileName) : \(Self.reason($0.failure))" }
                .joined(separator: "\n") + (refused.count > Self.shown ? "\n…" : "")
            return
        }
        switch only.failure {
        case .noSound:
            title = localized("“\(only.fileName)” has no sound")
            message = localized("Bilby only keeps the sound. Nothing was imported.")
        case .unreadable:
            title = localized("Bilby can’t read “\(only.fileName)”")
            message = localized("The file may be damaged, or in a format your Mac can’t open. Nothing was imported.")
        case .notSaved:
            title = localized("Bilby couldn’t keep “\(only.fileName)”")
            message = localized("Your Mac may be short of space. Nothing was imported.")
        }
    }

    private static let shown = 8

    private static func reason(_ failure: ImportFailure) -> String {
        switch failure {
        case .noSound: localized("no sound")
        case .unreadable: localized("unreadable")
        case .notSaved: localized("could not be saved")
        }
    }
}

extension View {
    func refusedImportsAlert(_ meetings: MeetingsModel, isActive: Bool) -> some View {
        modifier(RefusedImportsAlert(meetings: meetings, isActive: isActive))
    }
}

private struct RefusedImportsAlert: ViewModifier {
    let meetings: MeetingsModel
    let isActive: Bool
    @State private var shown: [RefusedImport] = []

    func body(content: Content) -> some View {
        let text = RefusalText(shown)
        content
            .alert(
                text.title,
                isPresented: Binding {
                    isActive && !shown.isEmpty
                } set: { isPresented in
                    if !isPresented { dismiss() }
                }
            ) {
                Button {
                } label: {
                    Text("OK", bundle: .module)
                }
            } message: {
                Text(text.message)
            }
            .onChange(of: meetings.refusedImports, initial: true) { _, refused in
                if shown.isEmpty { shown = refused }
            }
    }

    private func dismiss() {
        meetings.dismissRefusedImports(shown)
        shown = []
    }
}
