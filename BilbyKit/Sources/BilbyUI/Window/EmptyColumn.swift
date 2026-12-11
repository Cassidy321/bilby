import SwiftUI

struct EmptyColumn: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var action: (title: LocalizedStringKey, perform: () -> Void)?

    var body: some View {
        VStack(spacing: Spacing.space1) {
            Text(title, bundle: .module)
                .font(.bilbyRowTitle)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
            Text(message, bundle: .module)
                .font(.bilbyBody)
                .foregroundStyle(Color(.text2))
            if let action {
                Button(action: action.perform) {
                    Text(action.title, bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(.button))
                .padding(.top, Spacing.space3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(Spacing.space4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.bg))
    }
}
