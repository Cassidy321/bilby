import SwiftUI

struct EmptyColumn: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: Spacing.space1) {
            Text(title, bundle: .module)
                .font(.bilbyRowTitle)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
            Text(message, bundle: .module)
                .font(.bilbyBody)
                .foregroundStyle(Color(.text2))
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .frame(maxWidth: 360)
        .padding(Spacing.space4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.bg))
    }
}
