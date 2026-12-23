import Foundation

/// A v3 calendar date has no time zone, including when a schedule crosses DST.
struct TodoDay: Equatable {
  let year: Int, month: Int, day: Int

  init?(year: Int, month: Int, day: Int) {
    guard (0...9999).contains(year), (1...12).contains(month),
      (1...Self.length(year, month)).contains(day) else { return nil }
    self.year = year
    self.month = month
    self.day = day
  }

  init?(_ key: String) {
    let units = key.utf8
    guard units.count == 10,
      units.enumerated().allSatisfy({ i, c in i == 4 || i == 7 ? c == 45 : (48...57).contains(c) }) else { return nil }
    let values = key.split(separator: "-").compactMap { Int($0) }
    self.init(year: values[0], month: values[1], day: values[2])
  }

  init(local date: Date) {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year,.month,.day], from: date)
    self.year = parts.year!
    self.month = parts.month!
    self.day = parts.day!
  }

  var key: String { String(format: "%04d-%02d-%02d", year, month, day) }
  var daysInMonth: Int { Self.length(year, month) }
  private static func length(_ year: Int, _ month: Int) -> Int {
    let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
    return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month-1]
  }
  private static func startOfYear(_ year: Int) -> Int {
    365 * year + (year + 3) / 4 - (year + 99) / 100 + (year + 399) / 400
  }
  var ordinal: Int { Self.startOfYear(year) + (1..<month).reduce(day - 1) { $0 + Self.length(year, $1) } }
  // January 1 of year zero is Saturday in the proleptic Gregorian calendar.
  var weekday: Int { (ordinal + 6) % 7 }
  func adding(days: Int) -> TodoDay? {
    let (target, overflow) = ordinal.addingReportingOverflow(days)
    guard !overflow, (0..<Self.startOfYear(10000)).contains(target) else { return nil }
    var lo = 0, hi = 10000
    while hi - lo > 1 {
      let mid = (lo + hi) / 2
      if Self.startOfYear(mid) <= target { lo = mid } else { hi = mid }
    }
    var remainder = target - Self.startOfYear(lo)
    for month in 1...12 {
      let count = Self.length(lo, month)
      if remainder < count { return TodoDay(year: lo, month: month, day: remainder + 1) }
      remainder -= count
    }
    return nil
  }
  func firstOfMonth(offset: Int = 0) -> TodoDay? {
    let index = year * 12 + month - 1 + offset
    guard index >= 0 else { return nil }
    return TodoDay(year: index / 12, month: index % 12 + 1, day: 1)
  }
}
