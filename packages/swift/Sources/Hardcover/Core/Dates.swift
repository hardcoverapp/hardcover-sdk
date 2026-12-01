import Foundation

/// The calendar date (YYYY-MM-DD) at a moment in a time zone. The API stores
/// reader dates as local days, not UTC, whatever the device's locale.
func localDate(_ instant: Date, in timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone

    let day = calendar.dateComponents([.year, .month, .day], from: instant)
    return String(format: "%04d-%02d-%02d", day.year!, day.month!, day.day!)
}
