import AppKit
import KangarooCore
import PDFKit

extension NativeApp {
  func exportChecks() throws {
    let original = sessions
    let originalIndex = activeIndex
    let provider = exportDestinationProvider
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "kangaroo-export-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let root = URL(
      fileURLWithPath: ProcessInfo.processInfo.environment["KANGAROO_NATIVE_EXPORT_DIR"]
        ?? directory.path)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      exportDestinationProvider = provider
      sessions = original
      activeIndex = originalIndex
      render()
      try? FileManager.default.removeItem(at: directory)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Export: " + label) }
    }
    func node(_ type: String, _ attrs: [String: JSONValue] = [:], _ children: [JSONValue] = [])
      -> JSONValue
    {
      .object(["type": .string(type), "attrs": .object(attrs), "content": .array(children)])
    }
    let session = Session(
      try BundleStore.create(at: directory.appendingPathComponent("导出 <测试>.kangaroo")))
    let other = Session(
      try BundleStore.create(at: directory.appendingPathComponent("后台标签.kangaroo")))
    sessions = [session, other]
    activeIndex = 0
    var link = JSONValue.text("[中文链接](https://example.com/export)")
    link["marks"] = .array([
      node("link", ["href": .string("https://example.com/export")]), node("bold"),
    ])
    let png = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: png)
    NSColor.systemTeal.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: 240, height: 100)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let bytes = png.representation(using: .png, properties: [:])!
    let table = node(
      "table", [:],
      [
        node(
          "tableRow", [:],
          [
            node(
              "tableHeader",
              [
                "colspan": .number(2), "rowspan": .number(1),
                "colwidth": .array([.number(160), .number(240)]),
              ], [.paragraph("合并表头")])
          ]),
        node(
          "tableRow", [:],
          [
            node(
              "tableCell",
              ["colspan": .number(1), "rowspan": .number(1), "colwidth": .array([.number(160)]),
                "backgroundColor": .string("#123456")],
              [node("paragraph", [:], [.text("左列"), DocumentModel.settingMark(.text("指定颜色"),
                name: "textColor", attributes: .object(["color": .string("#ffce87")]))])]),
            node(
              "tableCell",
              [
                "colspan": .number(1), "rowspan": .number(1), "colwidth": .array([.number(240)]),
                "textAlign": .string("right"), "backgroundColor": .string("#fff4cc"),
              ], [.paragraph("右列")]),
          ]),
      ])
    let document = node(
      "doc", [:],
      [
        node("heading", ["level": .number(1)], [.text("原生导出 Native Export")]),
        node("paragraph", [:], [.text("未保存内容 😀，"), link, .text("，保留排版。")]),
        node(
          "taskList", [:],
          [
            node(
              "taskItem", ["checked": .bool(true), "headingLevel": .number(3)],
              [
                .paragraph("待办标题"),
                node("bulletList", [:], [node("listItem", [:], [.paragraph("嵌套项目")])]),
              ])
          ]),
        node("blockquote", [:], [.paragraph("引用内容 Quote")]),
        node(
          "codeBlock", ["language": .string("swift")],
          [.text("let greeting = \"你好\"\nprint(greeting)")]),
        table,
        node(
          "image",
          ["src": .string("attachments/图片.png"), "alt": .string("暂存图片"), "width": .number(240)]),
        node(
          "paragraph", [:],
          [.text("行内公式 "), node("kangarooInlineMath", ["latex": .string("E=mc^2")])]),
        node("kangarooBlockMath", ["latex": .string("\\frac{a+b}{\\sqrt{x}}")]),
        node(
          "kangarooAttachment", ["href": .string("attachments/资料.zip"), "label": .string("资料.zip")]),
        node("image", ["src": .string("attachments/missing.png"), "alt": .string("缺失图片")]),
      ]
        + (0..<100).map {
          .paragraph("分页内容 \($0) — Native TextKit pagination preserves every paragraph.")
        })
    change(document, session: session, rerender: true, assets: ["attachments/图片.png": bytes])
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 2, length: 3)))
    let savedSelection = selection()
    let before = session.document
    let baseline = session.store.originalDocument
    let revision = session.store.manifest["revision"]
    exportDestinationProvider = { _, _ in nil }
    exportHTML()
    try check(
      session.document == before
        && (selection()?.path == savedSelection?.path
          && selection()?.range == savedSelection?.range),
      "cancel preserves edit and caret")
    exportDestinationProvider = { _, format in
      root.appendingPathComponent("native-export." + format.rawValue)
    }
    exportHTML()
    exportPDF()
    let backgroundFile = root.appendingPathComponent("background.pdf")
    beginExport(NativeExportSnapshot(session), format: .pdf, to: backgroundFile)
    let deadline = Date().addingTimeInterval(25)
    while window.attachedSheet != nil && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try check(window.attachedSheet == nil && (PDFDocument(url: backgroundFile)?.pageCount ?? 0) > 1,
      "background PDF and sheet completion")
    try document.encoded().write(to: root.appendingPathComponent("source.json"))
    let html = try String(
      contentsOf: root.appendingPathComponent("native-export.html"), encoding: .utf8)
    try check(html.contains("background-color: #123456; color: #ffffff") && html.contains("#ffce87"),
      "HTML uses readable inherited ink and retains explicit text colors")
    let projection = try NativePDFExport.attributedText(NativeExportSnapshot(session))
    func pdfInk(_ label: String) -> NSColor? {
      let found = (projection.string as NSString).range(of: label)
      guard found.location != NSNotFound else { return nil }
      return projection.attribute(.foregroundColor, at: found.location, effectiveRange: nil) as? NSColor
    }
    try check(pdfInk("左列") == .white && pdfInk("指定颜色") == RichText.color("#ffce87")
      && pdfInk("右列") == NativePDFExport.ink, "PDF only adjusts unreadable default text")
    try check(html.contains(bytes.base64EncodedString()), "unsaved image embedded exactly")
    try check(
      !html.contains("[中文链接](") && html.contains("https://example.com/export"),
      "editable link rendered as label")
    try check(html.contains("附件未导出") && html.contains("图片未导出"), "missing resources labeled")
    try check(
      html.contains("export-math") && html.contains("colspan=\"2\""), "math image and merged cells")
    let pdf = PDFDocument(url: root.appendingPathComponent("native-export.pdf"))!
    try check(pdf.pageCount >= 3, "multiple A4 pages")
    let text = (pdf.string ?? "").precomposedStringWithCompatibilityMapping
    for value in ["原生导出", "未保存内容", "中文链接", "合并表头", "左列", "右列", "待办标题", "资料.zip", "缺失图片"] {
      try check(text.contains(value), "PDF selectable text: " + value)
    }
    for i in 0..<100 {
      try check(text.contains("分页内容 \(i) —"), "pagination retains paragraph \(i)")
    }
    try check(!text.contains("[中文链接]("), "PDF source syntax removed")
    for index in 0..<pdf.pageCount {
      let page = pdf.page(at: index)!
      let bounds = page.bounds(for: .mediaBox)
      try check(
        abs(bounds.width - NativePDFExport.paper.width) < 0.1
          && abs(bounds.height - NativePDFExport.paper.height) < 0.1, "A4 dimensions")
    }
    try check(
      (0..<pdf.pageCount).flatMap { pdf.page(at: $0)!.annotations }.contains {
        $0.url?.absoluteString == "https://example.com/export"
      }, "PDF active hyperlink")
    try check(
      session.document == before && session.store.originalDocument == baseline
        && session.store.manifest["revision"] == revision && session.dirty,
      "export never saves source")
    try check(
      (selection()?.path == savedSelection?.path && selection()?.range == savedSelection?.range),
      "export retains active selection")
    session.undo.undo()
    try check(session.document == .emptyDocument, "undo remains available after export")
    session.undo.redo()
    try check(session.document == before, "redo remains available after export")
    activeIndex = 1
    render()
    let active = current
    let item = tabMenu(for: session).items.first { $0.identifier?.rawValue == "exportHTML" }!
    tabMenuAction(item)
    try check(current === active, "export background tab without activation")
    try check(
      try String(contentsOf: root.appendingPathComponent("native-export.html"), encoding: .utf8)
        == html, "background export contents")
    do {
      try writeExport(
        NativeExportSnapshot(session), format: .html,
        to: session.store.url.appendingPathComponent("unsafe.html"))
      throw BundleFailure("Export: accepted source location")
    } catch let failure as BundleFailure {
      try check(failure.message.contains("文档包外"), "source path rejected")
    }
    try check(
      try BundleStore(url: session.store.url).originalDocument == baseline, "disk source unchanged")
    other.document = .emptyDocument
    let empty = PDFDocument(data: try NativePDFExport.data(NativeExportSnapshot(other)))!
    try check(empty.pageCount == 1, "empty document is one valid PDF page")
    // Pagination must preserve tall table rows and wrapped code, not just normal paragraphs.
    let tallRows = (0..<70).map { i in
      node(
        "tableRow", [:],
        [
          node(
            "tableCell", ["colspan": .number(1), "rowspan": .number(1)], [.paragraph("行号 \(i)")]),
          node(
            "tableCell", ["colspan": .number(1), "rowspan": .number(1)], [.paragraph("右侧内容 \(i)")]),
        ])
    }
    other.document = node(
      "doc", [:],
      [
        node("table", ["layoutMode": .string("fixed")], tallRows),
        node(
          "codeBlock", [:],
          [
            .text(
              (0..<80).map { "line_\($0): " + String(repeating: "abcdefghij", count: 10) }.joined(
                separator: "\n"))
          ]),
      ])
    let paginated = try NativePDFExport.data(NativeExportSnapshot(other))
    try paginated.write(to: root.appendingPathComponent("native-export-pagination.pdf"))
    let complex = PDFDocument(data: paginated)!
    let complexText = (complex.string ?? "").precomposedStringWithCompatibilityMapping
    try check(complex.pageCount > 3, "table and code span pages")
    for i in 0..<70 {
      try check(
        complexText.contains("行号 \(i)") && complexText.contains("右侧内容 \(i)"),
        "table row across page: \(i)")
    }
    for i in 0..<80 { try check(complexText.contains("line_\(i):"), "code line across page: \(i)") }
    let headers = node("tableRow", [:], ["HeaderOne", "HeaderTwo"].map {
      node("tableHeader", ["colspan": .number(1), "rowspan": .number(1)], [.paragraph($0)])
    })
    other.document = node("doc", [:], [node("table", [:], [headers] + tallRows)])
    let repeated = PDFDocument(data: try NativePDFExport.data(NativeExportSnapshot(other)))!
    try check(repeated.pageCount > 1 && (0..<repeated.pageCount).allSatisfy {
      repeated.page(at: $0)?.string?.contains("HeaderOne") == true
    }, "table headers repeat on continuation pages")
    var cancel = NativeExportSnapshot(other)
    cancel.onProgress = { if $0 == 2 { throw CocoaError(.userCancelled) } }
    let prior = root.appendingPathComponent("cancel.pdf")
    try Data("original".utf8).write(to: prior)
    do {
      try writeExport(cancel, format: .pdf, to: prior)
      throw BundleFailure("Cancellation ignored")
    } catch let error as CocoaError where error.code == .userCancelled {}
    try check(try Data(contentsOf: prior) == Data("original".utf8), "cancel preserves existing file")
    // An over-height cell must be split at visual line boundaries.
    other.document = node(
      "doc", [:],
      [
        node(
          "table", [:],
          [
            node(
              "tableRow", [:],
              [
                node(
                  "tableCell", ["colspan": .number(1), "rowspan": .number(1)],
                  [.paragraph((0..<500).map { "长单元格标记\($0)" }.joined(separator: " "))])
              ])
          ])
      ])
    do {
      let tall = PDFDocument(data: try NativePDFExport.data(NativeExportSnapshot(other)))!
      let text = (tall.string ?? "").precomposedStringWithCompatibilityMapping.replacingOccurrences(
        of: "\n", with: "")
      for i in 0..<500 { try check(text.contains("长单元格标记\(i)"), "tall cell cannot silently clip") }
    }
    let preserved = root.appendingPathComponent("existing.html")
    try Data("existing export".utf8).write(to: preserved)
    other.document = node("doc", [:], [node("futureUnknownBlock")])
    do {
      try writeExport(NativeExportSnapshot(other), format: .html, to: preserved)
      throw BundleFailure("Export: unknown block was omitted")
    } catch let failure as BundleFailure {
      try check(failure.message.contains("futureUnknownBlock"), "unknown content fails explicitly")
    }
    try check(
      try String(contentsOf: preserved, encoding: .utf8) == "existing export",
      "render failure preserves existing export")
    other.document = .emptyDocument
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    focused!.setMarkedText(
      "输入法导出", selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    exportDestinationProvider = { _, _ in root.appendingPathComponent("ime.html") }
    exportHTML()
    try check(
      try String(contentsOf: root.appendingPathComponent("ime.html"), encoding: .utf8).contains(
        "输入法导出"), "export commits IME once")
    other.undo.undo()
    try check(other.document == .emptyDocument, "IME undo retained")
    // A standalone PNG makes visual review independent of a PDF viewer window.
    let first = pdf.page(at: 0)!.thumbnail(of: NSSize(width: 1000, height: 1414), for: .mediaBox)
    if let tiff = first.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
      let data = bitmap.representation(using: .png, properties: [:])
    {
      try data.write(to: root.appendingPathComponent("native-export-preview.png"))
    }
    print(
      "PASS native HTML/PDF export: staged images, math, tables, links, pagination, cancel, background tab, source isolation and undo. Output: \(root.path)"
    )
  }
}
