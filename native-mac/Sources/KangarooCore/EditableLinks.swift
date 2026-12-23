import Foundation

/// Editable link syntax used by the existing editor. Ranges are UTF-16 document offsets.
public enum EditableLinks {
  public struct Match {
    public let range: NSRange
    public let source: String
    public let parsed: MarkdownLinkSource
  }
  public static func matches(_ value: String) -> [Match] {
    let text = value as NSString
    let chars = Array(value.utf16)
    func escaped(_ index: Int) -> Bool {
      var cursor = index - 1
      var count = 0
      while cursor >= 0 && chars[cursor] == 92 {
        count += 1
        cursor -= 1
      }
      return count % 2 == 1
    }
    var result: [Match] = []
    var start = 0
    while start < chars.count {
      defer { start += 1 }
      guard chars[start] == 91, !escaped(start),
        !(start > 0 && chars[start - 1] == 33 && !escaped(start - 1))
      else { continue }
      var cursor = start + 1
      while cursor < chars.count && chars[cursor] != 10 {
        if chars[cursor] == 93 && !escaped(cursor) { break }
        cursor += 1
      }
      guard cursor > start + 1, cursor + 1 < chars.count,
        chars[cursor] == 93, chars[cursor + 1] == 40
      else { continue }
      cursor += 2
      var depth = 1
      var quote: UInt16 = 0
      var angle = false
      var end: Int?
      while cursor < chars.count {
        let c = chars[cursor]
        if c == 10 { break }
        defer { cursor += 1 }
        if escaped(cursor) { continue }
        if quote != 0 {
          if quote == c { quote = 0 }
          continue
        }
        if c == 34 || c == 39,
          let scalar = UnicodeScalar(Int(chars[cursor - 1])),
          CharacterSet.whitespacesAndNewlines.contains(scalar)
        {
          quote = c
          continue
        }
        if c == 60 && depth == 1 {
          angle = true
          continue
        }
        if c == 62 && angle {
          angle = false
          continue
        }
        if angle { continue }
        if c == 40 { depth += 1 }
        if c == 41 {
          depth -= 1
          if depth == 0 {
            end = cursor
            break
          }
        }
      }
      guard let end else { continue }
      let range = NSRange(location: start, length: end + 1 - start)
      let source = text.substring(with: range)
      guard let parsed = MarkdownLinkSource(source) else { continue }
      result.append(Match(range: range, source: source, parsed: parsed))
      start = end
    }
    return result
  }

  /// Source spans whose entire text carries the matching link mark, even across formatting runs.
  public static func markedMatches(in nodes: [JSONValue]) -> [Match] {
    var text = ""
    var spans: [(Int, Int, JSONValue)] = []
    var offset = 0
    for node in nodes {
      let value = node.type == "text" ? node["text"].string : node.type == "hardBreak" ? "\n" : "\0"
      spans.append((offset, offset + value.utf16.count, node))
      text += value
      offset += value.utf16.count
    }
    return matches(text).filter { match in
      spans.filter { $0.0 < NSMaxRange(match.range) && $0.1 > match.range.location }.allSatisfy {
        $0.2.type == "text"
          && $0.2["marks"].array.contains {
            $0.type == "link" && $0["attrs"]["href"].string == match.parsed.href
          }
      }
    }
  }

  /// Called after URL mapping, before any text offsets have changed. Keep label formatting intact.
  static func retargetSources(original: [JSONValue], mapped: [JSONValue]) -> [JSONValue] {
    var result = mapped
    for match in markedMatches(in: original).reversed() {
      var offset = 0
      var attributes: JSONValue?, originalTitle: JSONValue?
      for (index, node) in mapped.enumerated() {
        let length = node.type == "text" ? node["text"].string.utf16.count : 1
        if offset <= match.range.location && match.range.location < offset + length {
          originalTitle = original[index]["marks"].array.first { $0.type == "link" }?["attrs"]["title"]
          attributes = node["marks"].array.first { $0.type == "link" }?["attrs"]
          break
        }
        offset += length
      }
      guard let attributes else { continue }
      let destination = attributes["href"].string
      let title = originalTitle == attributes["title"] ? match.parsed.title : attributes["title"].string
      guard destination != match.parsed.href || title != match.parsed.title else { continue }
      let prefixLength = 1 + match.parsed.label.utf16.count
      let start = match.range.location + prefixLength
      let end = NSMaxRange(match.range)
      let suffix = (match.parsed.retarget(destination, title: title) as NSString).substring(from: prefixLength)
      var next: [JSONValue] = []
      var inserted = false
      offset = 0
      for node in result {
        let length = node.type == "text" ? node["text"].string.utf16.count : 1
        defer { offset += length }
        guard node.type == "text", offset < end, offset + length > start else {
          DocumentModel.append(node, to: &next)
          continue
        }
        let value = node["text"].string as NSString
        if offset < start {
          var prefix = node
          prefix["text"] = .string(value.substring(to: start - offset))
          DocumentModel.append(prefix, to: &next)
        }
        if !inserted {
          var replacement = node
          replacement["text"] = .string(suffix)
          DocumentModel.append(replacement, to: &next)
          inserted = true
        }
        if offset + length > end {
          var tail = node
          tail["text"] = .string(value.substring(from: end - offset))
          DocumentModel.append(tail, to: &next)
        }
      }
      result = next
    }
    return result
  }

