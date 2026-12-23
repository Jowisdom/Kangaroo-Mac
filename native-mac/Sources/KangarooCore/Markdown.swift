import Foundation

public enum Markdown {
  public struct Unsupported: LocalizedError {
    public let name: String
    public var errorDescription: String? { "此节点尚未支持无损 Markdown 导出：\(name)。原文件未修改。" }
  }
  public enum ProjectionStyle {
    case literalSafe
    /// Preserve literal text while spelling attachment URLs the same way
    /// the standalone Markdown parser will retain them on reopen.
    case standalone
    fileprivate var escapesLiteralText: Bool { self == .literalSafe || self == .standalone }
    /// Original editor punctuation rules, for UI-derived filename suggestions.
    /// Saved Markdown uses literalSafe to preserve literal block syntax.
    case filenameSuggestion
    case todoProject
    case v3TodoDocument
    fileprivate var usesV3TodoFormatting: Bool { self == .v3TodoDocument || self == .todoProject }
    case diaryTemplate
  }
  private static func escape(_ s: String, mode: ProjectionStyle = .literalSafe) -> String {
    // Escape text before adding formatting. Literal list markers, entities, code,
    // math delimiters and thematic breaks must stay text when reopened as Markdown.
    let punctuation = Set(!mode.escapesLiteralText ? "\\`*_[]~" : "\\`*_{}[]()#+-.!~$=:")
    return s.map { character in
      switch character {
      case "&": return "&amp;"
      case "<": return "&lt;"
      case ">": return "&gt;"
      default: return punctuation.contains(character) ? "\\" + String(character) : String(character)
      }
    }.joined()
  }
  private static func wrap(_ s: String, delimiter: String) -> String {
    let leading = s.prefix(while: { $0.isWhitespace })
    let trailing = s.dropFirst(leading.count).reversed().prefix(while: { $0.isWhitespace })
      .reversed()
    let body = s.dropFirst(leading.count).dropLast(trailing.count)
    guard !body.isEmpty else { return s }
    return String(leading) + delimiter + body + delimiter + String(trailing)
  }
  private static func html(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "<", with: "&lt;")
  }
  private static func href(_ s: String, style: ProjectionStyle) -> String {
    if style.usesV3TodoFormatting || style == .standalone {
      let value = EditableLinks.serializeHref(s)
      return value.contains(where: { $0.isWhitespace }) ? "<" + value + ">" : value
    }
    return "<"
      + s.replacingOccurrences(of: ">", with: "%3E").replacingOccurrences(of: "<", with: "%3C")
      .replacingOccurrences(of: "\n", with: "%0A") + ">"
  }
  private static func inlineContent(_ nodes: [JSONValue], style: ProjectionStyle) throws
    -> String
  {
    let sources = EditableLinks.markedMatches(in: nodes)
    var offset = 0
    var output = ""
    for node in nodes {
      guard node.type == "text" else {
        output += try render(node, style: style)
        offset += 1
        continue
      }
      let text = node["text"].string as NSString
      let end = offset + text.length
      let intersecting = sources.filter { $0.range.location < end && NSMaxRange($0.range) > offset }
      var boundaries = Set([offset, end])
      for match in intersecting {
        boundaries.insert(max(offset, match.range.location))
        boundaries.insert(min(end, NSMaxRange(match.range)))
      }
      let points = boundaries.sorted()
      for (start, finish) in zip(points, points.dropFirst()) where start < finish {
        var part = node
        part["text"] = .string(
          text.substring(with: NSRange(location: start - offset, length: finish - start)))
        let raw = intersecting.contains {
          $0.range.location <= start && NSMaxRange($0.range) >= finish
        }
        output += try render(part, rawLinkSource: raw, style: style)
      }
      offset = end
    }
    return output
  }
  public static func render(_ n: JSONValue, style: ProjectionStyle = .literalSafe) throws
    -> String
  {
    try render(n, rawLinkSource: false, style: style)
  }
  private static func render(_ n: JSONValue, rawLinkSource: Bool, style: ProjectionStyle) throws
    -> String
  {

    let a = n["attrs"]
    func content(_ separator: String = "") throws -> String {
      try n.children.map { try render($0, style: style) }.joined(separator: separator)
    }
    switch n.type {
    case "doc":
      if style == .diaryTemplate, n.children.count == 2, n.children[0].type == "heading",
        n.children[1].type == "paragraph", n.children[1].children.isEmpty {
        return try render(n.children[0], style: .filenameSuggestion)
      }
      let body = try content("\n\n")
      let trailingEmpty = n.children.last.map { $0.type == "paragraph" && $0.children.isEmpty } == true
      let tail = style.usesV3TodoFormatting ? (style == .v3TodoDocument && trailingEmpty && !body.isEmpty ? "" : "\n\n") : "\n"
      let markdown = body + tail
      guard markdown.contains("@") else { return markdown }
      // Legacy completion suffixes are removed from serialized task lines; quoted or marked text stays intact.
      return markdown.replacingOccurrences(
        of: #"(?m)^([ \t]*(?:[-+*]|[0-9]+\.)[ \t]+\[[ xX]\][ \t]+[^\n\r]*?)[ \t]*@\\?\+[0-9]{4}(?:\\?-[0-9]{2}){2}(?: [0-9]{2}\\?:[0-9]{2})?[ \t]*$"#,
        with: "$1", options: .regularExpression)
    case "paragraph":
      return try inlineContent(n.children, style: style).replacingOccurrences(
        of: "\n", with: "  \n")
    case "heading":
      return String(repeating: "#", count: min(6, max(1, a["level"].int))) + " "
        + (try inlineContent(n.children, style: style))
    case "text":
      var s = escape(n["text"].string, mode: style)
      let editableLink = MarkdownLinkSource(n["text"].string)
      let preserveLinkSource =
        rawLinkSource
        || (editableLink.map { parsed in
          n["marks"].array.contains {
            $0.type == "link" && $0["attrs"]["href"].string == parsed.href
          }
        } ?? false)
      if preserveLinkSource { s = n["text"].string }
      if n["marks"].array.contains(where: { $0.type == "code" }) {
        let raw = n["text"].string
        let run =
          raw.components(separatedBy: CharacterSet(charactersIn: "`").inverted).map(\.count).max()
          ?? 0
        let fence = String(repeating: "`", count: max(1, run + 1))
        let pad =
          raw.hasPrefix("`") || raw.hasSuffix("`")
          || (raw.hasPrefix(" ") && raw.hasSuffix(" ") && raw.contains(where: { $0 != " " }))
        s = fence + (pad ? " " : "") + raw + (pad ? " " : "") + fence
      }
      let marks = n["marks"].array
      // A color span surrounds the highlight in the original rich editor's projection.
      let ordered = style.usesV3TodoFormatting ? marks.filter { $0.type != "textColor" } + marks.filter { $0.type == "textColor" } : marks
      for m in ordered where m.type != "code" {
        switch m.type {
        case "bold": s = wrap(s, delimiter: "**")
        case "italic": s = wrap(s, delimiter: "*")
        case "strike": s = wrap(s, delimiter: "~~")
        case "underline":
          s = !style.escapesLiteralText ? wrap(s, delimiter: "++") : "<u>\(s)</u>"
        case "link":
          if !preserveLinkSource {
            let title = m["attrs"]["title"].string.replacingOccurrences(of: "\\", with: "\\\\")
              .replacingOccurrences(of: "\"", with: "\\\"")
            s =
              "[\(s)](\(href(m["attrs"]["href"].string, style: style))\(title.isEmpty ? "" : " \"" + title + "\""))"
          }
        case "textColor":
          if !style.escapesLiteralText {
            let color = m["attrs"]["color"].string.lowercased()
            if color.range(of: #"^#[0-9a-f]{6}$"#, options: .regularExpression) != nil {
              s = "<span style=\"color: \(color)\">\(s)</span>"
            }
            continue
          }
          s = "<span style=\"color: \(html(m["attrs"]["color"].string))\">\(s)</span>"
        case "textHighlight":
          if !style.escapesLiteralText {
            let color = m["attrs"]["color"].string.lowercased()
            if color.range(of: #"^#[0-9a-f]{6}$"#, options: .regularExpression) != nil,
              let rgb = Int(color.dropFirst(), radix: 16)
            {
              s =
                "<mark data-kangaroo-highlight=\"\(color)\" style=\"background-color: rgba(\(rgb >> 16), \((rgb >> 8) & 255), \(rgb & 255), 0.32); color: inherit\">\(s)</mark>"
            }
            continue
          }
          s = "<mark style=\"background-color: \(html(m["attrs"]["color"].string))\">\(s)</mark>"
        default: throw Unsupported(name: m.type)
        }
      }
      return s
    case "hardBreak": return "\n"
    case "horizontalRule": return "---"
    case "blockquote":
      return try content("\n\n").components(separatedBy: "\n").map { style.usesV3TodoFormatting && $0.isEmpty ? ">" : "> " + $0 }.joined(
        separator: "\n")
    case "codeBlock":
      let text = n.children.map { $0["text"].string }.joined()
      let language = a["language"].string.components(separatedBy: .newlines).joined()
      let marker = language.contains("`") ? "~" : "`"
      let fence = String(
        repeating: marker,
        count: max(
          3,
          (text.components(separatedBy: CharacterSet(charactersIn: marker).inverted).map(\.count)
            .max() ?? 0) + 1))
      return fence + language + "\n" + text + (text.hasSuffix("\n") ? "" : "\n") + fence
    case "bulletList", "orderedList", "taskList":
      let listStart = OrderedListMarker.start(in: a)
      let listStyle = a["type"].string
      if style.escapesLiteralText, n.type == "orderedList", ["a", "A"].contains(listStyle) {
        let firstLabel = OrderedListMarker.label(start: listStart, index: 0, style: listStyle)
        // Some existing HTML/JSON lists have no unambiguous Markdown start
        // (C could mean 3 or 100, and an initial AAA is parsed as A + AA).
        if listStart > 702 || OrderedListMarker(String(firstLabel.dropLast())).style != listStyle {
          return try HTMLClipboard.render(.init(content: [n]), fragmentOnly: true)
        }
      }
      return try n.children.enumerated().map { i, child in
        let prefix =
          n.type == "orderedList"
          ? OrderedListMarker.label(start: listStart, index: i, style: listStyle) + " "
          : n.type == "taskList" ? (child["attrs"]["checked"].bool ? "- [x] " : "- [ ] ") : "- "
        if style.usesV3TodoFormatting || (n.type == "orderedList" && !a["type"].string.isEmpty) {
          let level = child.type == "taskItem" ? min(6, max(0, child["attrs"]["headingLevel"].int)) : 0
          var text = prefix + String(repeating: "#", count: level)
          for (index, block) in child.children.enumerated() {
            let lines = try render(block, style: style).components(separatedBy: "\n")
            if index > 0 {
              text += (block.type == "paragraph" ? "\n\n" : "\n") + "  "
            } else if level > 0 && lines.first != "" { text += " " }
            let firstOrderedParagraph = block.type == "paragraph" && index == 0 && n.type == "orderedList"
            text += lines.first ?? ""
            for line in lines.dropFirst() {
              // In v3 an indented continuation consumes two structural spaces.
              // Protect an intentional leading space in the saved Markdown.
              let structuralIndent = !firstOrderedParagraph || (style.escapesLiteralText && line.first?.isWhitespace == true)
              text += (structuralIndent ? "\n  " : "\n") + line
            }
          }
          return text
        }
        let body = try render(child, style: style).components(separatedBy: "\n")
        return prefix + (body.first ?? "")
          + body.dropFirst().map { "\n" + String(repeating: " ", count: prefix.count) + $0 }.joined()
      }.joined(separator: "\n")
    case "listItem", "taskItem":
      let level = n.type == "taskItem" ? min(6, max(0, a["headingLevel"].int)) : 0
      return (level > 0 ? String(repeating: "#", count: level) + " " : "") + (try content("\n"))
    case "table":
      let grid = try TableGrid(n)
      var rows = try (0..<grid.rows).map { row in
        try (0..<grid.columns).map { column -> String in
          let cell = grid.cell(row: row, column: column)!
          guard cell.row == row && cell.column == column else { return "" }
          return try render(cell.node, style: style).replacingOccurrences(
            of: "|", with: "\\|"
          )
          .replacingOccurrences(of: "\n", with: "<br>")
        }
      }
      let alignment = (0..<grid.columns).map { column -> String in
        let attrs = grid.cell(row: 0, column: column)!.node["attrs"]
        let align =
          attrs["textAlign"].string.isEmpty ? attrs["align"].string : attrs["textAlign"].string
        return align == "center" ? ":---:" : align == "right" ? "---:" : "---"
      }
      rows.insert(alignment, at: 1)
      return rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    case "tableRow": return try content(" | ")
    case "tableCell", "tableHeader": return try content("\n")
    case "image":
      // markdown-it leaves escaped punctuation in image children as text_special;
      // its HTML renderer then drops it from alt text. Use an HTML image for
      // non-plain labels, which both the existing editor and CommonMark accept.
      let alt = a["alt"].string
      let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .,:;-!?/()"))
      if alt.unicodeScalars.contains(where: { !plain.contains($0) })
        || a["src"].string.contains(where: { "&<>\\\"\r\n".contains($0) })
        || a["title"].string.contains(where: { "&<>\r\n".contains($0) })
      {
        let title = a["title"].string.isEmpty ? "" : " title=\"\(html(a["title"].string))\""
        return "<img src=\"\(html(a["src"].string))\" alt=\"\(html(alt))\"\(title)>"
      }
      let title = a["title"].string.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      let suffix = title.isEmpty ? "" : " \"" + title + "\""
      return "![\(alt)](\(href(a["src"].string, style: style))\(suffix))"
    case "kangarooAttachment", "kangarooPdf", "kangarooVideo":
      var title = a["title"].string.replacingOccurrences(
        of: #"\s*\[kangaroo-attachment-id=[^\]]+\]\s*"#, with: " ", options: .regularExpression
      ).trimmingCharacters(in: .whitespaces)
      if !a["identity"].string.isEmpty {
        title += (title.isEmpty ? "" : " ") + "[kangaroo-attachment-id=\(a["identity"].string)]"
      }
      if n.type == "kangarooPdf" {
        title = MediaEditing.titleWithPDFWidth(title, width: max(120, a["width"].int == 0 ? 560 : a["width"].int))
      }
      let suffix =
        title.isEmpty
        ? ""
        : " \""
          + title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
            of: "\"", with: "\\\"") + "\""
      return
        "[\(escape(a["label"].string.isEmpty ? a["href"].string : a["label"].string))](\(href(a["href"].string, style: style))\(suffix))"
    case "kangarooInlineMath":
      return a["delimiter"].string == "dollar"
        ? "$\(a["latex"].string)$" : "\\(\(a["latex"].string)\\)"
    case "kangarooBlockMath":
      return a["delimiter"].string == "dollar"
        ? "$$\n\(a["latex"].string)\n$$" : "\\[\n\(a["latex"].string)\n\\]"
    default: throw Unsupported(name: n.type)
    }
  }
}
