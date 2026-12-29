import SwiftUI

struct EmptyColumn: View {
    let title: Text
    let message: Text

    var body: some View {
        VStack(spacing: 6) {
            title
                .textStyle(.column)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
            message
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 312)
        .padding(Spacing.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
