import AppKit
import SwiftUI

struct UpdateLine: View {
    let updates: UpdateModel
    let offer: UpdateOffer
    let text: String
    @State private var menu = MenuPresenter()

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 9) {
                lead
                    .frame(width: IconSize.slot, height: IconSize.slot)
                Text(text)
                    .textStyle(.strong)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .icon(IconSize.chevron, weight: .medium)
                    .foregroundStyle(Color(.text3))
                    .frame(width: IconSize.small)
            }
        }
        .buttonStyle(HoverButtonStyle(height: ControlHeight.engineButton, padding: 10, isOpen: menu.isOpen))
        .menuAnchor(menu)
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            showMenu()
            return .handled
        }
        .accessibilityLabel(offer.isSecurityFix ? "\(text), \(UpdateText.heading(offer))" : text)
        .accessibilityHint(Text("Opens a list of choices", bundle: .module))
    }

    @ViewBuilder
    private var lead: some View {
        switch updates.stage {
        case .downloading, .verifying:
            Spinner()
        case .failed:
            StatusIcon(badge: .failure)
        default:
            if offer.isSecurityFix {
                StatusIcon(badge: .warning)
            } else {
                Image(systemName: "arrow.down.circle.fill")
                    .icon(IconSize.regular)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color(.onAccent), Color(.saffron))
                    .accessibilityHidden(true)
            }
        }
    }

    private func showMenu() {
        menu.open(
            UpdateMenu.entries(updates) { NSWorkspace.shared.open($0) }, label: localized("Update"),
            placement: .engineButton, showsIconSlot: false)
    }
}

@MainActor
enum UpdateMenu {
    static func entries(_ updates: UpdateModel, open: @escaping @MainActor (URL) -> Void) -> [MenuEntry] {
        guard let offer = updates.offer else { return [] }
        let whatsNew = offer.notes.map { url in
            MenuEntry.item(MenuItem(title: UpdateText.whatsNew(offer)) { open(url) })
        }
        let install = MenuEntry.item(
            MenuItem(title: localized("Install and Relaunch")) { updates.installAndRelaunch() })
        let onQuit = MenuEntry.item(MenuItem(title: localized("Install on Quit")) { updates.installOnQuit() })
        let heading = MenuEntry.header(UpdateText.heading(offer))
        switch updates.stage {
        case .available, .ready:
            return [heading, install, onQuit] + (whatsNew.map { [.separator, $0] } ?? [])
        case .downloading:
            let cancel = MenuEntry.item(MenuItem(title: localized("Cancel")) { updates.cancel() })
            return [heading, cancel] + (whatsNew.map { [.separator, $0] } ?? [])
        case .verifying:
            return [heading] + (whatsNew.map { [$0] } ?? [])
        case .failed(let problem):
            let retry = MenuEntry.item(MenuItem(title: localized("Try Again")) { updates.retry() })
            let report = updates.problemReport.map { url in
                MenuEntry.item(MenuItem(title: localized("Report the Problem ↗")) { open(url) })
            }
            let link = problem == .signature ? report : whatsNew
            return [.header(UpdateText.reason(problem)), retry] + (link.map { [$0] } ?? [])
        case .idle, .checking, .upToDate, .cantCheck, .installsOnQuit:
            return []
        }
    }
}
