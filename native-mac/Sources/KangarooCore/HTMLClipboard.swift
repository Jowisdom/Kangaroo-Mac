import Foundation

public enum HTMLClipboard {
  private static let skipped: Set<String> = [
    "script", "style", "head", "title", "meta", "link", "iframe", "object", "embed", "noscript",
    "template", "input", "button", "select", "textarea",
  ]
  private static let blocks: Set<String> = [
    "p", "div", "section", "article", "header", "footer", "main", "aside", "address", "h1", "h2",
    "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "pre", "table", "hr", "figure",
  ]
  static func node(_ type: String, _ children: [JSONValue] = [], attrs: [String: JSONValue] = [:])
    -> JSONValue
  {
    var result: JSONValue = .object(["type": .string(type)])
    if !children.isEmpty || ["paragraph", "tableRow"].contains(type) {
      result["content"] = .array(children)
    }
    if !attrs.isEmpty { result["attrs"] = .object(attrs) }
    return result
  }
  static func safeURL(_ value: String, image: Bool = false) -> String? {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.unicodeScalars.contains(where: { $0.value < 32 }) else {
      return nil
    }
    if let scheme = URL(string: value)?.scheme?.lowercased() {
      guard
        (image ? ["http", "https", "data", "file"] : ["http", "https", "mailto", "tel", "file"])
          .contains(scheme)
      else { return nil }
      if scheme == "data", !value.lowercased().hasPrefix("data:image/") { return nil }
    }
    return value
  }
  static func declarations(_ style: String) -> [String: String] {
    var result: [String: String] = [:]
    for pair in style.split(separator: ";") {
      guard let colon = pair.firstIndex(of: ":") else { continue }
      let key = pair[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = pair[pair.index(after: colon)...].replacingOccurrences(of: "!important", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      result[key] = value
    }
    return result
  }
  static func color(_ string: String) -> String? {
    let value = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if value.range(of: "^#[0-9a-f]{6}$", options: .regularExpression) != nil { return value }
    if value.range(of: "^#[0-9a-f]{3}$", options: .regularExpression) != nil {
      return "#" + value.dropFirst().map { "\($0)\($0)" }.joined()
    }
    let named = [
      "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000",
      "blue": "#0000ff", "yellow": "#ffff00", "gray": "#808080", "grey": "#808080",
      "purple": "#800080", "orange": "#ffa500",
    ]
    if let found = named[value] { return found }
    if value.hasPrefix("rgb("), value.hasSuffix(")") {
      let pieces = value.dropFirst(4).dropLast().split(separator: ",").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      if pieces.count == 3 {
        let rgb = pieces.compactMap { part -> Int? in
          if part.hasSuffix("%"), let number = Double(part.dropLast()) {
            guard number.isFinite else { return nil }
            return Int((max(0, min(100, number)) * 2.55).rounded())
          }
          return Int(part).map { max(0, min(255, $0)) }
        }
        if rgb.count == 3 { return String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2]) }
      }
    }
    return nil
  }
  public static func parse(_ source: String, sourceAddress: String? = nil) throws -> DocumentSlice {
    var html = source
    // CF_HTML uses UTF-8 byte offsets, not Swift character offsets.
    if source.hasPrefix("Version:"),
      let match = source.range(of: "StartHTML:[0-9]+", options: .regularExpression),
      let offset = Int(source[match].dropFirst(10))
    {
      let bytes = Array(source.utf8)
      if offset >= 0 && offset < bytes.count {
        html = String(decoding: bytes[offset...], as: UTF8.self)
      }
    }
    var tree = try HTMLNode.parse(html)
    if html.range(of: "<(m:omath|v:imagedata)", options: [.regularExpression, .caseInsensitive]) != nil {
      tree = tree.officeContent()
    }
    let sourceURL =
      source.hasPrefix("Version:")
      ? source.components(separatedBy: .newlines).first(where: { $0.hasPrefix("SourceURL:") }).map {
        String($0.dropFirst(10))
      } : nil
    let importer = Importer(tree, sourceURL: sourceURL ?? sourceAddress)
    let content = try importer.flow([tree])
    guard !content.isEmpty else { throw BundleFailure("剪贴板 HTML 没有可粘贴的正文。") }
    try DocumentModel.validate(node("doc", content))
    let paragraphs = content.allSatisfy { $0.type == "paragraph" }
    return DocumentSlice(
      content: content, openStart: paragraphs ? 1 : 0, openEnd: paragraphs ? 1 : 0)
  }

