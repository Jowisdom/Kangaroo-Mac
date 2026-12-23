import Foundation

/// Read-only export projection. The editable source document is never rewritten.
public enum DocumentExport {
  /// Existing HTML/PDF export reads the first row's stored column widths.
  public static func columnWidths(_ table: JSONValue) throws -> [Int] {
    let columns = try TableGrid(table).columns
    let first = table.children.first?.children ?? []
    let values = first.flatMap { cell in
      (0..<max(1, cell["attrs"]["colspan"].int)).map { index -> Int in
        let widths = cell["attrs"]["colwidth"].array
        let width = index < widths.count ? widths[index].int : 0
        return width > 0 ? min(10_000, max(60, width)) : 96
      }
    }
    return (0..<columns).map { $0 < values.count ? values[$0] : 96 }
  }
  public static func projection(_ document: JSONValue) -> JSONValue {
    func convert(_ node: JSONValue) -> JSONValue {
      var result = node
      guard case .array = node["content"] else { return result }
      var children = node.children.map(convert)
      if node.type != "codeBlock" {
        for match in EditableLinks.markedMatches(in: children).reversed() {
          let label = NSRange(
            location: match.range.location + 1, length: match.parsed.label.utf16.count)
          var before: [JSONValue] = []
          var inside: [JSONValue] = []
          var after: [JSONValue] = []
          var offset = 0
          for child in children {
            let length = child.type == "text" ? child["text"].string.utf16.count : 1
            defer { offset += length }
            if offset + length <= match.range.location {
              before.append(child)
              continue
            }
            if offset >= NSMaxRange(match.range) {
              after.append(child)
              continue
            }
            guard child.type == "text" else { continue }
            let text = child["text"].string as NSString
            func part(_ from: Int, _ to: Int, into nodes: inout [JSONValue]) {
              guard to > from else { return }
              var copy = child
              copy["text"] = .string(
                text.substring(with: NSRange(location: from - offset, length: to - from)))
              nodes.append(copy)
            }
            part(offset, min(offset + length, match.range.location), into: &before)
            part(
              max(offset, label.location), min(offset + length, NSMaxRange(label)), into: &inside)
            part(max(offset, NSMaxRange(match.range)), offset + length, into: &after)
          }
          children = before + EditableLinks.unescapeLabelRuns(inside) + after
        }
      }
      result["content"] = .array(children)
      if ["tableCell", "tableHeader"].contains(node.type), node["attrs"]["textAlign"].string.isEmpty
      {
        result["attrs"]["textAlign"] = node["attrs"]["align"]
      }
      return result
    }
    return convert(document)
  }

  public static func isAttachment(_ reference: String) -> Bool {
    (reference.removingPercentEncoding ?? reference).hasPrefix("attachments/")
  }

  public static func allowedLink(_ href: String) -> Bool {
    guard !href.isEmpty, !href.unicodeScalars.contains(where: { $0.value < 32 }) else {
      return false
    }
    guard let scheme = URL(string: href)?.scheme?.lowercased() else { return true }
    return ["http", "https", "mailto", "zotero", "file"].contains(scheme)
  }

  public static func html(
    _ document: JSONValue, title: String,
    image: (String) throws -> String?,
    math: (String, Bool) throws -> (source: String, width: Double)? = { _, _ in nil }
  ) throws -> String {
    let escape = HTMLClipboard.escapeHTML
    func omitted(_ label: String, reference: String, image: Bool = false) -> String {
      let badge = image ? "图片未导出" : "附件未导出"
      if image {
        return
          "<figure class=\"export-omitted export-omitted-image\"><div class=\"export-omitted-badge\">\(badge)</div><figcaption>\(label)<div class=\"export-omitted-path\">\(escape(reference.removingPercentEncoding ?? reference))</div></figcaption></figure>"
      }
      return
        "<span class=\"export-inline-resource\" title=\"\(escape(reference.removingPercentEncoding ?? reference))\"><span>\(label)</span><span class=\"export-inline-resource-badge\">\(badge)</span></span>"
    }
    let rendered = try HTMLClipboard.render(
      DocumentSlice(content: projection(document).children),
      nodeOverride: { node in
        let a = node["attrs"]
        if node.type == "image" {
          guard let source = try image(a["src"].string) else {
            return omitted(escape(a["alt"].string), reference: a["src"].string, image: true)
          }
          guard let safe = HTMLClipboard.safeURL(source, image: true) else {
            return escape(a["alt"].string)
          }
          let width = a["width"].int > 0 ? " width=\"\(a["width"].int)\"" : ""
          return "<img src=\"\(escape(safe))\" alt=\"\(escape(a["alt"].string))\"\(width)>"
        }
        if ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].contains(node.type),
          isAttachment(a["href"].string)
        {
          return "<p>" + omitted(escape(a["label"].string), reference: a["href"].string) + "</p>"
        }
        if ["kangarooInlineMath", "kangarooBlockMath"].contains(node.type) {
          let block = node.type == "kangarooBlockMath"
          let source = a["latex"].string
          let body: String
          if let data = try math(source, block) {
            body =
              "<img class=\"export-math\" width=\"\(Int(ceil(data.width)))\" src=\"\(escape(data.source))\" alt=\"\(escape(source))\">"
          } else {
            body = "<code>\(escape(source))</code>"
          }
          return block ? "<div class=\"export-block-math\">\(body)</div>" : body
        }
        return nil
      },
      linkOverride: { mark, label in
        let href = mark["attrs"]["href"].string
        if isAttachment(href) && !href.hasPrefix("attachments/images/") {
          return omitted(label, reference: href)
        }
        guard allowedLink(href) else { return label }
        let title = mark["attrs"]["title"].string
        let tooltip = title.isEmpty ? "" : " title=\"\(escape(title))\""
        return "<a href=\"\(escape(href))\"\(tooltip)>\(label)</a>"
      },
      tablePresentation: { node in
        let widths = try columnWidths(node)
        let total = widths.reduce(0, +)
        let fixed = node["attrs"]["layoutMode"].string == "fixed"
        return (
          "width: \(fixed ? "\(total)px" : "100%"); min-width: \(widths.count * 60)px; table-layout: fixed",
          widths.map { "width: " + (fixed ? "\($0)px" : "\(Double($0) / Double(total) * 100)%") }
        )
      }, tableCellInk: TextContrast.exportInk, coalesceLinks: true)
    guard let start = rendered.range(of: "<!--StartFragment-->"),
      let end = rendered.range(of: "<!--EndFragment-->")
    else {
      throw BundleFailure("无法生成导出正文。")
    }
    return """
      <!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"><title>\(escape(title))</title><style>\(stylesheet)</style></head><body><main class="export-page"><header class="export-header"><h1 class="export-title">\(escape(title))</h1><div class="export-meta">由 Kangaroo 导出为单个 HTML 文件</div></header><article class="export-content">\(rendered[start.upperBound..<end.lowerBound])</article></main></body></html>
      """
  }
}
