import Foundation

/// Same ranking and fuzzy-query rules as search-core.js. Ranges are corrected to
/// UTF-16 throughout so emoji preceding a match cannot shift the native selection.
public enum SearchEngine {
  /// Quick Open already ranks titles and paths. Most phonetic matches
  /// can stop after the dictionary lookup without scoring or highlighting.
  public struct TitlePinyinQuery {
    private let term: String
    public init?(_ input: String) {
      guard !input.isEmpty, input.utf8.count <= 96, input.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
      term = input.lowercased()
    }
    public func matches(_ title: String) -> Bool {
      guard title.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) else { return false }
      if SearchPinyin.shared.match(title, query: term) != nil { return true }
      // Also accept a substring starting inside a syllable or non-contiguous initials.
      let parts = SearchPinyin.shared.syllables(title).map {
        SearchEngine.normalize($0).replacingOccurrences(of: " ", with: "")
      }
      if parts.joined().contains(term) { return true }
      var cursor = term.startIndex
      for part in parts where part.first == term[cursor] {
        cursor = term.index(after: cursor)
        if cursor == term.endIndex { return true }
      }
      return false
    }
  }

  public struct Match {
    public let score: Double
    public let type: String
    public let ranges: [NSRange]
    public let matchedBy: String
  }
  public static func normalize(_ source: String) -> String {
    // Dictionary syllables and many user queries are already normalized.
    if source.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }) { return source }
    let folded = source.precomposedStringWithCompatibilityMapping
      .decomposedStringWithCanonicalMapping
      .unicodeScalars.filter { !(0x0300...0x036f).contains($0.value) }.map(String.init).joined()
      .lowercased()
    return folded.replacingOccurrences(
      of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
  }
  static func mapped(_ source: String) -> (text: String, ranges: [NSRange]) {
    var text = ""
    var ranges: [NSRange] = []
    var offset = 0
    var wasSpace = true
    for scalar in source.unicodeScalars {
      let value = String(scalar)
      let range = NSRange(location: offset, length: value.utf16.count)
      offset += range.length
      let folded = value.precomposedStringWithCompatibilityMapping
        .decomposedStringWithCanonicalMapping
        .unicodeScalars.filter { !(0x0300...0x036f).contains($0.value) }.map(String.init).joined()
        .lowercased()
      for char in folded.unicodeScalars {
        let word: Bool
        switch char.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
          .decimalNumber, .letterNumber, .otherNumber:
          word = true
        default: word = false
        }
        if word {
          let output = String(char)
          text += output
          ranges.append(contentsOf: repeatElement(range, count: output.utf16.count))
          wasSpace = false
        } else if !wasSpace {
          text += " "
          ranges.append(range)
          wasSpace = true
        }
      }
    }
    if text.hasSuffix(" ") {
      text.removeLast()
      ranges.removeLast()
    }
    return (text, ranges)
  }
  static func merge(_ input: [NSRange]) -> [NSRange] {
    var result: [NSRange] = []
    for range in input.sorted(by: {
      $0.location == $1.location ? $0.length < $1.length : $0.location < $1.location
    }) {
      if let last = result.last, range.location <= NSMaxRange(last) {
        result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
      } else {
        result.append(range)
      }
    }
    return result
  }
  public static func match(_ source: String, query: String, kind: String = "body") -> Match? {
    match(source, query: Query(query), kind: kind)
  }
  struct Query {
    let original: String, normalized: String
    init(_ query: String) {
      original = query
      normalized = normalize(query)
    }
  }
  static func match(_ source: String, query prepared: Query, kind: String, sourceForm cached: String? = nil) -> Match? {
    let query = prepared.original, normalized = prepared.normalized
    guard !source.isEmpty, !normalized.isEmpty else { return nil }
    let sourceForm = cached ?? normalize(source)
    lazy var syllables = SearchPinyin.shared.syllables(source).map {
      normalize($0).replacingOccurrences(of: " ", with: "")
    }.filter { !$0.isEmpty }
    lazy var full = syllables.joined()
    lazy var initials = syllables.compactMap { $0.first.map(String.init) }.joined()
    let weight: Double =
      ["title": 1.6, "heading": 1.4, "task": 1.25, "attachment": 1.15][kind] ?? 1
    func run(_ term: String, tokens: Bool) -> Match? {
      let compact = term.replacingOccurrences(of: " ", with: "")
      let range = (sourceForm as NSString).range(of: term)
      if range.location != NSNotFound {
        let ranges: [NSRange]
        if source.utf8.elementsEqual(sourceForm.utf8) {
          ranges = [range]
        } else {
          let map = mapped(source)
          let mappedRange = (map.text as NSString).range(of: term)
          ranges = mappedRange.location == NSNotFound
            ? [] : merge(Array(map.ranges[mappedRange.location..<NSMaxRange(mappedRange)]))
        }
        let exact = sourceForm == term
        let prefix = range.location == 0
        return Match(
          score: (exact ? 100 : prefix ? 92 : 85) * weight,
          type: exact ? "raw-exact" : prefix ? "raw-prefix" : "raw-substring", ranges: ranges,
          matchedBy: "原文")
      }
      let terms = term.split(separator: " ").map(String.init)
      if tokens && terms.count > 1 {
        let matches = terms.compactMap { run($0, tokens: false) }
        if matches.count == terms.count {
          let mixed =
            query.range(of: #"[\u3400-\u9fff\uf900-\ufaff]"#, options: .regularExpression) != nil
            && query.range(of: "[a-z]", options: [.regularExpression, .caseInsensitive]) != nil
          return Match(
            score: matches.reduce(0) { $0 + $1.score } / Double(matches.count) + 8 * weight,
            type: "mixed-token", ranges: merge(matches.flatMap(\.ranges)),
            matchedBy: mixed ? "混合匹配" : "多词匹配")
        }
      }
      guard compact.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil else { return nil }
      if let ranges = SearchPinyin.shared.match(source, query: compact) {
        let exact = full == compact
        let initialExact = initials == compact
        let prefix = full.hasPrefix(compact)
        let initialPrefix = initials.hasPrefix(compact)
        let score = exact ? 80 : initialExact ? 72 : prefix ? 74 : initialPrefix ? 67 : 62
        return Match(
          score: Double(score) * weight,
          type: initialExact || initialPrefix ? "pinyin-initials" : "pinyin",
          ranges: ranges, matchedBy: initialExact || initialPrefix ? "拼音首字母" : "拼音")
      }
      if let range = full.range(of: compact) {
        return Match(
          score: (range.lowerBound == full.startIndex ? 74 : 68) * weight,
          type: "pinyin-substring", ranges: [], matchedBy: "拼音")
      }
      var cursor = initials.startIndex
      var indexes: [Int] = []
      for char in compact {
        guard let found = initials[cursor...].firstIndex(of: char) else {
          indexes = []
          break
        }
        indexes.append(initials.distance(from: initials.startIndex, to: found))
        cursor = initials.index(after: found)
      }
      if let last = indexes.last {
        return Match(
          score: Double(max(42, 58 - max(0, last - indexes.count + 1) * 2)) * weight,
          type: "pinyin-subsequence", ranges: [], matchedBy: "拼音首字母")
      }
      let length = compact.utf16.count
      let allowed =
        length < 4 ? 0 : length <= 7 ? 1 : length <= 15 ? 2 : min(3, Int(Double(length) * 0.15))
      if kind != "body" && kind != "text" && full.utf16.count <= 128 && allowed > 0 {
        let start = max(1, length - allowed)
        let end = min(full.utf16.count, length + allowed)
        if start <= end {
          var distance = allowed + 1
          var best = ""
          for count in start...end {
            let prefix = String(full.prefix(count))
            let next = editDistance(prefix, compact, limit: allowed)
            if next < distance {
              distance = next
              best = prefix
            }
          }
          if distance <= allowed {
            return Match(
              score: Double(60 - distance * 8) * weight, type: "pinyin-fuzzy",
              ranges: SearchPinyin.shared.match(source, query: best) ?? [],
              matchedBy: "拼音容错 \(distance)")
          }
        }
      }
      return nil
    }
    return run(normalized, tokens: true)
  }
  static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
    let a = Array(a.utf16)
    let b = Array(b.utf16)
    if abs(a.count - b.count) > limit { return limit + 1 }
    var previous = Array(0...b.count)
    var older = previous
    for i in a.indices {
      var row = [i + 1] + Array(repeating: 0, count: b.count)
      for j in b.indices {
        row[j + 1] = min(previous[j + 1] + 1, row[j] + 1, previous[j] + (a[i] == b[j] ? 0 : 1))
        if i > 0 && j > 0 && a[i] == b[j - 1] && a[i - 1] == b[j] {
          row[j + 1] = min(row[j + 1], older[j - 1] + 1)
        }
      }
      if row.dropFirst().min() ?? limit + 1 > limit { return limit + 1 }
      older = previous
      previous = row
    }
    return previous.last!
  }
}
