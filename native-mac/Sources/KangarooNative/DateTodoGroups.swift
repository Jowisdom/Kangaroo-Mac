import Foundation
import KangarooCore

enum TodoDateFilter: String, CaseIterable {
  case unfinished, today, overdue, upcoming, later, unscheduled, completed
  var label: String { NativeLanguage.text(labelKey) }
  private var labelKey: String {
    switch self {
    case .unfinished: return "未完成"
    case .today: return "今天"
    case .overdue: return "逾期"
    case .upcoming: return "未来 7 天"
    case .later: return "更晚"
    case .unscheduled: return "未安排"
    case .completed: return "已完成"
    }
  }
  func heading(count: Int) -> String { label + " · " + String(count) }
  var symbol: String {
    switch self {
    case .unfinished: return "circle"
    case .today: return "calendar"
    case .overdue: return "exclamationmark.circle"
    case .upcoming: return "calendar.badge.clock"
    case .later: return "calendar.badge.plus"
    case .unscheduled: return "tray"
    case .completed: return "checkmark.circle"
    }
  }
}

struct WorkspaceTodo: Equatable {
  struct Key: Hashable {
    let path: String
    let id: String
    let index: Int
  }
  var key: Key { .init(path: url.path, id: entry.id, index: entry.ordinal) }
  func sameRow(as other: Self) -> Bool {
    title == other.title && entry.text == other.entry.text && entry.runs == other.entry.runs && entry.schedule == other.entry.schedule
  }
  let url: URL
  var entry: DocumentTodo
  var storedTitle = ""
  var title: String { storedTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : storedTitle }
}

struct DateTodoGroups {
  let day: String
  var groups: [TodoDateFilter: [WorkspaceTodo]] = [:]
  let calendar: Calendar

  static func day(_ date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }
  static func before(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: [], range: nil, locale: Locale(identifier: "zh-Hans-CN")) == .orderedAscending
  }
  init(_ items: [WorkspaceTodo], now: Date, timeZone: TimeZone = .current) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    calendar = cal
    day = Self.day(now, calendar: cal)
    let week = Self.day(cal.date(byAdding: .day, value: 7, to: now)!, calendar: cal)
    for item in items {
      let s = item.entry.schedule
      if item.entry.checked {
        groups[.completed, default: []].append(item)
        if let s, s.start <= day, day <= s.end { groups[.today, default: []].append(item) }
      } else {
        groups[.unfinished, default: []].append(item)
        let group: TodoDateFilter
        if let s {
          if s.end < day { group = .overdue }
          else if s.start <= day { group = .today }
          else if s.start <= week { group = .upcoming }
          else { group = .later }
        } else { group = .unscheduled }
        groups[group, default: []].append(item)
      }
    }
    for k in TodoDateFilter.allCases {
      groups[k]?.sort { a, b in
        let first = a.entry.schedule.map { $0.start + " " + ($0.allDay ? "" : $0.startTime) } ?? "9999"
        let second = b.entry.schedule.map { $0.start + " " + ($0.allDay ? "" : $0.startTime) } ?? "9999"
        return first != second ? first < second : Self.before(a.entry.text, b.entry.text)
      }
    }
  }

  // Keep the date buckets disjoint. Today also shows the existing overdue
  // bucket, without changing the order or membership of either section.
  func displayedCount(_ filter: TodoDateFilter) -> Int {
    let count = groups[filter]?.count ?? 0
    return filter == .today ? count + (groups[.overdue]?.count ?? 0) : count
  }

  func displayedItems(_ filter: TodoDateFilter) -> [WorkspaceTodo] {
    let items = groups[filter] ?? []
    guard filter == .today, let overdue = groups[.overdue] else { return items }
    return items + overdue
  }

  func sections(_ filter: TodoDateFilter) -> [(String, [WorkspaceTodo])] {
    let items = groups[filter] ?? []
    if filter == .today, let overdue = groups[.overdue], !overdue.isEmpty {
      return [("", items), (TodoDateFilter.overdue.heading(count: overdue.count), overdue)]
    }
    if filter == .completed {
      let grouped = Dictionary(grouping: items) { $0.entry.completedAt.map { Self.day($0, calendar: calendar) } ?? "" }
      return grouped.keys.sorted(by: >).map { key in
        (key.isEmpty ? "完成时间未知" : key, grouped[key]!.sorted {
          ($0.entry.completedAt ?? .distantPast) > ($1.entry.completedAt ?? .distantPast)
        })
      }
    }
    if filter == .unfinished || filter == .unscheduled {
      let grouped = Dictionary(grouping: items, by: \.url)
      return grouped.keys.sorted {
        let a = grouped[$0]!.first!.title, b = grouped[$1]!.first!.title
        return a == b ? Self.before($0.path, $1.path) : Self.before(a,b)
      }.map { (grouped[$0]!.first!.title, grouped[$0]!) }
    }
    return [("", items)]
  }
}
