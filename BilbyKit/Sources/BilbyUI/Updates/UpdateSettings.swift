import SwiftUI

struct UpdateSettings: View {
    let updates: UpdateModel
    let isRecording: Bool

    var body: some View {
        TimelineView(.everyMinute) { context in
            let status = UpdateText.status(
                updates.stage, offer: updates.offer, lastCheck: updates.lastCheck, now: context.date)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.space4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Bilby \(updates.installedVersion)")
                        .textStyle(.strong)
                        .monospacedDigit()
                        .foregroundStyle(Color(.text))
                    sentence(status)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let action = status.action {
                    Button {
                        perform(action)
                    } label: {
                        Text(UpdateText.title(of: action))
                    }
                    .buttonStyle(.bilby(size: .small))
                    .disabled(isRecording)
                    .help(isRecording ? Text("Possible after the recording", bundle: .module) : Text(verbatim: ""))
                }
            }
        }
    }

    private func sentence(_ status: UpdateText.Status) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch status.mark {
            case .progress:
                Spinner()
                    .scaleEffect(10 / 12)
                    .frame(width: 10, height: 10)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            case .warning:
                StatusIcon(badge: .warning)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            case .failure:
                StatusIcon(badge: .failure)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            case nil:
                EmptyView()
            }
            Text(status.sentence)
                .textStyle(.small)
                .monospacedDigit()
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func perform(_ action: UpdateText.Action) {
        switch action {
        case .check: updates.check()
        case .installAndRelaunch: updates.installAndRelaunch()
        case .relaunchNow: updates.relaunchNow()
        case .retry: updates.retry()
        }
    }
}
