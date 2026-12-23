import Foundation

enum CalendarMode: String, CaseIterable {
  case day = "timeGridDay", week = "timeGridWeek", month = "dayGridMonth"
  var label: String {
    switch self { case .day: "日"; case .week: "周"; case .month: "月" }
  }
}

struct CalendarPeriod {
  var date: TodoDay
  var mode: CalendarMode
  static var weekdays: [String] {
    NativeLanguage.current == "en" ? ["Sun","Mon","Tue","Wed","Thu","Fri","Sat"] : ["周日","周一","周二","周三","周四","周五","周六"]
  }
  static let months = ["January","February","March","April","May","June","July","August","September","October","November","December"]
  static func monthTitle(_ day: TodoDay) -> String {
    NativeLanguage.current == "en" ? "\(months[day.month-1]) \(day.year)" : "\(day.year)年\(day.month)月"
  }
  static func dateTitle(_ day: TodoDay) -> String {
    NativeLanguage.current == "en" ? "\(months[day.month-1].prefix(3)) \(day.day), \(day.year)" : "\(day.year)年\(day.month)月\(day.day)日"
  }
  var days: [TodoDay] {
    let start: TodoDay, end: TodoDay
    switch mode {
    case .day: return [date]
    case .week:
      start = date.adding(days: -((date.weekday + 6) % 7)) ?? date
      end = start.adding(days: 6) ?? TodoDay("9999-12-31")!
    case .month:
      let first = date.firstOfMonth(offset: -3) ?? TodoDay("0000-01-01")!
      let last = date.firstOfMonth(offset: 4)?.adding(days: -1) ?? TodoDay("9999-12-31")!
      start = first.adding(days: -((first.weekday+6)%7)) ?? first
      end = last.adding(days: (7-last.weekday)%7) ?? last
    }
    return (0...(end.ordinal-start.ordinal)).compactMap { start.adding(days: $0) }
  }
  var title: String {
    if mode == .day { return Self.dateTitle(date) }
    if mode == .month { return Self.monthTitle(date) }
    let range = days, start = range.first!, end = range.last!
    if NativeLanguage.current == "en" {
      if start.year != end.year { return Self.dateTitle(start) + " – " + Self.dateTitle(end) }
      let last = start.month == end.month ? String(end.day) : "\(Self.months[end.month-1].prefix(3)) \(end.day)"
      return "\(Self.months[start.month-1].prefix(3)) \(start.day) – \(last), \(start.year)"
    }
    let finish = start.year != end.year ? Self.dateTitle(end) : start.month != end.month ? "\(end.month)月\(end.day)日" : "\(end.day)日"
    return Self.dateTitle(start) + " – " + finish
  }
  mutating func advance(_ direction: Int) {
    let next: TodoDay?
    switch mode {
    case .day: next = date.adding(days: direction)
    case .week: next = days.first?.adding(days: 7 * direction)
    case .month: next = date.firstOfMonth(offset: direction)
    }
    if let next { date = next }
  }
}
