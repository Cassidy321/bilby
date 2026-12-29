import SwiftUI

extension EnvironmentValues {
    @Entry var selectionListIsFocused = false
}

struct SelectionList<ID: Hashable, Content: View>: View {
    let label: String
    let ids: [ID]
    @Binding var selection: ID?
    let spoken: (ID) -> String
    var delete: (() -> Void)?
    var focusRequests = 0
    var reportsFocus = Binding.constant(false)
    @ViewBuilder let content: Content
    @FocusState private var isFocused: Bool

    var body: some View {
        content
            .environment(\.selectionListIsFocused, isFocused)
            .contentShape(.rect)
            .focusable(!ids.isEmpty, interactions: .edit)
            .focused($isFocused)
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onChange(of: focusRequests) { isFocused = true }
            .onChange(of: isFocused) { _, isFocused in reportsFocus.wrappedValue = isFocused }
            .onMoveCommand { direction in
                guard let next = SelectionMove.neighbor(of: selection, in: ids, direction: direction) else { return }
                selection = next
                VoiceOver.say(spoken(next))
            }
            .onDeleteCommand(perform: delete)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }
}

enum SelectionMove {
    static func neighbor<ID: Hashable>(of current: ID?, in ids: [ID], direction: MoveCommandDirection) -> ID? {
        let offset: Int
        switch direction {
        case .up: offset = -1
        case .down: offset = 1
        default: return nil
        }
        guard let current, let index = ids.firstIndex(of: current) else {
            return offset > 0 ? ids.first : ids.last
        }
        let next = min(max(index + offset, 0), ids.count - 1)
        return next == index ? nil : ids[next]
    }
}

struct SelectableRow<Content: View>: View {
    let isSelected: Bool
    var radius = Radius.row
    let select: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @Environment(\.selectionListIsFocused) private var listIsFocused

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered && !isSelected ? Color(.bgHover) : .clear, in: .rect(cornerRadius: radius))
            .selectionFill(isSelected ? .bgSelected : nil, radius: radius)
            .contentShape(.rect)
            .focusRing(listIsFocused && isSelected, radius: radius, offset: 0)
            .onHover { isHovered = $0 }
            .onTapGesture(perform: select)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
    }
}

extension View {
    func selectionFill(_ fill: ColorResource?, radius: CGFloat) -> some View {
        background {
            if let fill {
                let shape = RoundedRectangle(cornerRadius: radius)
                shape.fill(Color(fill))
                shape.strokeBorder(Color(.selectedBorder))
            }
        }
    }
}

struct SectionRow: View {
    let title: String
    let icon: ImageResource
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        SelectableRow(isSelected: isSelected, select: select) {
            HStack(spacing: 9) {
                Icon(icon, side: IconSize.section)
                    .foregroundStyle(isSelected ? Color(.text) : Color(.text2))
                    .frame(width: IconSize.slot)
                Text(title)
                    .textStyle(.control)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: ControlHeight.row)
        }
    }
}
