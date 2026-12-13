import AppKit

struct Turn: Equatable, Sendable {
    let range: NSRange
    let label: String
}

struct TranscriptLayout {
    static let lineHeight: CGFloat = 1.6
    static let passageGap: CGFloat = 16
    static let continuationGap: CGFloat = 6
    static let headGap: CGFloat = 3
    static let voiceGap: CGFloat = 8
    static let measure = 64

    let text: NSAttributedString
    let turns: [Turn]

    static var bodyFont: NSFont { .systemFont(ofSize: 14) }

    static var columnWidth: CGFloat {
        let zero = NSAttributedString(string: "0", attributes: [.font: bodyFont]).size().width
        return (zero * CGFloat(measure)).rounded(.up)
    }

    init(_ passages: [Passage]) {
        let text = NSMutableAttributedString()
        var turns: [Turn] = []
        var turnStart = 0
        var turnLabel: String?
        func closeTurn() {
            guard let label = turnLabel else { return }
            turns.append(Turn(range: NSRange(location: turnStart, length: text.length - turnStart), label: label))
        }
        for (index, passage) in passages.enumerated() {
            let gap: CGFloat = index == 0 ? 0 : passage.continues ? Self.continuationGap : Self.passageGap
            if !passage.continues {
                closeTurn()
                turnStart = text.length
                turnLabel = Self.label(of: passage)
            }
            if passage.hasHead {
                text.append(Self.head(of: passage, gap: gap))
            }
            text.append(Self.body(passage.text, gap: passage.hasHead ? 0 : gap, isLast: index == passages.count - 1))
        }
        closeTurn()
        self.text = text
        self.turns = turns
    }

    private static func label(of passage: Passage) -> String {
        let opening = passage.text.count > 80 ? "\(passage.text.prefix(80))…" : passage.text
        let head = passage.spokenHead
        return head.isEmpty ? opening : localized("\(head): \(opening)")
    }

    private static func head(of passage: Passage, gap: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        style.paragraphSpacing = headGap
        let head = NSMutableAttributedString()
        if let voice = passage.voiceName {
            head.append(
                NSAttributedString(
                    string: voice,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                        .foregroundColor: NSColor(resource: .text),
                    ]))
        }
        if let time = passage.time {
            if head.length > 0 {
                head.append(
                    NSAttributedString(
                        string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 12), .kern: voiceGap - 3]))
            }
            head.append(
                NSAttributedString(
                    string: time,
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                        .foregroundColor: NSColor(resource: .text2),
                    ]))
        }
        head.append(NSAttributedString(string: "\n"))
        head.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: head.length))
        return head
    }

    private static func body(_ text: String, gap: CGFloat, isLast: Bool) -> NSAttributedString {
        let font = bodyFont
        let height = (font.pointSize * lineHeight).rounded()
        let natural = font.ascender - font.descender + font.leading
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.paragraphSpacingBefore = gap
        return NSAttributedString(
            string: isLast ? text : text + "\n",
            attributes: [
                .font: font, .foregroundColor: NSColor(resource: .text), .paragraphStyle: style,
                .baselineOffset: ((height - natural) / 2).rounded(),
            ])
    }
}
