import Foundation
import Markdown

/// CommonMark/GFM is parsed by Swift/cmark. Kangaroo's raw link source, math and
/// block media conventions are applied to that syntax tree, without a web runtime.
public enum MarkdownImport {
  public static func parse(_ source: String) throws -> JSONValue {
    let parser = Parser(source.replacingOccurrences(of: "\r\n", with: "\n"))
    var content = try parser.blocks(Document(parsing: parser.source, options: [.disableSmartOpts]))
    if content.isEmpty { content = [.paragraph()] }
    // The real file-import entry point reloads Markdown and triggers Tiptap's
    // trailing-node transaction even when the document contains no media/tasks.
    if let last = content.last, last.type != "paragraph" { content.append(.paragraph()) }
    let result: JSONValue = .object(["type": .string("doc"), "content": .array(content)])
    try DocumentModel.validate(result)
    return result
  }

  // Keep nonstandard online image destinations literal. In particular, an
  // escaped opening parenthesis must not start an inline formula.
  static func isLiteralImage(_ text: String) -> Bool {
    guard text.hasPrefix("!["), text.hasSuffix(")"), !text.contains("\n"),
      let bracket = text.firstIndex(of: "]") else { return false }
    let suffix = text[text.index(after: bracket)...]
    if suffix.hasPrefix(#"\("#) || suffix.hasPrefix("([") { return true }
    guard suffix.hasPrefix("(") else { return false }
    let destination = suffix.dropFirst().prefix { !$0.isWhitespace }
    return destination.lowercased().hasPrefix("http") && destination.contains("\\")
  }

  private final class Parser {
    var source: String
    var bytes: [UInt8] = []
    var lines: [Int] = []
    var math: [String: JSONValue] = [:]
    var orderedLists: [String: TypedMarkdownList] = [:]
    let marker = "KANGAROOMATH" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    init(_ source: String, allowTypedLists: Bool = true) {
      self.source = source.replacingOccurrences(
        of: #"(?m)^(\s*(?:[-+*]|\d+\.) +\[[ xX]\])$"#, with: "$1 ", options: .regularExpression)
      var prepared = self.source.components(separatedBy: "\n")
      for i in prepared.indices {
        if prepared[i].range(of: #"^\s*(?:[-+*]|\d+\.)\s+\[[ xX]\]"#, options: .regularExpression)
          != nil
        {
          prepared[i] = prepared[i].replacingOccurrences(
            of: #"\s*@\+\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?\s*$"#, with: "",
            options: .regularExpression)
        }
      }
      for i in prepared.indices where prepared[i].trimmingCharacters(in: .whitespaces).isEmpty {
        let before = prepared[..<i].last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        )
        let after = prepared[(i + 1)...].first(where: {
          !$0.trimmingCharacters(in: .whitespaces).isEmpty
        })
        if let before, let after, before.trimmingCharacters(in: .whitespaces).hasPrefix(">"),
          after.trimmingCharacters(in: .whitespaces).hasPrefix(">"),
          let prefix = before.range(of: #"^\s*(?:>\s*)+"#, options: .regularExpression)
        {
          prepared[i] = String(before[prefix]).trimmingCharacters(in: .whitespaces) + " "
        }
      }
      self.source = prepared.joined(separator: "\n").replacingOccurrences(
        of: #"(?m)^(\s*(?:[-+*]|\d+\.) +\[[ xX]\])$"#, with: "$1 ", options: .regularExpression)
      if allowTypedLists {
        (self.source, orderedLists) = TypedMarkdownList.extract(self.source, token: marker + "LIST")
      }
      indexSource()
      protectMath()
      indexSource()
    }
    func indexSource() {
      bytes = Array(source.utf8)
      lines = [0] + bytes.indices.filter { bytes[$0] == 10 }.map { $0 + 1 }
    }
    func offset(_ location: SourceLocation) -> Int {
      guard lines.indices.contains(location.line - 1) else { return bytes.count }
      return min(bytes.count, lines[location.line - 1] + max(0, location.column - 1))
    }
    func raw(_ value: Markup) -> String {
      guard let range = value.range else { return "" }
      return String(
        decoding: bytes[offset(range.lowerBound)..<offset(range.upperBound)], as: UTF8.self)
    }
    func node(_ type: String, _ children: [JSONValue] = [], _ attrs: [String: JSONValue] = [:])
      -> JSONValue
    {
      var value: JSONValue = .object(["type": .string(type)])
      if !children.isEmpty { value["content"] = .array(children) }
      if !attrs.isEmpty { value["attrs"] = .object(attrs) }
      return value
    }
    func protectMath() {
      // First parse only to locate code, HTML and link destinations. Their literal
      // dollar/backslash sequences must never become formulas.
      var excluded: [Range<Int>] = []
      func walk(_ value: Markup) {
        if value is CodeBlock || value is InlineCode || value is HTMLBlock || value is InlineHTML
          || value is Link || value is Image
          || (value is Paragraph && MarkdownImport.isLiteralImage(raw(value)))
        {
          if let range = value.range {
            excluded.append(offset(range.lowerBound)..<offset(range.upperBound))
          }
        } else {
          var tags: [(String, Int)] = []
          for child in value.children {
            if let html = child as? InlineHTML, let range = child.range {
              let closing = html.rawHTML.hasPrefix("</")
              let tag = html.rawHTML.dropFirst(closing ? 2 : 1).prefix(while: {
                $0.isLetter || $0.isNumber
              }).lowercased()
              if closing, let index = tags.lastIndex(where: { $0.0 == tag }) {
                excluded.append(tags[index].1..<offset(range.upperBound))
                tags.removeSubrange(index...)
              } else if !closing, !tag.isEmpty, !["br", "img", "hr", "input"].contains(tag) {
                tags.append((tag, offset(range.lowerBound)))
              }
            }
            walk(child)
          }
        }
      }
      walk(Document(parsing: source, options: [.disableSmartOpts]))
      var replacements: [(Range<Int>, String)] = []
      var index = 0
      func escaped(_ at: Int) -> Bool {
        var n = at - 1
        var count = 0
        while n >= 0 && bytes[n] == 92 {
          count += 1
          n -= 1
        }
        return count % 2 == 1
      }
      func starts(_ text: String, _ at: Int) -> Bool {
        let part = Array(text.utf8)
        return at + part.count <= bytes.count && Array(bytes[at..<(at + part.count)]) == part
      }
      while index < bytes.count {
        if let range = excluded.first(where: { $0.contains(index) }) {
          index = range.upperBound
          continue
        }
        if (bytes[index] != 36 && bytes[index] != 92) || escaped(index) {
          index += 1
          continue
        }
        let lineStart = (bytes[..<index].lastIndex(of: 10).map { $0 + 1 }) ?? 0
        let isLineStart = bytes[lineStart..<index].allSatisfy { $0 == 32 || $0 == 9 }
        let block = isLineStart && (starts("$$", index) || starts("\\[", index))
        let bracket = starts(block ? "\\[" : "\\(", index)
        let dollar =
          block
          ? starts("$$", index)
          : bytes[index] == 36 && (index == 0 || bytes[index - 1] != 36)
            && (index + 1 == bytes.count || bytes[index + 1] != 36)
        guard bracket || dollar else {
          index += 1
          continue
        }
        let size = block || bracket ? 2 : 1
        let endToken = bracket ? (block ? "\\]" : "\\)") : (block ? "$$" : "$")
        var end = index + size
        var found = false
        while end < bytes.count {
          if !block && bytes[end] == 10 { break }
          if starts(endToken, end) && !escaped(end) {
            if block {
              let after = end + size
              let lineEnd = bytes[after...].firstIndex(of: 10) ?? bytes.count
              if !bytes[after..<lineEnd].allSatisfy({ $0 == 32 || $0 == 9 }) {
                end += 1
                continue
              }
            }
            found = true
            break
          }
          end += 1
        }
        guard found else {
          index += size
          continue
        }
        var latex = String(decoding: bytes[(index + size)..<end], as: UTF8.self)
        guard !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          index += size
          continue
        }
        if block { latex = latex.trimmingCharacters(in: .whitespacesAndNewlines) }
        let token = marker + "N\(math.count)END"
        math[token] = node(
          block ? "kangarooBlockMath" : "kangarooInlineMath", [],
          ["latex": .string(latex), "delimiter": .string(bracket ? "bracket" : "dollar")])
        let indent = String(decoding: bytes[lineStart..<index], as: UTF8.self)
        replacements.append(
          (index..<(end + size), block ? "\n" + indent + token + "\n" + indent : token))
        index = end + size
      }
      for (range, value) in replacements.reversed() {
        bytes.replaceSubrange(range, with: value.utf8)
      }
      source = String(decoding: bytes, as: UTF8.self)
    }
    func blocks(_ parent: Markup) throws -> [JSONValue] {
      try parent.children.flatMap(block)
    }
    func block(_ value: Markup) throws -> [JSONValue] {
      switch value {
      case let heading as Heading:
        return splitInline(
          try inlines(heading), type: "heading", attrs: ["level": .number(Decimal(heading.level))])
      case let paragraph as Paragraph:
        let text = raw(paragraph).replacingOccurrences(
          of: #"(?m)^[ \t]*(?:>[ \t]*)+"#, with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if MarkdownImport.isLiteralImage(text) { return [.paragraph(text)] }
        for (start, end, delimiter) in [("$$", "$$", "dollar"), ("\\[", "\\]", "bracket")] {
          if text.hasPrefix(start), text.hasSuffix(end), text.count > 4 {
            let body = String(text.dropFirst(2).dropLast(2)).trimmingCharacters(
              in: .whitespacesAndNewlines)
            if !body.isEmpty {
              return [
                node(
                  "kangarooBlockMath", [],
                  ["latex": .string(body), "delimiter": .string(delimiter)])
              ]
            }
          }
        }
        return splitInline(try inlines(paragraph))
      case let code as CodeBlock:
        var text = code.code
        if text.hasSuffix("\n") { text.removeLast() }
        return [
          node(
            "codeBlock", text.isEmpty ? [] : [.text(text)],
            ["language": code.language.map(JSONValue.string) ?? .null])
        ]
      case is ThematicBreak: return [node("horizontalRule")]
      case is BlockQuote: return [node("blockquote", try blocks(value))]
      case is UnorderedList, is OrderedList:
        var result: [JSONValue] = []
        for child in value.children {
          guard let item = child as? ListItem else { continue }
          let task = item.checkbox != nil
          let type = task ? "taskList" : value is OrderedList ? "orderedList" : "bulletList"
          var content = try blocks(item)
          var level = 0
          if task, !content.isEmpty {
            if content[0].type == "heading" {
              level = content[0]["attrs"]["level"].int
              content[0]["type"] = .string("paragraph")
              content[0] = node("paragraph", content[0].children)
            } else if content[0].type == "paragraph", let first = content[0].children.first,
              first.type == "text"
            {
              let text = first["text"].string
              if let range = text.range(of: "^#{1,6} +", options: .regularExpression) {
                level = text[range].prefix(while: { $0 == "#" }).count
                var nodes = content[0].children
                nodes[0]["text"] = .string(String(text[range.upperBound...]))
                if nodes[0]["text"].string.isEmpty { nodes.removeFirst() }
                content[0] = node("paragraph", nodes)
              }
            }
          }
          if content.isEmpty || content[0].type != "paragraph" {
            content.insert(node("paragraph"), at: 0)
          }
          let attrs: [String: JSONValue] =
            task
            ? [
              "checked": .bool(item.checkbox == .checked),
              "id": .string("task-" + UUID().uuidString.lowercased()), "calendar": .null,
              "calendarDiaryOwned": .bool(false), "completedAt": .null,
              "headingLevel": .number(Decimal(level)),
            ] : [:]
          let itemNode = node(task ? "taskItem" : "listItem", content, attrs)
          if result.last?.type == type {
            result[result.count - 1]["content"] = .array(result.last!.children + [itemNode])
          } else {
            result.append(
              node(
                type, [itemNode],
                type == "orderedList"
                  ? ["start": .number(Decimal(max(1, (value as! OrderedList).startIndex)))] : [:]))
          }
        }
        return result
      case let table as Table:
        let rows: [Markup] = [table.head] + Array(table.body.children)
        return [
          node(
            "table",
            try rows.enumerated().map { row, cells in
              node(
                "tableRow",
                try cells.children.enumerated().map { column, cell in
                  let alignment =
                    table.columnAlignments.indices.contains(column)
                    ? table.columnAlignments[column] : nil
                  let align: String? = alignment.map {
                    $0 == .center ? "center" : $0 == .right ? "right" : "left"
                  }
                  return node(
                    row == 0 ? "tableHeader" : "tableCell", splitInline(try inlines(cell)),
                    [
                      "colspan": .number(1), "rowspan": .number(1), "colwidth": .null,
                      "align": align.map(JSONValue.string) ?? .null,
                    ])
                })
            }, ["layoutMode": .string("auto")])
        ]
      case let html as HTMLBlock:
        let rawHTML = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        if let list = orderedLists[rawHTML] {
          return try list.nodes(inline: parseListParagraph) { source in
            let nested = Parser(source)
            return try nested.blocks(Document(parsing: nested.source, options: [.disableSmartOpts]))
          }
        }
        if rawHTML.hasPrefix("<!--") {
          return [node("paragraph")]
        }
        return try HTMLClipboard.parse(html.rawHTML).content.map { value in
          var value = value
          if value.type == "image", value["attrs"]["title"].string.isEmpty {
            value["attrs"]["title"] = .null
          }
          return value
        }
      default: throw BundleFailure("尚不能导入此 Markdown 结构：\(type(of: value))。原文件未修改。")
      }
    }
    /// Force the item title through cmark's inline grammar, including heading-like
    /// and task-like literals. Block content following the title is parsed separately.
    private func parseListParagraph(_ text: String) throws -> [JSONValue] {
      let prefix = marker + "INLINE:"
      let source = text.components(separatedBy: "\n").map { prefix + $0 }.joined(separator: "\n")
      let nested = Parser(source, allowTypedLists: false)
      let doc = Document(parsing: nested.source, options: [.disableSmartOpts])
      guard let paragraph = doc.child(at: 0) as? Paragraph else { return [.paragraph()] }
      var nodes = try nested.inlines(paragraph)
      for i in nodes.indices where nodes[i].type == "text" {
        nodes[i]["text"] = .string(nodes[i]["text"].string.replacingOccurrences(of: prefix, with: ""))
      }
      return splitInline(nodes.filter { $0.type != "text" || !$0["text"].string.isEmpty })
    }
    func splitInline(
      _ nodes: [JSONValue], type: String = "paragraph", attrs: [String: JSONValue] = [:]
    ) -> [JSONValue] {
      var result: [JSONValue] = []
      var pending: [JSONValue] = []
      for value in nodes {
        if DocumentModel.isInline(value) {
          DocumentModel.append(value, to: &pending)
        } else {
          if !pending.isEmpty {
            result.append(node(type, pending, attrs))
            pending = []
          }
          result.append(value)
        }
      }
      if !pending.isEmpty || result.isEmpty { result.append(node(type, pending, attrs)) }
      return result
    }
    func inlines(_ parent: Markup, marks: [JSONValue] = []) throws -> [JSONValue] {
      var result: [JSONValue] = []
      let children = Array(parent.children)
      // Marked keeps indentation on ordinary paragraph lines whose apparent
      // letter marker does not start a new list at this block boundary.
      let literalMarkerLines = parent is Paragraph && raw(parent).range(
        of: #"(?m)^\s*[A-Za-z]+[.)]\s+"#, options: .regularExpression) != nil
      var index = 0
      while index < children.count {
        let child = children[index]
        index += 1
        if let html = child as? InlineHTML {
          let source = html.rawHTML
          if source.hasPrefix("<!--") { continue }
          let tag = source.dropFirst().prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
          if tag.isEmpty { continue }
          var end = index - 1
          if !["br", "img", "hr", "input"].contains(tag) {
            var depth = 1
            for j in index..<children.count {
              guard let next = children[j] as? InlineHTML else { continue }
              if next.rawHTML.lowercased().hasPrefix("</" + tag + ">") {
                depth -= 1
              } else if next.rawHTML.lowercased().hasPrefix("<" + tag + ">") {
                depth += 1
              }
              if depth == 0 {
                end = j
                break
              }
            }
          }
          var fragment = source
          if end >= index, let start = child.range?.lowerBound,
            let finish = children[end].range?.upperBound
          {
            fragment = String(decoding: bytes[offset(start)..<offset(finish)], as: UTF8.self)
            index = end + 1
          }
          let parsed = try HTMLClipboard.parse(fragment).content
          for var node in parsed.flatMap({ $0.type == "paragraph" ? $0.children : [$0] }) {
            if node.type == "text" {
              node = marked(node["text"].string, marks + node["marks"].array)
            }
            if node.type == "image" {
              if node["attrs"]["title"].string.isEmpty { node["attrs"]["title"] = .null }
            }
            DocumentModel.append(node, to: &result)
          }
          continue
        }
        var inlineNodes = try inline(child, marks: marks)
        // The existing ordered-list tokenizer removes two indentation columns,
        // irrespective of the numeric marker's width.
        if child is Text, index >= 2, children[index - 2] is SoftBreak,
          let item = parent.parent as? ListItem, item.parent is OrderedList,
          let position = child.range?.lowerBound, let itemPosition = item.range?.lowerBound,
          position.line > itemPosition.line, !inlineNodes.isEmpty, inlineNodes[0].type == "text"
        {
          let extra = max(0, position.column - itemPosition.column - 2)
          inlineNodes[0]["text"] = .string(
            String(repeating: " ", count: extra) + inlineNodes[0]["text"].string)
        }
        if literalMarkerLines, (index == 1 || children[index - 2] is SoftBreak),
          let position = child.range?.lowerBound, let paragraphStart = parent.range?.lowerBound,
          !(parent.parent is ListItem && parent.parent?.parent is OrderedList)
        {
          let start = lines[position.line - 1]
          let indent = bytes[start...].prefix { $0 == 32 }.count
          let container = parent.parent is ListItem ? paragraphStart.column - 1 : 0
          let spaces = max(0, indent - container)
          if spaces > 0 { DocumentModel.append(marked(String(repeating: " ", count: spaces), marks), to: &result) }
        }
        for value in inlineNodes { DocumentModel.append(value, to: &result) }
      }
      return result
    }
    func marked(_ text: String, _ marks: [JSONValue]) -> JSONValue {
      var value = JSONValue.text(text)
      if !marks.isEmpty {
        let order = [
          "link", "bold", "italic", "strike", "code", "underline", "textColor", "textHighlight",
        ]
        let unique = marks.reduce(into: [JSONValue]()) { result, m in
          result.removeAll { $0.type == m.type }
          result.append(m)
        }
        value["marks"] = .array(
          unique.sorted {
            (order.firstIndex(of: $0.type) ?? 99) < (order.firstIndex(of: $1.type) ?? 99)
          })
      }
      return value
    }
    func imageAlt(_ image: Image) -> String {
      let source = raw(image)
      guard source.hasPrefix("!["), let end = source.range(of: "](") ?? source.range(of: "][")
      else { return image.plainText }
      return String(source[source.index(source.startIndex, offsetBy: 2)..<end.lowerBound])
    }
    func inline(_ value: Markup, marks: [JSONValue]) throws -> [JSONValue] {
      switch value {
      case let text as Text:
        var remainder = text.string
        var result: [JSONValue] = []
        while let next = math.keys.compactMap({ key in remainder.range(of: key).map { (key, $0) } })
          .min(by: { $0.1.lowerBound < $1.1.lowerBound })
        {
          if next.1.lowerBound > remainder.startIndex {
            result.append(marked(String(remainder[..<next.1.lowerBound]), marks))
          }
          let formula = math[next.0]!
          result.append(formula)
          remainder = String(remainder[next.1.upperBound...])
        }
        if !remainder.isEmpty { result.append(marked(remainder, marks)) }
        return result
      case is SoftBreak, is LineBreak: return [node("hardBreak")]
      case let code as InlineCode: return [marked(code.code, marks + [node("code")])]
      case is Strong: return try inlines(value, marks: marks + [node("bold")])
      case is Emphasis: return try inlines(value, marks: marks + [node("italic")])
      case is Strikethrough: return try inlines(value, marks: marks + [node("strike")])
      case let link as Link:
        var source = raw(link)
        if let angle = source.range(of: #"\]\(<([^>]+)>"#, options: .regularExpression),
          !source[angle].contains(where: { $0.isWhitespace })
        {
          source.replaceSubrange(
            angle,
            with: source[angle].replacingOccurrences(of: "<", with: "").replacingOccurrences(
              of: ">", with: ""))
        }
        guard source.hasPrefix("["), source.contains("]("), source.hasSuffix(")") else {
          return [marked(source, marks)]
        }
        guard let destination = MarkdownLinkSource(source) else { return [marked(source, marks)] }
        if destination.href.contains(where: { $0.isWhitespace }), !source.contains("](<") {
          source = destination.retarget(destination.href)
        }
        let attrs: [String: JSONValue] = [
          "href": .string(destination.href),
          "title": destination.title.isEmpty ? .null : .string(destination.title),
          "target": .string("_blank"), "rel": .string("noopener noreferrer nofollow"),
          "class": .null,
        ]
        return [marked(source, marks + [node("link", [], attrs)])]
      case let image as Image:
        return [
          node(
            "image", [],
            [
              "src": .string(image.source ?? ""), "alt": .string(imageAlt(image)),
              "title": image.title.map(JSONValue.string) ?? .null, "width": .null, "height": .null,
              "id": .string("img-" + UUID().uuidString.lowercased()),
            ])
        ]
      default: throw BundleFailure("尚不能导入此 Markdown 行内结构：\(type(of: value))。")
      }
    }
  }
}
