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
    @FocusState private var focusedAction: StatusCard.Action?

    private var parts: [Part] {
        guard let action = card.action else { return [.note] }
        return action.cancels ? [.action, .note] : [.note, .action]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if !card.bars.isEmpty { ProgressBars(bars: card.bars, share: card.share) }
            if !card.tracks.isEmpty { TrackProgressBars(tracks: card.tracks) }
            ForEach(parts, id: \.self) { part in
                switch part {
                case .note: note
                case .action: buttons
                }
            }
        }
        .statusCardChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Transcription", bundle: .module))
        .onChange(of: card.actions) {
            if focusedAction != nil { giveFocusBack() }
        }
        .onDisappear {
            if focusedAction != nil { giveFocusBack() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space4) {
            CardTitle(badge: card.badge, title: card.title)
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
        VStack(alignment: .leading, spacing: 3) {
            if let quote = card.quote {
                Text(quote)
                    .foregroundStyle(Color(.text))
                    .textSelection(.enabled)
            }
            Text(card.note)
                .foregroundStyle(Color(.text2))
        }
        .textStyle(.body)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: Spacing.space2) {
            if let action = card.action {
                button(action, style: action.cancels || card.isWarning ? .normal : .primary)
            }
            if let secondary = card.secondary {
                button(secondary, style: .normal)
            }
        }
        .padding(.top, Spacing.space1)
    }

    private func button(_ action: StatusCard.Action, style: BilbyButtonStyle.Kind) -> some View {
        Button {
            guard !NSApp.currentEvent.isSecondClick, !NSApp.currentEvent.isKeyRepeat else { return }
            if focusedAction != nil { giveFocusBack() }
            perform(action)
        } label: {
            Text(action.title)
        }
        .buttonStyle(.bilby(style))
        .focused($focusedAction, equals: action)
        .disabled(action == .addEngine && !canAddEngine)
    }
}

struct CardTitle: View {
    let badge: StatusBadge?
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space2) {
            if let badge { StatusIcon(badge: badge) }
            Text(title)
                .textStyle(.strong)
                .monospacedDigit()
                .foregroundStyle(Color(.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

extension View {
    func statusCardChrome() -> some View {
        padding(.horizontal, 18)
            .padding(.top, 15)
            .padding(.bottom, Spacing.space4)
            .frame(maxWidth: CardSize.maxWidth, alignment: .leading)
            .background(Color(.bgSunken), in: .rect(cornerRadius: Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card)
                    .strokeBorder(Color(.separator))
                    .allowsHitTesting(false)
            }
    }
}
