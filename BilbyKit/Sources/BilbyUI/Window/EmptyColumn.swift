import SwiftUI

struct EmptyColumn: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var action: (title: LocalizedStringKey, perform: () -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            Text(title, bundle: .module)
                .textStyle(.column)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
            Text(message, bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
            if let action {
                Button(action: action.perform) {
                    Text(action.title, bundle: .module)
                }
                .buttonStyle(.bilby(.primary))
                .padding(.top, Spacing.space3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 312)
        .padding(Spacing.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
