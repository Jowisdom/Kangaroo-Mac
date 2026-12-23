import Foundation
import KangarooCore

struct TodoSchedule: Equatable {
  let start: String, end: String, startTime: String, endTime: String, due: String
  let allDay: Bool
  let color: String
  let reminderMinutes: Int?

  static func validDate(_ value: String) -> Bool {
    TodoDay(value) != nil
  }

  init?(_ value: JSONValue) {
    let data = value.string.data(using: .utf8)
    let schedule = (data.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }) ?? value
    start = schedule["startDate"].string
    end = schedule["endDate"].string
    allDay = schedule["allDay"].bool
    due = schedule["dueDate"].string
    startTime = schedule["startTime"].string
    endTime = schedule["endTime"].string
    guard Self.validDate(start), Self.validDate(end), start <= end else { return nil }
    if schedule["dueDate"] != .null && !Self.validDate(due) { return nil }
    if !allDay {
      let valid = { (s: String) in s.range(of: #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil }
      guard valid(startTime), valid(endTime), start != end || startTime < endTime else { return nil }
    }
    if schedule["color"] != .null,
      schedule["color"].string.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) == nil { return nil }
    color = schedule["color"].string.lowercased()
    let reminder = schedule["reminderMinutes"]
    if reminder != .null {
      let minutes: Double?
      switch reminder {
      case .number(let n): minutes = NSDecimalNumber(decimal: n).doubleValue
      case .string(let s): minutes = s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
      case .bool(let b): minutes = b ? 1 : 0
      default: minutes = nil
      }
      guard let minutes, (0...525600).contains(minutes), minutes.rounded() == minutes else { return nil }
      reminderMinutes = Int(minutes)
    } else { reminderMinutes = nil }
  }

  static func completion(_ value: String, text: String, indexed: Bool) -> Date? {
    var raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix = #"@\+[0-9]{4}-[0-9]{2}-[0-9]{2}(?: [0-9]{2}:[0-9]{2})?\s*$"#
    if raw.isEmpty, let match = text.range(of: (indexed ? #"\s"# : "") + suffix, options: .regularExpression) {
      raw = String(text[match].trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if raw.isEmpty { return nil }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let result = iso.date(from: raw) { return result }
    iso.formatOptions = [.withInternetDateTime]
    if let result = iso.date(from: raw) { return result }
    let local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX")
    for format in ["yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss"] {
      local.dateFormat = format
      if let result = local.date(from: raw) { return result }
    }
    return nil
  }

  func calendarAttributes(diaryOwned: Bool) -> JSONValue {
    .object([
      "startDate": .string(start), "endDate": .string(end), "allDay": .bool(allDay),
      "startTime": allDay ? .null : .string(startTime), "endTime": allDay ? .null : .string(endTime),
      "dueDate": due.isEmpty ? .null : .string(due), "color": color.isEmpty ? .null : .string(color),
      "reminderMinutes": reminderMinutes.map { .number(Decimal($0)) } ?? .null, "diaryOwned": .bool(diaryOwned)
    ])
  }

  var summary: String {
    let dates = start == end ? start : start + " – " + end
    let period = allDay ? NativeLanguage.text("全天") : startTime + "–" + endTime
    return dates + " " + period + (due.isEmpty ? "" : (NativeLanguage.current == "en" ? " · Due " : " · 截止 ") + due)
  }
}