  public static func escapeLabel(_ label: String) -> String {
    label.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
  }
  public static func unescapeLabelRuns(_ nodes: [JSONValue]) -> [JSONValue] {
    let source = nodes.map { $0["text"].string }.joined() as NSString
    let regex = try! NSRegularExpression(pattern: #"\\([\[\]\(\)\\])"#)
    let removed = Set(
      regex.matches(in: source as String, range: NSRange(location: 0, length: source.length)).map {
        $0.range.location
      })
    var offset = 0
    return nodes.compactMap { node in
      let units = Array(node["text"].string.utf16)
      let kept = units.enumerated().filter { !removed.contains(offset + $0.offset) }.map(\.element)
      offset += units.count
      guard !kept.isEmpty else { return nil }
      var copy = node
      copy["text"] = .string(String(decoding: kept, as: UTF16.self))
      return copy
    }
  }
  public static func serializeHref(_ href: String) -> String {
    let value = href.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.hasPrefix("#")
      || value.range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*:"#, options: .regularExpression) != nil
    {
      return value
    }
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return value.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/")
      .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
  }
  public static func compose(label: String, href: String, title: String = "", encodedHref: Bool = false) -> String {
    let destination = encodedHref ? href : serializeHref(href)
    let target =
      destination.contains(where: { $0.isWhitespace })
      ? "<" + destination.replacingOccurrences(of: ">", with: "%3E") + ">" : destination
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix =
      title.isEmpty
      ? ""
      : " \""
        + title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
          of: "\"", with: "\\\"") + "\""
    return "[" + escapeLabel(label) + "](" + target + suffix + ")"
  }

  /// Update only marks, so cursor offsets, text, inline atoms and unrelated metadata stay intact.
  public static func normalize(_ block: JSONValue, preserveLegacyLabels: Bool = false) throws
    -> JSONValue
  {
    guard block.type != "codeBlock" else { return block }
    var text = ""
    var offset = 0
    var runs: [(from: Int, to: Int, href: String, title: String, text: String, attrs: JSONValue)] = []
    for child in block.children {
      let content =
        child.type == "text" ? child["text"].string : child.type == "hardBreak" ? "\n" : "\0"
      let length = content.utf16.count
      if child.type == "text", let mark = child["marks"].array.first(where: { $0.type == "link" }) {
        let href = mark["attrs"]["href"].string
        let title = mark["attrs"]["title"].string
        if let last = runs.last, last.to == offset, last.href == href, last.title == title {
          runs[runs.count - 1].to += length
          runs[runs.count - 1].text += content
        } else {
          runs.append((offset, offset + length, href, title, content, mark["attrs"]))
        }
      }
      text += content
      offset += length
    }
    var document: JSONValue = .object(["type": .string("doc"), "content": .array([block])])
    func set(_ from: Int, _ to: Int, _ parsed: MarkdownLinkSource?) throws {
      let attributes: JSONValue? = parsed.map { link in
        var attrs: [String: JSONValue] = ["href": .string(link.href), "title": link.title.isEmpty ? .null : .string(link.title)]
        if let run = runs.first(where: { $0.from < to && $0.to > from && $0.href == link.href && $0.title == link.title }) {
          for key in ["target", "rel", "class"] { attrs[key] = run.attrs.object[key] }
        }
        return .object(attrs)
      }
      document = try DocumentModel.setMark(
        document, from: from + 1, to: to + 1, name: "link", attributes: attributes)
    }
    for run in runs {
      if let parsed = MarkdownLinkSource(run.text) {
        if parsed.href != run.href || parsed.title != run.title {
          try set(run.from, run.to, parsed)
        }
      } else if !preserveLegacyLabels || run.text.contains("[") || run.text.contains("](") {
        try set(run.from, run.to, nil)
      }
    }
    for match in matches(text) {
      if let run = runs.first(where: {
        $0.from == match.range.location && $0.to == NSMaxRange(match.range)
      }),
        run.href == match.parsed.href && run.title == match.parsed.title
      {
        continue
      }
      try set(match.range.location, NSMaxRange(match.range), match.parsed)
    }
    return document.children[0]
  }
}

extension MarkdownLinkSource {
  public var displayLabel: String {
    label.replacingOccurrences(of: #"\\([\[\]\(\)\\])"#, with: "$1", options: .regularExpression)
  }
}
