import AppKit
import SwiftUI

struct EngineTextView: View {
    let engine: String
    let text: String
    let canRestore: Bool
    let note: String?
    let restore: () -> Void
    let resized: (CGFloat) -> Void

    static var duringTranscription: String {
        localized("Can’t restore this text while the meeting is being transcribed again.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: ReaderSize.engineTitleGap) {
                Text("Text transcribed by \(engine)", bundle: .module)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text2))
                passage
            }
            .accessibilityElement(children: .combine)
            if canRestore {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: restore) {
                        HStack(spacing: 6) {
                            Text("Restore This Text", bundle: .module)
                            Text(verbatim: "↩")
                                .foregroundStyle(Color(.text3))
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.bilby(size: .small))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, ReaderSize.engineFootGap)
            } else if let note {
                Text(note)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text2))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, ReaderSize.engineFootGap)
            }
        }
        .padding(Spacing.space3)
        .frame(width: ReaderSize.panel, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background { MenuBackground(radius: Radius.panel) }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            resized($0)
        }
    }

    @ViewBuilder private var passage: some View {
        let shown = Text(verbatim: text)
            .textStyle(.body)
            .lineSpacing(ReaderSize.engineTextLeading)
            .foregroundStyle(Color(.text))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if Self.isLong(text) {
            ScrollView { shown }
                .frame(height: ReaderSize.engineTextHeight)
        } else {
            shown
        }
    }

    static func isLong(_ text: String) -> Bool {
        textHeight(of: text) > ReaderSize.engineTextHeight
    }

    static func height(of text: String) -> CGFloat {
        Spacing.space3 * 2 + ReaderSize.engineTitleHeight + ReaderSize.engineTitleGap
            + min(textHeight(of: text), ReaderSize.engineTextHeight) + ReaderSize.engineFootGap
            + ControlHeight.small
    }

    private static func textHeight(of text: String) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = ReaderSize.engineTextLeading
        return (text as NSString).boundingRect(
            with: CGSize(width: ReaderSize.panel - Spacing.space3 * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: style]
        ).height
    }
}
