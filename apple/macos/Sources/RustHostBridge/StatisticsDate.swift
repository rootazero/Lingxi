import Foundation

public struct StatisticsDate: Equatable, Sendable {
    public let today: UInt32
    public let rollingWeekStart: UInt32
    public let currentWeekStart: UInt32
    public static func now(calendar original: Calendar = Calendar(identifier: .gregorian), date: Date = Date()) -> StatisticsDate {
        var calendar = original
        calendar.firstWeekday = 2
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let day = UInt32(c.year! * 10000 + c.month! * 100 + c.day!)
        let start = calendar.startOfDay(for: date)
        let rolling = calendar.date(byAdding: .day, value: -6, to: start)!
        let weekday = calendar.component(.weekday, from: start)
        let mondayOffset = (weekday + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -mondayOffset, to: start)!
        func key(_ d: Date) -> UInt32 { let x = calendar.dateComponents([.year,.month,.day], from: d); return UInt32(x.year! * 10000 + x.month! * 100 + x.day!) }
        return StatisticsDate(today: day, rollingWeekStart: key(rolling), currentWeekStart: key(monday))
    }
}
