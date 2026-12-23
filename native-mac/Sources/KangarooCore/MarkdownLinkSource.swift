import Foundation

/// Existing rich documents store an editable Markdown source string inside a link mark.
/// This parser intentionally retains escapes in the destination, matching the old editor.
public struct MarkdownLinkSource {
  public let label: String
  public let href: String
  public let title: String
  public init?(_ source: String) {
    let chars = Array(source.utf16)
    let text = source as NSString
    guard chars.first == 91, chars.count >= 5 else { return nil }
    func escaped(_ index: Int) -> Bool {
      var i = index - 1
      var count = 0
      while i >= 0 && chars[i] == 92 {
        i -= 1
        count += 1
      }
      return count % 2 != 0
    }
    guard let labelEnd = (1..<chars.count).first(where: { chars[$0] == 93 && !escaped($0) }),
      labelEnd > 1, labelEnd + 1 < chars.count, chars[labelEnd + 1] == 40,
      !chars.contains(10)
    else { return nil }
    var depth = 1
    var quote: UInt16?
    var angle = false
    var end: Int?
    for i in (labelEnd + 2)..<chars.count {
      let character = chars[i]
      if escaped(i) { continue }
      if let current = quote {
        if current == character { quote = nil }
        continue
      }
      if character == 34 || character == 39,
        let scalar = UnicodeScalar(Int(chars[i - 1])),
        CharacterSet.whitespacesAndNewlines.contains(scalar)
      {
        quote = character
        continue
      }
      if character == 60, depth == 1 {
        angle = true
        continue
      }
      if character == 62, angle {
        angle = false
        continue
      }
      if angle { continue }
      if character == 40 { depth += 1 }
      if character == 41 {
        depth -= 1
        if depth == 0 {
          end = i
          break
        }
      }
    }
    guard end == chars.count - 1 else { return nil }
    label = text.substring(with: NSRange(location: 1, length: labelEnd - 1))
    let destination = text.substring(
      with: NSRange(location: labelEnd + 2, length: chars.count - labelEnd - 3)
    ).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !destination.isEmpty else { return nil }
    for pattern in [#"^<([^>]+)>(?:\s+\"([^\"]*)\")?$"#, #"^(\S+)\s+\"([^\"]*)\"$"#] {
      let regex = try! NSRegularExpression(pattern: pattern)
      let text = destination as NSString
      if let match = regex.firstMatch(
        in: destination, range: NSRange(location: 0, length: text.length))
      {
        href = text.substring(with: match.range(at: 1)).trimmingCharacters(
          in: .whitespacesAndNewlines)
        title =
          match.range(at: 2).location == NSNotFound
          ? ""
          : text.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        return
      }
    }
    href = destination
    title = ""
  }
  public func retarget(_ destination: String, title: String? = nil) -> String {
    let title = title ?? self.title
    let url =
      destination.contains(where: { $0.isWhitespace })
      ? "<" + destination.replacingOccurrences(of: ">", with: "%3E") + ">" : destination
    let suffix =
      title.isEmpty
      ? ""
      : " \""
        + title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
          of: "\"", with: "\\\"") + "\""
    return "[\(label)](\(url)\(suffix))"
  }
}
