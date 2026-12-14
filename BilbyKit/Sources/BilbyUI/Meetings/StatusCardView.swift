import AppKit
import SwiftUI

struct StatusCardView: View {
    private enum Part {
        case note
        case action
    }

    let card: StatusCard
    let canAddEngine: Bool
    let perform: (StatusCard.Action) -> Void
    let giveFocusBack: () -> Void
    @FocusState private var buttonIsFocused: Bool

    private var parts: [Part] {
        guard let action = card.action else { return [.note] }
        return action.cancels ? [.action, .note] : [.note, .action]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if !card.bars.isEmpty { ProgressBars(bars: card.bars, share: card.share) }
            ForEach(parts, id: \.self) { part in
                switch part {
                case .note: note
                case .action:
                    if let action = card.action { button(action) }
                }
            }
        }
        .statusCardChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Transcription", bundle: .module))
        .onChange(of: card.action) {
            if buttonIsFocused { giveFocusBack() }
        }
        .onDisappear {
            if buttonIsFocused { giveFocusBack() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if card.isFailure {
                    StatusIcon(badge: .failure)
                } else if card.isWarning {
                    StatusIcon(badge: .warning)
                }
                Text(card.title)
                    .textStyle(.strong)
                    .foregroundStyle(Color(.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let number = card.number {
                Text(number)
                    .textStyle(.body)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text2))
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var note: some View {
        Text(card.note)
            .textStyle(.body)
            .foregroundStyle(Color(.text2))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ action: StatusCard.Action) -> some View {
        Button {
            guard !NSApp.currentEvent.isSecondClick, !NSApp.currentEvent.isKeyRepeat else { return }
            if buttonIsFocused { giveFocusBack() }
            perform(action)
        } label: {
            Text(action.title)
        }
        .buttonStyle(.bilby(action.cancels || card.isWarning ? .normal : .primary))
        .focused($buttonIsFocused)
        .disabled(action == .addEngine && !canAddEngine)
        .padding(.top, Spacing.space1)
    }
}

extension View {
    func statusCardChrome() -> some View {
        padding(.horizontal, 18)
            .padding(.top, 15)
            .padding(.bottom, Spacing.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.bgSunken), in: .rect(cornerRadius: Radius.panel))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.panel)
                    .strokeBorder(Color(.separator))
                    .allowsHitTesting(false)
            }
    }
}
