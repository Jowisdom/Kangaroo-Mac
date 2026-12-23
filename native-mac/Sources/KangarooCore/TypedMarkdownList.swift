import Foundation
import Markdown

/// The v3 Markdown tokenizer accepts mixed marker styles at one depth. The first
/// marker supplies the numbering for that depth, including a non-1 start.
struct TypedMarkdownList {
  struct Item {
    var indent: Int
    let marker: String
    var lines: [String]
  }
  var items: [Item]
  let leadingText: String
  let leadingEmptyParagraph: Bool
  static let markerPattern = #"(?:[0-9]+|[ivxlcdmIVXLCDM]+|[A-Za-z]{1,2})"#
  private static let itemPattern = try! NSRegularExpression(
    pattern: #"^(\s*)("# + markerPattern + #")[.)]\s+(.*)$"#)
  private static let longAlphaPattern = try! NSRegularExpression(
    pattern: #"^(\s*)([A-Za-z]{3,})[.)]\s+(.*)$"#)
  private static func item(_ line: String, pattern: NSRegularExpression = itemPattern) -> Item? {
    let ns = line as NSString
    guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
    else { return nil }
    return Item(
      indent: match.range(at: 1).length, marker: ns.substring(with: match.range(at: 2)),
      lines: [ns.substring(with: match.range(at: 3))])
  }

  static func extract(_ source: String, token: String) -> (String, [String: Self]) {
    guard
      source.range(of: #"(?:[a-zA-Z]|[0-9]{10})[.)][^\S\n]"#, options: .regularExpression) != nil
    else { return (source, [:]) }
    var lines = source.components(separatedBy: "\n")
    var starts = Set<Int>()
    var bulletPadding = [Int: Int]()
    var bulletStarts = Set<Int>()
    // cmark identifies real block boundaries and keeps code, HTML and ordinary
    // paragraph continuations out of the extended tokenizer.
    func walk(_ value: Markup, bullet: Int? = nil) {
      let bounds = value.range
      if let bounds, value is Paragraph || value is OrderedList {
        let first = bounds.lowerBound.line - 1
        starts.insert(first)
        if let bullet, value is Paragraph {
          for i in first...max(first, bounds.upperBound.line - 1) { bulletPadding[i] = bullet }
        }
      }
      if let bounds, value is ListItem, value.parent is UnorderedList {
        bulletStarts.insert(bounds.lowerBound.line - 1)
        let line = lines[bounds.lowerBound.line - 1]
        let prefix = line.prefix { $0 == " " || $0 == "\t" || $0 == ">" }
        let rest = line.dropFirst(prefix.count)
        if let mark = rest.first, "-*+".contains(mark) {
          let padding =
            prefix.filter { $0 != ">" }.count + 1 + rest.dropFirst().prefix { $0 == " " }.count
          for child in value.children { walk(child, bullet: padding) }
          return
        }
      }
      for child in value.children { walk(child, bullet: bullet) }
    }
    walk(Document(parsing: source, options: [.disableSmartOpts]))
    var found = [String: Self]()
    var i = 0
    var numericThrough = 0
    while i < lines.count {
      let start = i
      defer { if i == start { i += 1 } }
      guard !bulletStarts.contains(i), starts.contains(i) || bulletPadding[i] != nil else {
        continue
      }
      let leading = lines[i].range(of: #"^(?: {0,3}>[ \t]?)+"#, options: .regularExpression)
      let quote = leading.map { String(lines[i][$0]) } ?? ""
      let depth = quote.filter { $0 == ">" }.count
      let padding = bulletPadding[i] ?? 0
      func content(_ index: Int) -> String? {
        var line = lines[index][...]
        for _ in 0..<depth {
          line = line.drop(while: { $0 == " " })
          guard line.first == ">" else { return nil }
          line = line.dropFirst()
          if line.first == " " || line.first == "\t" { line = line.dropFirst() }
        }
        if padding > 0 {
          guard !bulletStarts.contains(index),
            bulletPadding[index] == padding || line.trimmingCharacters(in: .whitespaces).isEmpty
          else { return nil }
          line = line.dropFirst(min(padding, line.prefix { $0 == " " }.count))
        }
        return String(line)
      }
      guard var first = content(i) else { continue }
      var prefixText = ""
      if item(first) == nil, starts.contains(i), let char = first.first, char.isLetter,
        item(String(first.dropFirst())) != nil
      {
        // Marked tests its extension start on src.slice(1) before consuming a paragraph.
        prefixText = String(char)
        first.removeFirst()
      }
      guard var initial = item(first), initial.indent < 4 else { continue }
      if padding > 0 && !starts.contains(i) && initial.indent > 0 { continue }
      if i < numericThrough && initial.marker.first?.isNumber == true { continue }
      var rows = [initial]
      var current = i + 1
      var blank = false
      // Three-letter labels are only accepted where our own projection rolls over
      // past ZZ. In ordinary prose the original one/two-letter tokenization applies.
      var numbering: [(indent: Int, first: OrderedListMarker, count: Int)] = []
      func record(_ row: Item) {
        while let last = numbering.last, last.indent > row.indent { numbering.removeLast() }
        if numbering.last?.indent == row.indent {
          numbering[numbering.count - 1].count += 1
        } else {
          numbering.append((row.indent, OrderedListMarker(row.marker), 1))
        }
      }
      record(initial)
      while current < lines.count, let line = content(current) {
        var next = item(line)
        if next == nil, let extended = item(line, pattern: longAlphaPattern),
          let level = numbering.last(where: { $0.indent == extended.indent }),
          level.first.style == "a" || level.first.style == "A",
          extended.marker + "."
            == OrderedListMarker.label(
              start: level.first.start, index: level.count, style: level.first.style)
        {
          next = extended
        }
        if let next {
          rows.append(next)
          record(next)
          blank = false
        } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
          rows[rows.count - 1].lines.append("")
          blank = true
        } else if line.first?.isWhitespace == true {
          let indentation = line.prefix(while: { $0.isWhitespace }).count
          let structuralSpaces = min(indentation, rows[rows.count - 1].indent + 2)
          rows[rows.count - 1].lines.append(String(line.dropFirst(structuralSpaces)))
        } else if blank {
          break
        } else {
          rows[rows.count - 1].lines.append(line)
        }
        current += 1
      }
      guard rows.contains(where: { $0.marker.first?.isLetter == true || $0.marker.count > 9 })
      else {
        numericThrough = current
        continue
      }
      if initial.indent > 0 {
        prefixText += Array(repeating: " ", count: initial.indent).joined(separator: "\n")
        initial.indent = 0
        rows[0].indent = 0
      }
      let marker = "<!--" + token + String(found.count) + "-->"
      found[marker] = Self(
        items: rows, leadingText: prefixText,
        leadingEmptyParagraph: i > 1 && lines[..<i].allSatisfy { $0.isEmpty })
      let container = quote + String(repeating: " ", count: padding)
      lines[i] = container + marker
      // Keep source line numbers stable for the remaining candidate boundaries.
      for index in i + 1..<current { lines[index] = container }
      i = current
    }
    return (lines.joined(separator: "\n"), found)
  }

  func nodes(inline: (String) throws -> [JSONValue], blocks: (String) throws -> [JSONValue]) throws
    -> [JSONValue]
  {
    var index = 0
    func list(depth: Int) throws -> JSONValue {
      let first = OrderedListMarker(items[index].marker)
      var children: [JSONValue] = []
      while index < items.count, items[index].indent >= depth {
        let item = items[index]
        index += 1
        let boundary =
          item.lines.indices.first { i in
            let text = item.lines[i].trimmingCharacters(in: .whitespaces)
            return text.isEmpty
              || (i > 0
                && (text.hasPrefix(">") || text.hasPrefix("```") || text.hasPrefix("~~~")
                  || text.range(of: #"^[-+*]\s+"#, options: .regularExpression) != nil))
          } ?? item.lines.count
        let text = item.lines.prefix(boundary).joined(separator: "\n").trimmingCharacters(
          in: .whitespacesAndNewlines)
        var body = text.isEmpty ? [] : try inline(text)
        let extra = item.lines.dropFirst(boundary).joined(separator: "\n").trimmingCharacters(
          in: .whitespacesAndNewlines)
        if !extra.isEmpty { body += try blocks(extra) }
        while index < items.count, items[index].indent > depth {
          body.append(try list(depth: items[index].indent))
        }
        if body.first?.type != "paragraph" { body.insert(.paragraph(), at: 0) }
        children.append(.object(["type": .string("listItem"), "content": .array(body)]))
      }
      var attrs: [String: JSONValue] = ["start": .number(Decimal(first.start))]
      if let style = first.style { attrs["type"] = .string(style) }
      return .object([
        "type": .string("orderedList"), "attrs": .object(attrs), "content": .array(children),
      ])
    }
    let result = try list(depth: 0)
    return !leadingText.isEmpty || leadingEmptyParagraph
      ? [.paragraph(leadingText), result] : [result]
  }
}
