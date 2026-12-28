import Foundation

enum Wording {
    static func audioLength(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        guard whole >= 60 else { return localized("\(max(1, whole)) s") }
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return localized("\(minutes) min") }
        let rest = minutes % 60
        guard rest > 0 else { return localized("\(minutes / 60) h") }
        return localized("\(minutes / 60) h \(twoDigits(rest)) min")
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        guard whole >= 60 else { return localized("\(whole) s") }
        return localized("\(whole / 60) min \(twoDigits(whole % 60))")
    }

    static func position(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return whole >= 3600 ? counter(whole) : "\(whole / 60 % 60):\(twoDigits(whole % 60))"
    }

    static func counter(_ seconds: Int) -> String {
        "\(seconds / 3600):\(twoDigits(seconds / 60 % 60)):\(twoDigits(seconds % 60))"
    }

    static func spokenLength(_ seconds: TimeInterval) -> String {
        var style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        style.locale = locale
        return Duration.seconds(Int(seconds)).formatted(style)
    }

    static func clock(_ date: Date) -> String {
        guard locale.language.languageCode == .french else { return time(date) }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return "\(parts.hour ?? 0)\u{00A0}h\u{00A0}\(twoDigits(parts.minute ?? 0))"
    }

    static func size(_ bytes: Int64) -> String {
        guard bytes >= 1_000_000_000 else { return localized("\(megabytes(bytes, digits: 0...0)) MB") }
        let gigabytes = Double(bytes) / 1_000_000_000
        let digits = gigabytes < 10 ? 0...1 : 0...0
        return localized(
            "\(gigabytes.formatted(.number.precision(.fractionLength(digits)).rounded(rule: .down))) GB")
    }

    static func megabytes(_ bytes: Int64, digits: ClosedRange<Int> = 0...1) -> String {
        (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(digits)))
    }

    static func rate(_ rate: Double) -> String {
        "\(rate.formatted(.number.locale(locale)))×"
    }

    static func percent(_ share: Double) -> String {
        min(max(share, 0), 1).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }

    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        return date.formatted(isThisYear ? style : style.year())
    }

    static func dayHeader(
        _ date: Date, now: Date, calendar: Calendar = .current
    ) -> (name: String, date: String?) {
        let day = day(date, now: now, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return (localized("Today"), day) }
        if isYesterday(date, now: now, calendar: calendar) { return (localized("Yesterday"), day) }
        return (capitalized(day), nil)
    }

    static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func uncapitalized(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }

    static func spelledCount(_ count: Int) -> String {
        guard count < 10 else { return count.formatted() }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = locale
        return capitalized(formatter.string(from: count as NSNumber) ?? count.formatted())
    }

    static var locale: Locale {
        Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
    }

    static func shortened(_ name: String) -> String {
        name.count > 44 ? "\(name.prefix(26))…\(name.suffix(14))" : name
    }

    private static func twoDigits(_ number: Int) -> String {
        String(format: "%02d", number)
    }
}
