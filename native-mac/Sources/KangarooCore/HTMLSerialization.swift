import Foundation

extension HTMLClipboard {
  static func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }
  public static func render(
    _ slice: DocumentSlice, mediaReference: (String) throws -> String = { $0 },
    nodeOverride: (JSONValue) throws -> String? = { _ in nil },
    linkOverride: (JSONValue, String) -> String? = { _, _ in nil },
    tablePresentation: (JSONValue) throws -> (style: String, columns: [String])? = { _ in nil },
    tableCellInk: (String) -> String? = { _ in nil },
    coalesceLinks: Bool = false, fragmentOnly: Bool = false
  ) throws -> String {
    func attrs(_ values: [String: String]) -> String {
      values.sorted { $0.key < $1.key }.map { " \($0.key)=\"\(escapeHTML($0.value))\"" }.joined()
    }
    func renderNode(_ node: JSONValue) throws -> String {
      if let rendered = try nodeOverride(node) { return rendered }
      let a = node["attrs"]
      func content() throws -> String { try renderNodes(node.children) }
      func wrap(_ tag: String, _ attributes: [String: String] = [:]) throws -> String {
        "<\(tag)\(attrs(attributes))>\(try content())</\(tag)>"
      }
      switch node.type {
      case "doc": return try content()
      case "text":
        var text = escapeHTML(node["text"].string)
        for mark in node["marks"].array.reversed() {
          let tag: String
          let attributes: [String: String]
          switch mark.type {
          case "bold":
            tag = "strong"
            attributes = [:]
          case "italic":
            tag = "em"
            attributes = [:]
          case "underline":
            tag = "u"
            attributes = [:]
          case "strike":
            tag = "s"
            attributes = [:]
          case "code":
            tag = "code"
            attributes = [:]
          case "link":
            if let rendered = linkOverride(mark, text) {
              text = rendered
              continue
            }
            guard let href = safeURL(mark["attrs"]["href"].string) else { continue }
            tag = "a"
            attributes = ["href": href]
          case "textColor":
            guard let value = color(mark["attrs"]["color"].string) else { continue }
            tag = "span"
            attributes = ["style": "color: \(value)"]
          case "textHighlight":
            guard let value = color(mark["attrs"]["color"].string) else { continue }
            tag = "mark"
            attributes = ["data-kangaroo-highlight": value, "style": "background-color: \(value)"]
          default: throw BundleFailure("无法复制此文字格式：\(mark.type)")
          }
          text = "<\(tag)\(attrs(attributes))>\(text)</\(tag)>"
        }
        return text
      case "paragraph": return try wrap("p")
      case "heading": return try wrap("h\(min(6,max(1,a["level"].int)))")
      case "hardBreak": return "<br>"
      case "horizontalRule": return "<hr>"
      case "blockquote": return try wrap("blockquote")
      case "codeBlock":
        return
          "<pre><code\(attrs(a["language"].string.isEmpty ? [:] : ["class":"language-"+a["language"].string]))>\(escapeHTML(node.children.map { $0["text"].string }.joined()))</code></pre>"
      case "bulletList": return try wrap("ul")
      case "orderedList":
        var attrs = ["start": String(OrderedListMarker.start(in: a))]
        if !a["type"].string.isEmpty { attrs["type"] = a["type"].string }
        return try wrap("ol", attrs)
      case "listItem": return try wrap("li")
      case "taskList": return try wrap("ul", ["data-type": "taskList"])
      case "taskItem":
        return
          "<li\(attrs(["data-type":"taskItem","data-checked":a["checked"].bool ? "true":"false","data-heading-level":String(a["headingLevel"].int)]))><label><input type=\"checkbox\" disabled\(a["checked"].bool ? " checked" : "")></label><div>\(try content())</div></li>"
      case "table":
        if let layout = try tablePresentation(node) {
          let columns = layout.columns.map { "<col\(attrs(["style": $0]))>" }.joined()
          return
            "<div class=\"tableWrapper\"><table\(attrs(["style": layout.style]))><colgroup>\(columns)</colgroup><tbody>\(try content())</tbody></table></div>"
        }
        return "<table><tbody>\(try content())</tbody></table>"
      case "tableRow": return try wrap("tr")
      case "tableCell", "tableHeader":
        var attributes = [
          "colspan": String(max(1, a["colspan"].int)), "rowspan": String(max(1, a["rowspan"].int)),
        ]
        if !a["colwidth"].array.isEmpty {
          attributes["data-colwidth"] = a["colwidth"].array.map { String($0.int) }.joined(
            separator: ",")
        }
        var styles = [String]()
        let widths = a["colwidth"].array.map(\.int)
        if !widths.isEmpty, widths.allSatisfy({ $0 > 0 }) {
          styles.append("width: \(widths.reduce(0,+))px")
        }
        if ["left", "center", "right", "justify"].contains(a["textAlign"].string) {
          styles.append("text-align: " + a["textAlign"].string)
        }
        if let color = color(a["backgroundColor"].string) {
          styles.append("background-color: " + color)
          if let ink = tableCellInk(color).flatMap(Self.color) { styles.append("color: " + ink) }
        }
        if !styles.isEmpty { attributes["style"] = styles.joined(separator: "; ") }
        return try wrap(node.type == "tableHeader" ? "th" : "td", attributes)
      case "image":
        let reference = try mediaReference(a["src"].string)
        guard let src = safeURL(reference, image: true) else { return escapeHTML(a["alt"].string) }
        var attributes = ["src": src, "alt": a["alt"].string, "title": a["title"].string]
        if a["width"].int > 0 { attributes["width"] = String(a["width"].int) }
        return "<img\(attrs(attributes))>"
      case "kangarooAttachment", "kangarooPdf", "kangarooVideo":
        let reference = try mediaReference(a["href"].string)
        guard let href = safeURL(reference) else { return escapeHTML(a["label"].string) }
        let name =
          node.type == "kangarooPdf"
          ? "data-kangaroo-pdf"
          : node.type == "kangarooVideo" ? "data-kangaroo-video" : "data-kangaroo-attachment"
        return
          "<div\(attrs([name:"","data-href":href,"data-label":a["label"].string,"title":a["title"].string,"width":String(a["width"].int)]))><a\(attrs(["href":href]))>\(escapeHTML(a["label"].string))</a></div>"
      case "kangarooInlineMath", "kangarooBlockMath":
        let tag = node.type == "kangarooInlineMath" ? "span" : "div"
        return
          "<\(tag)\(attrs(["data-kangaroo-math":tag == "span" ? "inline":"block","data-latex":a["latex"].string,"data-delimiter":a["delimiter"].string]))>\(escapeHTML(a["latex"].string))</\(tag)>"
      default: throw BundleFailure("无法复制此内容类型：\(node.type)")
      }
    }
    func renderNodes(_ nodes: [JSONValue]) throws -> String {
      var output = ""
      var index = 0
      while index < nodes.count {
        let node = nodes[index]
        guard coalesceLinks, node.type == "text",
          let mark = node["marks"].array.first(where: { $0.type == "link" })
        else {
          output += try renderNode(node)
          index += 1
          continue
        }
        var inner = ""
        while index < nodes.count, nodes[index].type == "text",
          nodes[index]["marks"].array.first(where: { $0.type == "link" }) == mark
        {
          var part = nodes[index]
          part["marks"] = .array(part["marks"].array.filter { $0.type != "link" })
          inner += try renderNode(part)
          index += 1
        }
        if let rendered = linkOverride(mark, inner) {
          output += rendered
        } else if let href = safeURL(mark["attrs"]["href"].string) {
          output += "<a\(attrs(["href": href]))>\(inner)</a>"
        } else {
          output += inner
        }
      }
      return output
    }
    var content = slice.content
    if content.allSatisfy({ ["tableCell", "tableHeader"].contains($0.type) }), !content.isEmpty {
      content = [node("tableRow", content)]
    }
    if content.allSatisfy({ $0.type == "tableRow" }), !content.isEmpty {
      content = [node("table", content)]
    }
    if content.allSatisfy({ $0.type == "listItem" }), !content.isEmpty {
      content = [node("bulletList", content)]
    }
    if content.allSatisfy({ $0.type == "taskItem" }), !content.isEmpty {
      content = [node("taskList", content)]
    }
    let fragment = try renderNodes(content)
    if fragmentOnly { return fragment }
    return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body><!--StartFragment-->"
      + fragment + "<!--EndFragment--></body></html>"
  }
}
