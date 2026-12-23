import AppKit

extension BlockTextView {
  /// v3 on macOS deletes ordinary combining marks one scalar at a time, while keeping
  /// valid emoji sequences, variation pairs and CRLF together.
  func backwardDeletionRange(at caret: Int) -> NSRange? {
    let text = string as NSString
    guard caret > 0, caret <= text.length else { return nil }
    let cluster = text.rangeOfComposedCharacterSequence(at: caret - 1)
    let prefix = text.substring(with: NSRange(location: cluster.location, length: caret - cluster.location))
    let scalars = prefix.unicodeScalars
    guard let last = scalars.last else { return nil }
    let single = NSRange(location: caret - last.utf16.count, length: last.utf16.count)
    // NSString can split a flag between its regional indicators when a selector
    // follows. Pair indicators from the beginning of the run, even in that case.
    let flagEnd = last.properties.isVariationSelector ? single.location : caret
    var start = flagEnd
    while start >= 2 && text.character(at: start - 2) == 0xD83C &&
      (0xDDE6...0xDDFF).contains(text.character(at: start - 1)) { start -= 2 }
    let indicators = (flagEnd - start) / 2
    if indicators > 0 {
      let beginning = flagEnd - (indicators.isMultiple(of: 2) ? 4 : 2)
      return NSRange(location: beginning, length: caret - beginning)
    }
    guard scalars.count > 1 else { return single }
    let part = NSRange(location: 0, length: prefix.utf16.count)
    if let match = Self.emojiDeletionSuffix.firstMatch(in: prefix, range: part) {
      return NSRange(location: cluster.location + match.range.location, length: match.range.length)
    }
    if last.properties.isVariationSelector, let base = scalars.dropLast().last,
      !base.properties.isVariationSelector, base.properties.canonicalCombiningClass.rawValue == 0 {
      let length = base.utf16.count + last.utf16.count
      return NSRange(location: caret - length, length: length)
    }
    return single
  }

  private static let emojiDeletionSuffix: NSRegularExpression = {
    let selector = #"\p{Variation_Selector}?"#
    let picture = #"(?:\p{Emoji_Modifier_Base}"# + selector + #"\p{Emoji_Modifier}|\p{Extended_Pictographic}"# + selector + ")"
    let joined = picture + "(?:\u{200D}" + picture + ")*"
    let keycap = "[0-9#*]" + selector + "\u{20E3}"
    let tagged = picture + "[\u{E0020}-\u{E007E}]+\u{E007F}"
    return try! NSRegularExpression(pattern: "(?:" + [tagged, joined, keycap, #"\r\n"#].joined(separator: "|") + #")\z"#)
  }()
}