  private final class Importer {
    var rules: [(String, [String: String])] = []
    var wordListFormats: [String: String] = [:]
    var baseURL: URL?
    init(_ tree: HTMLNode, sourceURL: String?) {
      if let sourceURL, let url = URL(string: sourceURL),
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
      {
        baseURL = url
      }
      func scan(_ node: HTMLNode) {
        if node.tag == "base",
          let url = URL(string: node["href"], relativeTo: baseURL)?.absoluteURL,
          ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        {
          baseURL = url
        }
        if node.tag == "style" {
          let regex = try! NSRegularExpression(pattern: "([^{}]+)\\{([^{}]*)\\}")
          let text = node.allText as NSString
          for match in regex.matches(
            in: node.allText, range: NSRange(location: 0, length: text.length))
          {
            let style = declarations(text.substring(with: match.range(at: 2)))
            for selector in text.substring(with: match.range(at: 1)).split(separator: ",") {
              let key = selector.trimmingCharacters(in: .whitespacesAndNewlines)
              if key.range(of: "^[A-Za-z0-9_.#-]+$", options: .regularExpression) != nil {
                rules.append((key, style))
              }
              if key.hasPrefix("@list "), let format = style["mso-level-number-format"] {
                wordListFormats[String(key.dropFirst(6)).trimmingCharacters(in: .whitespaces)] =
                  format
              }
            }
          }
        }
        for child in node.children { scan(child) }
      }
      scan(tree)
      // Stable specificity ordering for the simple tag/class/id rules supported here.
      rules = rules.enumerated().sorted { a, b in
        func score(_ value: String) -> Int {
          value.filter { $0 == "#" }.count * 100 + value.filter { $0 == "." }.count * 10
            + (value.first?.isLetter == true ? 1 : 0)
        }
        let left = score(a.element.0)
        let right = score(b.element.0)
        return left == right ? a.offset < b.offset : left < right
      }.map(\.element)
    }
    func reference(_ value: String, image: Bool = false) -> String? {
      guard let safe = safeURL(value, image: image) else { return nil }
      if URL(string: safe)?.scheme == nil, let baseURL {
        return URL(string: safe, relativeTo: baseURL)?.absoluteURL.absoluteString
      }
      return safe
    }
    func style(_ element: HTMLNode) -> [String: String] {
      var result: [String: String] = [:]
      let classes = element["class"].split(whereSeparator: { $0.isWhitespace }).map(String.init)
      for (selector, attrs) in rules {
        let pieces = selector.split(separator: ".", omittingEmptySubsequences: false).map(
          String.init)
        let matches: Bool
        if selector.hasPrefix("#") {
          matches = element["id"] == String(selector.dropFirst())
        } else {
          matches =
            (pieces[0].isEmpty || pieces[0].lowercased() == element.tag)
            && pieces.dropFirst().allSatisfy { classes.contains($0) }
        }
        if matches { result.merge(attrs) { _, new in new } }
      }
      result.merge(declarations(element["style"])) { _, new in new }
      return result
    }
    func marks(_ element: HTMLNode, inherited: [JSONValue]) -> [JSONValue] {
      var result = inherited
      let css = style(element)
      func set(_ name: String, _ enabled: Bool, attrs: [String: JSONValue] = [:]) {
        result.removeAll { $0.type == name }
        if enabled { result.append(node(name, attrs: attrs)) }
      }
      if ["b", "strong"].contains(element.tag) { set("bold", true) }
      if ["i", "em"].contains(element.tag) { set("italic", true) }
      if element.tag == "u" { set("underline", true) }
      if ["s", "del", "strike"].contains(element.tag) { set("strike", true) }
      if element.tag == "code" { set("code", true) }
      if let weight = css["font-weight"] {
        set("bold", weight.lowercased() == "bold" || (Int(weight) ?? 0) >= 600)
      }
      if let italic = css["font-style"] {
        set("italic", ["italic", "oblique"].contains(italic.lowercased()))
      }
      if let decoration = css["text-decoration"] ?? css["text-decoration-line"] {
        if decoration.contains("underline") { set("underline", true) }
        if decoration.contains("line-through") { set("strike", true) }
      }
      if element.tag == "a", let href = reference(element["href"]) {
        set("link", true, attrs: ["href": .string(href)])
      }
      if let value = color(css["color"] ?? element["color"]) {
        set("textColor", true, attrs: ["color": .string(value)])
      }
      if !["td", "th"].contains(element.tag),
        let value = color(
          element["data-kangaroo-highlight"].isEmpty
            ? (css["background-color"] ?? (element.tag == "mark" ? "yellow" : ""))
            : element["data-kangaroo-highlight"])
      {
        set("textHighlight", true, attrs: ["color": .string(value)])
      }
      return result
    }
    func inline(_ element: HTMLNode, inherited: [JSONValue] = [], pre: Bool = false) throws
      -> [JSONValue]
    {
      if skipped.contains(element.tag) || style(element)["display"] == "none"
        || style(element)["mso-list"]?.lowercased() == "ignore"
      {
        return []
      }
      if element.tag == "#text" {
        let text =
          pre
          ? element.text
          : element.text.replacingOccurrences(
            of: "[ \\t\\r\\n\\f]+", with: " ", options: .regularExpression)
        guard !text.isEmpty else { return [] }
        var value = JSONValue.text(text)
        if !inherited.isEmpty { value["marks"] = .array(inherited) }
        return [value]
      }
      if element.tag == "br" { return [node("hardBreak")] }
      if element["data-kangaroo-math"] == "inline" { return [math(element, block: false)] }
      let updated = marks(element, inherited: inherited)
      return try element.children.flatMap {
        try inline(
          $0, inherited: updated,
          pre: pre || style(element)["white-space"]?.hasPrefix("pre") == true)
      }
    }
    func cleanInline(_ nodes: [JSONValue]) -> [JSONValue] {
      var result: [JSONValue] = []
      for var value in nodes {
        if value.type == "text" {
          var text = value["text"].string
          if result.isEmpty || result.last?.type == "hardBreak"
            || result.last?["text"].string.hasSuffix(" ") == true
          {
            while text.hasPrefix(" ") { text.removeFirst() }
          }
          if text.isEmpty { continue }
          value["text"] = .string(text)
        }
        if value.type == "hardBreak", var previous = result.last, previous.type == "text" {
          previous["text"] = .string(
            previous["text"].string.replacingOccurrences(
              of: " +$", with: "", options: .regularExpression))
          result[result.count - 1] = previous
        }
        DocumentModel.append(value, to: &result)
      }
      if var last = result.last, last.type == "text" {
        last["text"] = .string(
          last["text"].string.replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        )
        if last["text"].string.isEmpty {
          result.removeLast()
        } else {
          result[result.count - 1] = last
        }
      }
      return result
    }
    func math(_ element: HTMLNode, block: Bool) -> JSONValue {
      node(
        block ? "kangarooBlockMath" : "kangarooInlineMath",
        attrs: [
          "latex": .string(element["data-latex"].isEmpty ? element.allText : element["data-latex"]),
          "delimiter": .string(element["data-delimiter"] == "dollar" ? "dollar" : "bracket"),
        ])
    }
    func flow(_ elements: [HTMLNode], inherited: [JSONValue] = []) throws -> [JSONValue] {
      var result: [JSONValue] = []
      var pending: [JSONValue] = []
      func flush() {
        let content = cleanInline(pending)
        if !content.isEmpty { result.append(node("paragraph", content)) }
        pending = []
      }
      func containsBlock(_ element: HTMLNode) -> Bool {
        if skipped.contains(element.tag) { return false }
        if element["data-kangaroo-math"] == "inline" { return false }
        return blocks.contains(element.tag) || element.tag == "img"
          || element.children.contains(where: containsBlock)
      }
      for element in officeLists(elements) {
        if skipped.contains(element.tag) || style(element)["display"] == "none" { continue }
        if element.tag == "img" || element["data-kangaroo-attachment"] != ""
          || element.attributes["data-kangaroo-attachment"] != nil
          || element.attributes["data-kangaroo-pdf"] != nil
          || element.attributes["data-kangaroo-video"] != nil
        {
          flush()
          let image = element.tag == "img"
          let rawReference = image ? element["src"] : element["data-href"]
          if let href = reference(rawReference, image: image) {
            let type =
              image
              ? "image"
              : element.attributes["data-kangaroo-pdf"] != nil
                ? "kangarooPdf"
                : element.attributes["data-kangaroo-video"] != nil
                  ? "kangarooVideo" : "kangarooAttachment"
            var attrs: [String: JSONValue] = [
              image ? "src" : "href": .string(href),
              image ? "alt" : "label": .string(image ? element["alt"] : element["data-label"]),
              "title": .string(element["title"]), "id": .string(UUID().uuidString.lowercased()),
            ]
            let rawWidth =
              element["width"].isEmpty
              ? (style(element)["width"] ?? "").replacingOccurrences(of: "px", with: "")
              : element["width"]
            if let width = Int(rawWidth), width > 0 {
              attrs["width"] = .number(Decimal(width))
            }
            if image { attrs["height"] = .null }
            result.append(node(type, attrs: attrs))
          } else if !element["alt"].isEmpty {
            result.append(.paragraph(element["alt"]))
          }
        } else if element["data-kangaroo-math"] == "block" {
          flush()
          result.append(math(element, block: true))
        } else if blocks.contains(element.tag) {
          flush()
          let updated = marks(element, inherited: inherited)
          switch element.tag {
          case "hr": result.append(node("horizontalRule"))
          case "table": result.append(try table(element))
          case "ul", "ol":
            let task = element["data-type"].lowercased() == "tasklist"
            var items: [JSONValue] = []
            for item in element.children where item.tag == "li" {
              var content = try flow(item.children, inherited: marks(item, inherited: updated))
              if content.first?.type != "paragraph" { content.insert(.paragraph(), at: 0) }
              var attrs: [String: JSONValue] = [:]
              if task {
                attrs = [
                  "checked": .bool(item["data-checked"] == "true"),
                  "id": .string(UUID().uuidString.lowercased()),
                  "headingLevel": .number(
                    Decimal(min(6, max(0, Int(item["data-heading-level"]) ?? 0)))),
                ]
              }
              items.append(node(task ? "taskItem" : "listItem", content, attrs: attrs))
            }
            if !items.isEmpty {
              var attrs: [String: JSONValue] = [:]
              if element.tag == "ol" {
                attrs["start"] = .number(Decimal(max(1, Int(element["start"]) ?? 1)))
                let cssTypes = ["upper-roman": "I", "lower-roman": "i", "upper-alpha": "A",
                                "lower-alpha": "a", "upper-latin": "A", "lower-latin": "a"]
                let firstItem = element.children.first { $0.tag == "li" }
                let markerType = element["type"].isEmpty
                  ? cssTypes[style(element)["list-style-type"] ?? ""]
                    ?? firstItem.flatMap { cssTypes[style($0)["list-style-type"] ?? ""] }
                  : element["type"]
                if let markerType { attrs["type"] = .string(markerType) }
              }
              result.append(node(task ? "taskList" : element.tag == "ol" ? "orderedList" : "bulletList",
                                 items, attrs: attrs))
            }
          case "pre":
            let code = element.children.first(where: { $0.tag == "code" })
            let language =
              code?["class"].split(separator: " ").first(where: { $0.hasPrefix("language-") }).map {
                String($0.dropFirst(9))
              } ?? ""
            func preText(_ node: HTMLNode) -> String {
              if node.tag == "br" { return "\n" }
              if node.tag == "#text" { return node.text }
              return node.children.map(preText).joined()
            }
            let raw = preText(element).replacingOccurrences(of: "\r\n", with: "\n")
            result.append(
              node(
                "codeBlock", raw.isEmpty ? [] : [.text(raw)],
                attrs: language.isEmpty ? [:] : ["language": .string(language)]))
          case "blockquote":
            let children = try flow(element.children, inherited: updated)
            result.append(node("blockquote", children.isEmpty ? [.paragraph()] : children))
          case "p", "h1", "h2", "h3", "h4", "h5", "h6":
            // Images are block nodes in Kangaroo. Split an HTML paragraph around them.
            let pieces = try flow(element.children, inherited: updated)
            for var piece in (pieces.isEmpty ? [.paragraph()] : pieces) {
              if piece.type == "paragraph", element.tag.hasPrefix("h"),
                let level = Int(element.tag.dropFirst())
              {
                piece["type"] = .string("heading")
                piece["attrs"]["level"] = .number(Decimal(level))
              }
              result.append(piece)
            }

          default: result += try flow(element.children, inherited: updated)
          }
        } else if ["html", "body"].contains(element.tag)
          || element.children.contains(where: containsBlock)
        {
          flush()
          result += try flow(element.children, inherited: marks(element, inherited: inherited))
        } else {
          pending += try inline(element, inherited: inherited)
        }
      }
      flush()
      return result
    }
    // Word uses paragraphs plus mso-list metadata instead of semantic lists.
    func officeLists(_ elements: [HTMLNode]) -> [HTMLNode] {
      func info(_ element: HTMLNode) -> (level: Int, tag: String, start: Int, group: String)? {
        guard element.tag == "p", let value = style(element)["mso-list"], value.contains("level")
        else { return nil }
        let parts = value.split(separator: " ").map(String.init)
        let level = min(
          12, max(1, Int(parts.first(where: { $0.hasPrefix("level") })?.dropFirst(5) ?? "1") ?? 1))
        let key = (parts.first ?? "l0") + ":level\(level)"
        func marker(_ n: HTMLNode) -> String {
          style(n)["mso-list"]?.lowercased() == "ignore"
            ? n.allText : n.children.map(marker).joined()
        }
        let label = marker(element).trimmingCharacters(in: .whitespacesAndNewlines)
        let numbered = label.range(of: "^[0-9]+[.)]", options: .regularExpression) != nil
        let format = wordListFormats[key]
        let ordered = format.map { $0 != "bullet" } ?? numbered
        let start = Int(label.prefix(while: { $0.isNumber })) ?? 1
        return (level, ordered ? "ol" : "ul", start, (parts.first ?? "l0") + (parts.last ?? ""))
      }
      var output: [HTMLNode] = []
      var index = 0
      func group(_ level: Int) -> HTMLNode {
        let first = info(elements[index])!
        var items: [HTMLNode] = []
        while index < elements.count {
          if elements[index].tag == "#text",
            elements[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            index += 1
            continue
          }
          guard let current = info(elements[index]), current.level >= level else { break }
          if current.level > level {
            if items.isEmpty {
              items.append(HTMLNode(tag: "li", attributes: [:], text: "", children: []))
            }
            items[items.count - 1].children.append(group(current.level))
            continue
          }
          if current.tag != first.tag || current.group != first.group { break }
          var paragraph = elements[index]
          paragraph.attributes["style"] = (paragraph["style"] + "; mso-list:none")
          items.append(HTMLNode(tag: "li", attributes: [:], text: "", children: [paragraph]))
          index += 1
        }
        return HTMLNode(
          tag: first.tag, attributes: first.tag == "ol" ? ["start": String(first.start)] : [:],
          text: "", children: items)
      }
      while index < elements.count {
        if let value = info(elements[index]) {
          output.append(group(value.level))
        } else {
          output.append(elements[index])
          index += 1
        }
      }
      return output
    }
    func table(_ element: HTMLNode) throws -> JSONValue {
      func rows(_ node: HTMLNode) -> [HTMLNode] {
        node.children.flatMap { child in
          child.tag == "tr"
            ? [child] : ["tbody", "thead", "tfoot"].contains(child.tag) ? rows(child) : []
        }
      }
      let source = rows(element)
      guard !source.isEmpty, source.count <= 10_000 else { throw BundleFailure("剪贴板表格没有有效行。") }
      var occupied = Set<Int>()
      var placed: [(Int, Int, JSONValue)] = []
      var width = 0
      let stride = 10_000
      for (r, row) in source.enumerated() {
        var c = 0
        for cell in row.children where ["td", "th"].contains(cell.tag) {
          let cs = max(1, min(1000, Int(cell["colspan"]) ?? 1))
          let rawRS = Int(cell["rowspan"]) ?? 1
          let rs = min(source.count - r, max(1, rawRS == 0 ? source.count - r : rawRS))
          while (c..<c + cs).contains(where: { occupied.contains(r * stride + $0) }) { c += 1 }
          guard c + cs <= 1000, (c + cs) * source.count <= 1_000_000 else {
            throw BundleFailure("剪贴板表格尺寸过大。")
          }
          var attrs: [String: JSONValue] = [
            "colspan": .number(Decimal(cs)), "rowspan": .number(Decimal(rs)), "colwidth": .null,
          ]
          let widths = cell["data-colwidth"].split(separator: ",").compactMap { Int($0) }
          if widths.count == cs {
            attrs["colwidth"] = .array(widths.map { .number(Decimal(max(0, $0))) })
          }
          let css = style(cell)
          if widths.isEmpty {
            let raw = css["width"] ?? cell["width"]
            let unit = raw.hasSuffix("pt") ? 96.0 / 72.0 : 1.0
            let numeric = raw.replacingOccurrences(of: "px", with: "").replacingOccurrences(
              of: "pt", with: "")
            if let width = Double(numeric), width.isFinite, width > 0, width < 100_000 {
              attrs["colwidth"] = .array(
                (0..<cs).map { _ in
                  .number(Decimal(max(1, Int((width * unit / Double(cs)).rounded()))))
                })
            }
          }
          if let align = css["text-align"] ?? (cell["align"].isEmpty ? nil : cell["align"]),
            ["left", "center", "right", "justify"].contains(align)
          {
            attrs["textAlign"] = .string(align)
          }
          if let background = color(css["background-color"] ?? cell["bgcolor"]) {
            attrs["backgroundColor"] = .string(background)
          }
          let children = try flow(cell.children, inherited: marks(cell, inherited: []))
          placed.append(
            (
              r, c,
              node(
                cell.tag == "th" ? "tableHeader" : "tableCell",
                children.isEmpty ? [.paragraph()] : children, attrs: attrs)
            ))
          for rr in r..<r + rs { for cc in c..<c + cs { occupied.insert(rr * stride + cc) } }
          c += cs
          width = max(width, c)
        }
      }
      guard width > 0 else { throw BundleFailure("剪贴板表格没有有效单元格。") }
      var result: [JSONValue] = []
      for r in source.indices {
        for c in 0..<width where !occupied.contains(r * stride + c) {
          placed.append(
            (
              r, c,
              node(
                "tableCell", [.paragraph()],
                attrs: ["colspan": .number(1), "rowspan": .number(1), "colwidth": .null])
            ))
        }
        result.append(
          node("tableRow", placed.filter { $0.0 == r }.sorted { $0.1 < $1.1 }.map { $0.2 }))
      }
      let table = node("table", result)
      _ = try TableGrid(table)
      return table
    }
  }
}
