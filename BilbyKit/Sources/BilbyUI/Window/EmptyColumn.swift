import SwiftUI

struct EmptyColumn: View {
    let title: Text
    let message: Text
    var action: (title: LocalizedStringKey, perform: () -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            title
                .textStyle(.column)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
            message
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
