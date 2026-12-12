import AppKit

enum MenuCommand: Equatable {
    case next
    case previous
    case first
    case last
    case choose
    case dismiss
    case leave
    case jump(to: String)

    init?(characters: String?, modifiers: NSEvent.ModifierFlags, whileTyping: Bool) {
        guard modifiers.isDisjoint(with: [.command, .control, .option]),
            let characters, let scalar = characters.unicodeScalars.first
        else { return nil }
        switch Int(scalar.value) {
        case NSDownArrowFunctionKey: self = .next
        case NSUpArrowFunctionKey: self = .previous
        case NSHomeFunctionKey where !whileTyping: self = .first
        case NSEndFunctionKey where !whileTyping: self = .last
        case NSCarriageReturnCharacter, NSEnterCharacter: self = .choose
        case 0x1B: self = .dismiss
        case NSTabCharacter, NSBackTabCharacter: self = .leave
        case 0x20 where !whileTyping: self = .choose
        default:
            guard !whileTyping, scalar.properties.isAlphabetic || scalar.properties.numericType != nil else {
                return nil
            }
            self = .jump(to: characters)
        }
    }
}

struct MenuNavigator {
    private let titles: [Int: String]
    private let reachable: [Int]
    private let checked: Int?

    init(_ entries: [MenuEntry]) {
        let items = entries.enumerated().compactMap { index, entry in
            entry.item.map { (index: index, item: $0) }
        }
        let enabled = items.filter { $0.item.isEnabled }
        titles = Dictionary(uniqueKeysWithValues: enabled.map { ($0.index, $0.item.title) })
        reachable = enabled.map(\.index)
        checked = enabled.first { $0.item.isChecked }?.index
    }

    var initial: Int? { checked ?? reachable.first }

    func canReach(_ index: Int) -> Bool { titles[index] != nil }

    func destination(of command: MenuCommand, from current: Int?) -> Int? {
        switch command {
        case .first: reachable.first
        case .last: reachable.last
        case .next: step(1, from: current) ?? reachable.first
        case .previous: step(-1, from: current) ?? reachable.last
        case .jump(let text): match(text, after: current) ?? current
        case .choose, .dismiss, .leave: current
        }
    }

    private func step(_ offset: Int, from current: Int?) -> Int? {
        guard let current, let position = reachable.firstIndex(of: current) else { return nil }
        return reachable[(position + offset + reachable.count) % reachable.count]
    }

    private func match(_ text: String, after current: Int?) -> Int? {
        let start = current.flatMap(reachable.firstIndex(of:)).map { $0 + 1 } ?? 0
        let ordered = reachable[start...] + reachable[..<start]
        return ordered.first { index in
            titles[index]?.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
