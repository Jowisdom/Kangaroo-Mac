import AppKit
import KangarooCore

/// TextKit paginates native attributed text directly into Core Graphics PDF pages.
/// No HTML importer, web view, browser print engine or screenshot of the editor.
enum NativePDFExport {
  static let keepWithNext = NSAttributedString.Key("KangarooKeepWithNext")
  static let headerRow = NSAttributedString.Key("KangarooHeaderRow")
  static let codeBackground = NSAttributedString.Key("KangarooExportCodeBackground")
  static let quoteBackground = NSAttributedString.Key("KangarooExportQuoteBackground")
  static let paper = NSSize(width: 595.276, height: 841.89)
  static let margin: CGFloat = 14 * 72 / 25.4
  static var width: CGFloat { paper.width - 2 * margin }
  static let ink = RichText.color("#2f261d")!

  static func attributedText(_ snapshot: NativeExportSnapshot) throws -> NSAttributedString {
    let result = NSMutableAttributedString(string: "")
    func mathImage(_ rendered: MathRenderResult) -> NSImage {
      // Materialize with an unflipped graphics context. A lazy SwiftMath drawing
      // handler otherwise inherits TextKit's flipped PDF attachment context.
      if let bytes = NativeExportSnapshot.mathPNG(rendered.image), let bitmap = NSImage(data: bytes)
      {
        bitmap.size = rendered.image.size
        return bitmap
      }
      return rendered.image
    }
    func image(_ value: NSImage, maxWidth: CGFloat, descent: CGFloat = 0) -> NSAttributedString {
      let scale = min(
        1, maxWidth / max(1, value.size.width),
        (paper.height - 2 * margin - 24) / max(1, value.size.height))
      let attachment = NSTextAttachment()
      attachment.image = value
      attachment.bounds = NSRect(
        x: 0, y: -descent * scale, width: value.size.width * scale,
        height: value.size.height * scale)
      return NSAttributedString(attachment: attachment)
    }
    func inline(_ nodes: [JSONValue], font: NSFont, available: CGFloat, ink: NSColor) throws -> NSAttributedString
    {
      let text = NSMutableAttributedString(string: "")
      for (index, node) in nodes.enumerated() {
        if node.type == "kangarooInlineMath" {
          let rendered = MathRendering.render(
            node["attrs"]["latex"].string, size: font.pointSize, block: false, color: ink)
          if rendered.error == nil {
            text.append(image(mathImage(rendered), maxWidth: available, descent: rendered.descent))
          } else {
            text.append(
              NSAttributedString(
                string: node["attrs"]["latex"].string,
                attributes: [.font: font, .foregroundColor: ink]))
          }
          continue
        }
        guard ["text", "hardBreak"].contains(node.type) else {
          throw BundleFailure("PDF 暂不能导出行内节点：\(node.type)")
        }
        guard
          node["marks"].array.allSatisfy({
            ["bold", "italic", "underline", "strike", "code", "link", "textColor", "textHighlight"]
              .contains($0.type)
          })
        else { throw BundleFailure("PDF 包含暂不支持的文字格式。") }
        var attributes = RichText.attributes(node, font: font)
        attributes.removeValue(forKey: .sourceNode)
        if !node["marks"].array.contains(where: { $0.type == "textColor" }) {
          attributes[.foregroundColor] = ink
        }
        if node["marks"].array.contains(where: { $0.type == "code" }) {
          attributes[.backgroundColor] = NSColor(white: 0.94, alpha: 1)
          if !node["marks"].array.contains(where: { $0.type == "textColor" }) {
            attributes[.foregroundColor] = Self.ink
          }
        }
        var string = node.type == "hardBreak" ? "\u{2028}" : node["text"].string
        if let href = attributes[.link] as? String {
          if DocumentExport.isAttachment(href) {
            attributes.removeValue(forKey: .link)
            let next = index + 1 < nodes.count ? nodes[index + 1] : .null
            if next.type != "text"
              || next["marks"].array.first(where: { $0.type == "link" })?["attrs"]["href"].string
                != href
            {
              string += "〔附件未导出〕"
            }
          } else if let url = URL(string: href), url.scheme != nil, DocumentExport.allowedLink(href)
          {
            attributes[.link] = url
            if !node["marks"].array.contains(where: { $0.type == "textColor" }) {
              attributes[.foregroundColor] = RichText.color("#b15d1a")
            }
          } else {
            attributes.removeValue(forKey: .link)
          }
          attributes[.underlineColor] = RichText.color("#b15d1a")
        }
        text.append(NSAttributedString(string: string, attributes: attributes))
      }
      return text
    }
    func append(_ text: NSAttributedString, style: NSMutableParagraphStyle, font: NSFont) {
      let paragraph = NSMutableAttributedString(attributedString: text)
      paragraph.append(
        NSAttributedString(string: "\n", attributes: [.font: font, .foregroundColor: ink]))
      paragraph.addAttribute(
        .paragraphStyle, value: style, range: NSRange(location: 0, length: paragraph.length))
      result.append(paragraph)
    }
    func blocks(
      _ nodes: [JSONValue], indent: CGFloat = 0, prefix: String = "",
      textBlocks: [NSTextBlock] = [], available: CGFloat = width,
      alignment: NSTextAlignment = .left, taskHeading: Int = 0, bold: Bool = false
    ) throws {
      let ink: NSColor
      if let background = textBlocks.last?.backgroundColor,
        NativeTheme.contrast(Self.ink, on: background) < 4.5 {
        ink = NativeTheme.contrastingInk(for: background)
      } else { ink = Self.ink }
      for (index, node) in nodes.enumerated() {
        try snapshot.checkpoint()
        let a = node["attrs"]
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.35
        style.paragraphSpacing = 8
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.alignment = alignment
        style.textBlocks = textBlocks
        style.lineBreakMode = .byWordWrapping
        let heading = node.type == "heading" ? a["level"].int : (index == 0 ? taskHeading : 0)
        let size: CGFloat =
          heading > 0 ? [23.1, 17.82, 14.3, 12.32, 11, 10.12][min(5, heading - 1)] : 11
        let serif =
          NSFont(name: heading > 0 || bold ? "Georgia-Bold" : "Georgia", size: size)
          ?? .systemFont(ofSize: size, weight: heading > 0 || bold ? .bold : .regular)
        let font: NSFont =
          node.type == "codeBlock" ? .monospacedSystemFont(ofSize: 10, weight: .regular) : serif
        switch node.type {
        case "paragraph", "heading", "codeBlock":
          let text = NSMutableAttributedString(
            string: index == 0 ? prefix : "", attributes: [.font: font, .foregroundColor: ink])
          text.append(try inline(node.children, font: font, available: available - indent, ink: ink))
          if heading > 0 { style.paragraphSpacingBefore = 10 }
          if index == 0 && !prefix.isEmpty { style.headIndent += 16 }
          if node.type == "codeBlock" {
            text.mutableString.replaceOccurrences(
              of: "\n", with: "\u{2028}", range: NSRange(location: 0, length: text.length))
            style.lineBreakMode = .byCharWrapping
            style.firstLineHeadIndent += 8
            style.headIndent += 8
            style.tailIndent = -8
            text.addAttribute(
              codeBackground, value: true, range: NSRange(location: 0, length: text.length))
            text.addAttribute(
              .foregroundColor, value: RichText.color("#f7efe5")!,
              range: NSRange(location: 0, length: text.length))
          }
          let start = result.length
          append(text, style: style, font: font)
          if heading > 0 && textBlocks.isEmpty {
            result.addAttribute(keepWithNext, value: true, range: NSRange(location: start, length: result.length - start))
          }
        case "bulletList", "orderedList", "taskList":
          for (itemIndex, item) in node.children.enumerated() {
            let start = result.length
            let marker =
              node.type == "orderedList"
              ? "\(max(1, a["start"].int) + itemIndex). "
              : node.type == "taskList" ? (item["attrs"]["checked"].bool ? "☑ " : "☐ ") : "• "
            try blocks(
              item.children, indent: indent + 14, prefix: marker, textBlocks: textBlocks,
              available: available, alignment: alignment,
              taskHeading: item["attrs"]["headingLevel"].int)
            if node.type == "taskList", item["attrs"]["checked"].bool, result.length > start {
              let range = (result.string as NSString).paragraphRange(
                for: NSRange(location: start, length: 0))
              let from = start + marker.utf16.count
              if NSMaxRange(range) > from {
                result.addAttribute(
                  .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                  range: NSRange(location: from, length: NSMaxRange(range) - from))
              }
            }
          }
        case "blockquote":
          let start = result.length
          try blocks(
            node.children, indent: indent + 12, textBlocks: textBlocks,
            available: available - 12, alignment: alignment)
          result.addAttribute(
            quoteBackground, value: indent,
            range: NSRange(location: start, length: result.length - start))
        case "table":
          let grid = try TableGrid(node)
          let table = NSTextTable()
          table.numberOfColumns = grid.columns
          table.layoutAlgorithm = .fixedLayoutAlgorithm
          table.collapsesBorders = true
          table.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
          let widths = try DocumentExport.columnWidths(node)
          let total = CGFloat(widths.reduce(0, +))
          let tableWidth =
            a["layoutMode"].string == "fixed" ? min(available, total * 0.75) : available
          table.setValue(tableWidth, type: .absoluteValueType, for: .width)
          let header = textBlocks.isEmpty && grid.cells.filter { $0.row == 0 }
            .allSatisfy { $0.node.type == "tableHeader" && $0.rowSpan == 1 }
          for cell in grid.cells {
            let start = result.length
            let block = NSTextTableBlock(
              table: table, startingRow: cell.row, rowSpan: cell.rowSpan,
              startingColumn: cell.column, columnSpan: cell.columnSpan)
            let fraction =
              CGFloat(widths[cell.column..<cell.column + cell.columnSpan].reduce(0, +)) / total
            block.setValue(100 * fraction, type: .percentageValueType, for: .width)
            block.setWidth(0.5, type: .absoluteValueType, for: .border)
            block.setWidth(5, type: .absoluteValueType, for: .padding)
            block.setBorderColor(NSColor(white: 0.8, alpha: 1))
            block.backgroundColor =
              RichText.color(cell.node["attrs"]["backgroundColor"].string)
              ?? (cell.node.type == "tableHeader" ? NSColor(white: 0.95, alpha: 1) : .white)
            let alignment: NSTextAlignment =
              ["center": .center, "right": .right, "justify": .justified][
                cell.node["attrs"]["textAlign"].string] ?? .left
            try blocks(
              cell.node.children.isEmpty ? [.paragraph()] : cell.node.children,
              textBlocks: textBlocks + [block], available: tableWidth * fraction - 10,
              alignment: alignment, bold: cell.node.type == "tableHeader")
            if header && cell.row == 0 {
              result.addAttribute(headerRow, value: true, range: NSRange(location: start, length: result.length - start))
            }
          }
        case "image":
          let text: NSAttributedString
          if let bytes = try snapshot.imageBytes(a["src"].string), let value = NSImage(data: bytes)
          {
            let requested = a["width"].int > 0 ? CGFloat(a["width"].int) * 0.75 : available
            text = image(value, maxWidth: min(available - indent, requested))
          } else {
            text = NSAttributedString(
              string: a["alt"].string + "〔图片未导出〕", attributes: [.font: font, .foregroundColor: ink])
          }
          append(text, style: style, font: font)
        case "kangarooBlockMath":
          let rendered = MathRendering.render(a["latex"].string, size: 12, block: true, color: ink)
          style.alignment = .center
          let text =
            rendered.error == nil
            ? image(mathImage(rendered), maxWidth: available - indent)
            : NSAttributedString(
              string: a["latex"].string, attributes: [.font: font, .foregroundColor: ink])
          append(text, style: style, font: font)
        case "kangarooAttachment", "kangarooPdf", "kangarooVideo":
          append(
            NSAttributedString(
              string: a["label"].string + "〔附件未导出〕",
              attributes: [.font: font, .foregroundColor: ink]), style: style, font: font)
        case "horizontalRule":
          append(
            NSAttributedString(
              string: "────────────────────────────────",
              attributes: [.font: font, .foregroundColor: NSColor.lightGray]), style: style,
            font: font)
        default: throw BundleFailure("PDF 暂不能导出内容类型：\(node.type)")
        }
      }
    }
    try blocks(DocumentExport.projection(snapshot.document).children)
    if result.length == 0 {
      result.append(
        NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 11)]))
    }
    return result
  }

  static func data(_ snapshot: NativeExportSnapshot) throws -> Data {
    try snapshot.checkpoint()
    let storage = NSTextStorage(attributedString: try attributedText(snapshot))
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let output = NSMutableData()
    var bounds = CGRect(origin: .zero, size: paper)
    guard let consumer = CGDataConsumer(data: output),
      let context = CGContext(
        consumer: consumer, mediaBox: &bounds,
        [kCGPDFContextTitle: snapshot.title, kCGPDFContextCreator: "Kangaroo Native"]
          as CFDictionary)
    else { throw BundleFailure("无法创建 PDF。") }
    var closed = false
    defer { if !closed { context.closePDF() } }
    // Lay out once at print width. A bounded NSTextContainer can accept a whole
    // over-height table cell and silently clip its tail. Instead cut *between*
    // visual lines, taking every column's occupied interval into account.
    let pageHeight = paper.height - 2 * margin
    let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    layout.ensureLayout(for: container)
    let all = layout.glyphRange(for: container)
    guard all.length == layout.numberOfGlyphs, all.length > 0 else {
      throw BundleFailure("此内容无法分页，请检查图片或单元格。")
    }
    struct Line {
      var top, bottom: CGFloat
      var glyphs: NSRange
      var keep: Bool
      var table: ObjectIdentifier?
      var header: Bool
    }
    var lines = [Line]()
    layout.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, _ in
      let character = layout.characterIndexForGlyph(at: glyphs.location)
      let attrs = storage.attributes(at: character, effectiveRange: nil)
      let style = attrs[.paragraphStyle] as? NSParagraphStyle
      let block = style?.textBlocks.first as? NSTextTableBlock
      lines.append(Line(top: rect.minY, bottom: rect.maxY, glyphs: glyphs,
        keep: attrs[keepWithNext] != nil, table: block.map { ObjectIdentifier($0.table) },
        header: attrs[headerRow] != nil))
    }
    lines.sort { $0.top == $1.top ? $0.glyphs.location < $1.glyphs.location : $0.top < $1.top }
    var rows = [Line]()
    for line in lines {
      if let last = rows.last, last.bottom > line.top + 0.01 {
        let i = rows.count - 1
        rows[i].bottom = max(last.bottom, line.bottom)
        rows[i].glyphs = NSUnionRange(last.glyphs, line.glyphs)
        rows[i].header = last.header && line.header
      } else { rows.append(line) }
    }
    var headers = [ObjectIdentifier: Line]()
    for row in rows where row.header {
      guard let id = row.table else { continue }
      if let previous = headers[id] {
        var combined = previous
        combined.bottom = row.bottom
        combined.glyphs = NSUnionRange(previous.glyphs, row.glyphs)
        headers[id] = combined
      } else { headers[id] = row }
    }

    func draw(_ glyphs: NSRange, sourceY: CGFloat, height: CGFloat, at y: CGFloat) {
      context.saveGState()
      context.translateBy(x: margin, y: paper.height - margin - y + sourceY)
      context.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      context.clip(to: CGRect(x: 0, y: sourceY, width: width, height: height))
      layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, _ in
        let character = layout.characterIndexForGlyph(at: lineGlyphs.location)
        let attributes = storage.attributes(at: character, effectiveRange: nil)
        if attributes[codeBackground] != nil {
          RichText.color("#2a221c")!.setFill()
          NSBezierPath(rect: rect.insetBy(dx: 0, dy: -2)).fill()
        } else if let inset = attributes[quoteBackground] as? CGFloat {
          let region = NSRect(
            x: rect.minX + inset, y: rect.minY - 3, width: max(0, rect.width - inset),
            height: rect.height + 8)
          NSColor(white: 0.97, alpha: 1).setFill()
          NSBezierPath(rect: region).fill()
          RichText.color("#b15d1a")!.setFill()
          NSBezierPath(
            rect: NSRect(x: region.minX, y: region.minY, width: 3, height: region.height)
          ).fill()
        }
      }
      layout.drawBackground(forGlyphRange: glyphs, at: .zero)
      layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
      NSGraphicsContext.restoreGraphicsState()
      context.restoreGState()
      let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      storage.enumerateAttribute(.link, in: characters) { value, range, _ in
        guard let url = value as? URL else { return }
        let links = NSIntersectionRange(
          layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), glyphs)
        layout.enumerateEnclosingRects(
          forGlyphRange: links, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
          in: container
        ) { rect, _ in
          let pageRect = CGRect(
            x: margin + rect.minX, y: paper.height - margin - y + sourceY - rect.maxY, width: rect.width,
            height: rect.height)
          context.setURL(url as CFURL, for: pageRect)
        }
      }
    }
    var start = 0, page = 0
    while start < rows.count {
      page += 1
      try snapshot.checkpoint(page)
      let row = rows[start]
      var header = row.table.flatMap { headers[$0] }
      if let h = header, h.bottom >= row.top || h.bottom - h.top > pageHeight / 3 { header = nil }
      let reserve = header.map { $0.bottom - $0.top + 15 } ?? 0
      let top = start == 0 ? 0 : max(rows[start - 1].bottom, row.top - 7)
      let limit = top + pageHeight - reserve
      var end = start
      while end < rows.count && rows[end].bottom <= limit - (rows[end].table == nil ? 0 : 6) { end += 1 }
      guard page <= 10000, end > start else {
        throw BundleFailure("此内容无法分页，请缩小过大的图片或单元格后重试。")
      }
      if end < rows.count {
        var breakAt = end
        while breakAt > start && (rows[breakAt - 1].keep || rows[breakAt - 1].header) { breakAt -= 1 }
        if breakAt > start { end = breakAt }
      }
      context.beginPDFPage(nil)
      context.setFillColor(NSColor.white.cgColor)
      context.fill(bounds)
      if let header {
        draw(header.glyphs, sourceY: max(0, header.top - 6), height: reserve - 2, at: 0)
      }
      let bottom = min(limit, end == rows.count ? limit : rows[end].top,
        rows[end - 1].bottom + 7)
      // Cells in adjacent columns can interleave in vertical order. Clip the
      // union of their glyph ranges while keeping TextKit's row-span geometry.
      let glyphs = rows[start..<end].reduce(row.glyphs) { NSUnionRange($0, $1.glyphs) }
      draw(glyphs, sourceY: top, height: bottom - top, at: reserve)
      context.endPDFPage()
      start = end
    }
    guard page > 0 else { throw BundleFailure("此内容无法分页。") }
    context.closePDF()
    closed = true
    return output as Data
  }
}
