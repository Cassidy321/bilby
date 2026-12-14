import Foundation

public enum RecentlyDeleted {
    public static let keptDays = 30

    public static func daysSince(_ deletedAt: Date, now: Date, calendar: Calendar = .current) -> Int {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: deletedAt), to: calendar.startOfDay(for: now)
        ).day
        return max(0, days ?? 0)
    }

    public static func daysLeft(_ deletedAt: Date, now: Date, calendar: Calendar = .current) -> Int {
        max(0, keptDays - daysSince(deletedAt, now: now, calendar: calendar))
    }

    public static func isExpired(_ deletedAt: Date, now: Date, calendar: Calendar = .current) -> Bool {
        daysSince(deletedAt, now: now, calendar: calendar) > keptDays
    }

    public static func lastDay(_ deletedAt: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: keptDays, to: calendar.startOfDay(for: deletedAt)) ?? deletedAt
    }
}
