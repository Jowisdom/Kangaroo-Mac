import Foundation

/// HTML ordered-list styles used by the v3 editor and its Markdown importer.
public struct OrderedListMarker {
  let style: String?
  let start: Int
  private static let romanValues = [
    (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
    (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
  ]

  init(_ raw: String) {
    let lower = raw.lowercased()
    if let numeric = Int(raw) {
      style = nil
      start = max(1, numeric)
      return
    }
    let consistentCase = raw == lower || raw == raw.uppercased()
    if consistentCase, let roman = Self.parseRoman(lower) {
      style = raw == lower ? "i" : "I"
      start = roman
    } else if consistentCase, lower.utf8.count <= 2,
      lower.utf8.allSatisfy({ (97...122).contains($0) })
    {
      style = raw == lower ? "a" : "A"
      start = lower.utf8.reduce(0) { $0 * 26 + Int($1) - 96 }
    } else {
      style = nil
      start = 1
    }
  }

  private static func parseRoman(_ raw: String) -> Int? {
    var rest = raw[...]
    var value = 0
    for (number, symbol) in romanValues {
      while rest.hasPrefix(symbol) {
        value += number
        rest = rest.dropFirst(symbol.count)
      }
    }
    guard rest.isEmpty, value > 0, roman(value) == raw else { return nil }
    return value
  }

  private static func roman(_ value: Int) -> String {
    var rest = value
    var result = ""
    for (number, symbol) in romanValues {
      result += String(repeating: symbol, count: rest / number)
      rest %= number
    }
    return result
  }

  public static func start(in attributes: JSONValue) -> Int {
    let value = attributes["start"]
    if case .string(let text) = value {
      return max(1, Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1)
    }
    return max(1, value.int)
  }

  public static func label(start: Int, index: Int, style: String?, forDisplay: Bool = false)
    -> String
  {
    let (position, overflow) = max(1, start).addingReportingOverflow(index)
    let value = overflow ? Int.max : max(1, position)
    let label: String
    switch style {
    case "a", "A":
      var rest = value
      var bytes: [UInt8] = []
      while rest > 0 {
        rest -= 1
        bytes.append(UInt8(rest % 26) + (style == "A" ? 65 : 97))
        rest /= 26
      }
      label = String(decoding: bytes.reversed(), as: UTF8.self)
    case "i", "I":
      // Chromium's CSS Roman counters fall back to decimals above 3999. The
      // Markdown serializer still uses M for each additional thousand.
      guard value <= (forDisplay ? 3_999 : 3_999_999) else { return String(value) + "." }
      let lower = roman(value)
      label = style == "I" ? lower.uppercased() : lower
    default: label = String(value)
    }
    return label + "."
  }
}
