import Foundation

struct StoryDay: Identifiable {
    let heading: String?
    let rows: ArraySlice<Entry>
    var id: Int { rows.startIndex }

    static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = zone
        return calendar
    }

    // Keep the server's order, including ties and the open story retained across refreshes.
    static func groups(_ entries: [Entry], chronological: Bool, calendar: Calendar, now: Date) -> [StoryDay] {
        guard chronological else { return [StoryDay(heading: nil, rows: entries[...])] }
        var groups: [StoryDay] = []
        var start = entries.startIndex
        while start < entries.endIndex {
            let date = entries[start].date
            var end = start + 1
            if let day = calendar.dateInterval(of: .day, for: date) {
                while end < entries.endIndex, (day.start..<day.end).contains(entries[end].date) {
                    end += 1
                }
            }
            let label = heading(date, now: now, calendar: calendar)
            groups.append(StoryDay(heading: label, rows: entries[start..<end]))
            start = end
        }
        return groups
    }

    static func heading(_ date: Date, now: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        switch calendar.dateComponents([.day], from: start, to: today).day ?? -1 {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2...6: return calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
        default:
            let year = calendar.component(.year, from: date)
            let month = calendar.monthSymbols[calendar.component(.month, from: date) - 1]
            let label = "\(calendar.component(.day, from: date)) \(month)"
            return year == calendar.component(.year, from: now) ? label : "\(label) \(year)"
        }
    }
}
