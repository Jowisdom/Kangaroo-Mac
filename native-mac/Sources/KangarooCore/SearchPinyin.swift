// Swift implementation of the default pinyin-pro segmentation and matching rules.
// Dictionary data and algorithm attribution: ThirdParty/Pinyin-Pro-LICENSE.
import Foundation

final class SearchPinyin {
  struct Pattern: Decodable {
    let text: String
    let syllables: [String]
    let probability: Double
  }
  struct Dictionary: Decodable {
    let characters: [String: [String]]
    let patterns: [Pattern]
  }
  static let shared = SearchPinyin()
  let characters: [String: [String]]
  let patterns: [String: Pattern]
  init() {
    guard let url = Bundle.module.url(forResource: "SearchPinyin", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let dictionary = try? JSONDecoder().decode(Dictionary.self, from: data)
    else { preconditionFailure("Missing native pinyin dictionary") }
    characters = dictionary.characters
    var entries: [String: Pattern] = [:]
    for pattern in dictionary.patterns {
      if let old = entries[pattern.text], old.probability > pattern.probability { continue }
      entries[pattern.text] = pattern
    }
    patterns = entries
  }
  func syllables(_ source: String) -> [String] {
    // The dictionary combines adjacent non-Chinese characters into a single
    // token. An ASCII paragraph never needs dictionary segmentation.
    if !source.isEmpty && source.utf8.allSatisfy({ $0 < 128 }) { return [source] }
    let chars = source.unicodeScalars.map(String.init)
    guard !chars.isEmpty else { return [] }
    final class Choice {
      let start: Int, pattern: Pattern, next: Choice?
      init(_ start: Int, _ pattern: Pattern, _ next: Choice?) {
        self.start = start
        self.pattern = pattern
        self.next = next
      }
    }
    struct State {
      var probability: Double = 1
      var decimal = 0
      var choice: Choice? = nil
    }
    func best(_ old: State?, _ new: State) -> State {
      guard let old else { return new }
      if old.decimal < new.decimal
        || (old.decimal == new.decimal && old.probability > new.probability)
      {
        return old
      }
      return new
    }
    func adjusted(_ value: State) -> State {
      var result = value
      if result.probability < 1e-300 {
        result.probability *= 1e300
        result.decimal += 1
      }
      return result
    }
    var dp = [State?](repeating: nil, count: chars.count + 1)
    dp[chars.count] = State()
    for end in stride(from: chars.count - 1, through: 0, by: -1) {
      let suffix = dp[end + 1]!
      for length in 1...min(5, end + 1) {
        let start = end - length + 1
        if let pattern = patterns[chars[start...end].joined()] {
          let candidate = adjusted(
            State(
              probability: pattern.probability * suffix.probability,
              decimal: suffix.decimal, choice: Choice(start, pattern, suffix.choice)))
          dp[start] = best(dp[start], candidate)
        }
      }
      dp[end] = best(
        dp[end],
        adjusted(State(probability: 1e-13 * suffix.probability, decimal: 0, choice: suffix.choice)))
    }
    var readings = chars.enumerated().map { index, char -> String in
      if char == "々" { return index > 0 ? characters[chars[index - 1]]?.first ?? "tong" : "tong" }
      if char == "了", index == 0 || characters[chars[index - 1]] == nil { return "liao" }
      return characters[char]?.first ?? char
    }
    var isChinese = readings.enumerated().map { $0.element != chars[$0.offset] }
    var choice = dp[0]!.choice
    while let selected = choice {
      let start = selected.start
      let pattern = selected.pattern
      choice = selected.next
      for (offset, reading) in pattern.syllables.enumerated() {
        readings[start + offset] = reading
        isChinese[start + offset] = true
      }
    }
    var result: [String] = []
    for index in chars.indices {
      if index > 0 && !isChinese[index] && !isChinese[index - 1] {
        result[result.count - 1] += readings[index]
      } else {
        result.append(readings[index])
      }
    }
    return result
  }

  /// Default precision=first, lastPrecision=start, continuous=false. Retain only
  /// two DP rows; result ranges are UTF-16 offsets suitable for NSTextView.
  func match(_ source: String, query: String) -> [NSRange]? {
    var chars: [String] = []
    var sourceRanges: [NSRange] = []
    var offset = 0
    for scalar in source.unicodeScalars {
      let original = String(scalar)
      let length = String(scalar).utf16.count
      for lower in original.lowercased().unicodeScalars {
        chars.append(String(lower))
        sourceRanges.append(NSRange(location: offset, length: length))
      }
      offset += length
    }
    let query = Array(query.utf8)
    guard !query.isEmpty else { return nil }
    var previous = [[Int]?](repeating: nil, count: query.count + 1)
    previous[0] = []
    var longest = 0
    func result(_ indexes: [Int]) -> [NSRange] {
      SearchEngine.merge(indexes.map { sourceRanges[$0] })
    }
    for (index, char) in chars.enumerated() {
      var row = previous
      if row[query.count] != nil { row[query.count] = nil }
      let readings = (characters[char] ?? [char]).map { Array($0.utf8) }
      let ascii = char.utf8.count == 1 ? char.utf8.first : nil
      // Only already-reached prefixes can transition. Avoid scanning or
      // copying the unvisited suffix of a pasted query on every character.
      for j in 1...min(query.count, longest + 1) {
        guard let before = previous[j - 1] else { continue }
        func put(_ end: Int) {
          if row[end] == nil || before.count + 1 > row[end]!.count {
            row[end] = before + [index]
            longest = max(longest, end)
          }
        }
        if ascii == query[j - 1] {
          put(j)
          if j == query.count { return result(row[j]!) }
        }
        let rest = query[(j - 1)...]
        if query.count - j <= 6 && readings.contains(where: { $0.starts(with: rest) }) {
          return result(before + [index])
        }
        if readings.contains(where: { $0.first == query[j - 1] }) { put(j) }
        if let full = readings.first(where: { query.dropFirst(j - 1).starts(with: $0) }) {
          put(j - 1 + full.count)
        }
      }
      previous = row
    }
    return nil
  }
}
