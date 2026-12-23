import AppKit
import KangarooCore

extension NativeApp {
  func formatEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-format-" + UUID().uuidString)
    let fixture = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_FORMAT_FIXTURE"].map {
      URL(fileURLWithPath: $0)
    }
    let store = try BundleStore.create(
      at: fixture ?? root.appendingPathComponent("format.kangaroo"))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    defer {
      formatPopover?.close()
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Formatting: " + message) }
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
    }
    func select(_ path: [Int], _ location: Int, _ length: Int = 0) {
      restoreSelection(
        EditorSelection(path: path, range: NSRange(location: location, length: length)))
    }
    func mark(_ node: JSONValue, _ name: String) -> JSONValue {
      node["marks"].array.first { $0.type == name } ?? .null
    }
    var colored = JSONValue.text("中文 👩🏽‍💻 mixed")
    colored["future"] = .bool(true)
    colored["marks"] = .array([
      .object([
        "type": .string("textColor"),
        "attrs": .object(["color": .string("#d94949"), "future": .number(7)]),
      ]),
      .object(["type": .string("bold")]),
    ])
    let paragraph: JSONValue = .object([
      "type": .string("paragraph"), "attrs": .object(["future": .bool(true)]),
      "content": .array([colored]),
    ])
    let code: JSONValue = .object([
      "type": .string("codeBlock"), "content": .array([.text("let value = 1")]),
    ])
    load([paragraph, .paragraph("第二段"), code])
    let before = session.document
    try check(formatButtons.values.allSatisfy { $0.image != nil }, "every toolbar icon resolves")
    select([0], 0, 2)
    setTextColor("#2477c5")
    try check(
      mark(session.document.node(at: [0, 0]), "textColor")["attrs"]["future"].int == 7,
      "existing mark metadata survives color update")
    try check(session.document.node(at: [0, 0])["future"].bool, "text metadata preserved")
    try check(
      mark(session.document.node(at: [0, 1]), "textColor")["attrs"]["color"].string == "#d94949",
      "unselected suffix retains original color")
    try check(formatButtons["textColor"]?.state == .on, "toolbar selected mark")
    session.undo.undo()
    try check(
      session.document == before && focused?.selectedRange() == NSRange(location: 0, length: 2),
      "color undo exact and selection")
    session.undo.redo()
    selectEntireDocument()
    try check(formatButtons["textColor"]?.state == .on, "first selected color activates toolbar")
    setTextColor("#e9bb32", highlight: true)
    try check(session.document.children[2] == code, "cross-block color skips code")
    try check(
      mark(session.document.node(at: [1, 0]), "textHighlight")["attrs"]["color"].string
        == "#e9bb32", "cross-block highlight")
    try check(documentSelection != nil, "cross-block selection restored")
    setTextColor("")
    try check(
      mark(session.document.node(at: [0, 0]), "textColor") == .null,
      "reset removes only selected mark")
    try check(mark(session.document.node(at: [0, 0]), "bold").type == "bold", "reset keeps bold")
    let rendered = RichText.decode(session.document.children[0])
    try check(
      abs(
        (rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil) as! NSColor)
          .alphaComponent - 0.32) < 0.001, "original highlight opacity")
    select([1], 3)
    let beforeTyping = session.document
    setTextColor("#32865b")
    try check(session.document == beforeTyping, "caret mark does not dirty document")
    focused!.insertText("新字", replacementRange: focused!.selectedRange())
    try check(
      mark(session.document.node(at: [1]).children.last!, "textColor")["attrs"]["color"].string
        == "#32865b", "subsequent typing receives stored color")
    session.undo.undo()
    try check(session.document == beforeTyping, "colored typing undo")

    // Heading conversion preserves task metadata and moves list content without changing its order.
    let task: JSONValue = .object([
      "type": .string("taskList"),
      "content": .array([
        .object([
          "type": .string("taskItem"),
          "attrs": .object([
            "id": .string("stable-task"), "checked": .bool(true),
            "calendar": .object(["startDate": .string("2026-11-30")]),
          ]), "content": .array([.paragraph("安排会议")]),
        ])
      ]),
    ])
    load([.paragraph("标题层级"), task, .paragraph("正文")])
    for level in 1...6 {
      select([0], 2)
      setHeadingLevel(level)
      try check(
        session.document.children[0]["attrs"]["level"].int == level
          && focused?.selectedRange().location == 2, "heading level and caret")
    }
    setHeadingLevel(0)
    try check(session.document.children[0].type == "paragraph", "return to paragraph")
    select([1, 0, 0], 2)
    setHeadingLevel(3)
    try check(
      session.document.node(at: [1, 0])["attrs"]["headingLevel"].int == 3, "task heading level")
    try check(
      session.document.node(at: [1, 0])["attrs"]["id"].string == "stable-task"
        && session.document.node(at: [1, 0])["attrs"]["checked"].bool,
      "task identity and checked preserved")
    let list: JSONValue = .object([
      "type": .string("bulletList"),
      "content": .array([
        .object(["type": .string("listItem"), "content": .array([.paragraph("First")])]),
        .object(["type": .string("listItem"), "content": .array([.paragraph("Second")])]),
      ]),
    ])
    load([list, .paragraph("End")])
    let originalList = session.document
    selectEntireDocument()
    setHeadingLevel(2)
    try check(
      session.document.children.dropLast().allSatisfy { $0.type == "heading" } && session.document.children.last == .paragraph(),
      "multi-list selection converted to headings")
    try check(
      DocumentModel.plainText(Array(session.document.children.dropLast())) == "First\nSecond\nEnd",
      "list text order unchanged")
    session.undo.undo()
    try check(
      session.document == originalList && documentSelection != nil,
      "list headings undo and document selection")

    // Links preserve selected formatting; editing a caret inside a link expands to its full run.
    load([paragraph, .paragraph("链接目标")])
    select([0], 0, 2)
    let context = linkContext()!
    try commitLink(
      label: context.label, href: "https://example.com/path?q=中文", context: context,
      session: session, before: selection())
    try check(
      mark(session.document.node(at: [0, 0]), "bold").type == "bold", "link preserves bold")
    select([0], 1)
    let editContext = linkContext()!
    try check(
      editContext.label == "中文" && editContext.source == "[中文](https://example.com/path?q=中文)",
      "caret expands existing link")
    try commitLink(
      label: editContext.label, href: "https://example.org", context: editContext, session: session,
      before: selection())
    try check(
      mark(session.document.node(at: [0, 0]), "link")["attrs"]["href"].string
        == "https://example.org", "link destination updated")
    let linked = session.document
    let unlink = linkContext()!
    try commitLink(
      label: unlink.label, href: "", context: unlink, session: session, before: selection(),
      remove: true)
    try check(mark(session.document.node(at: [0, 0]), "link") == .null, "unlink preserves text")
    session.undo.undo()
    try check(session.document == linked, "unlink undo")
    select([1], 4)
    let insertion = linkContext()!
    try commitLink(
      label: "网页", href: "https://example.net", context: insertion, session: session,
      before: selection())
    try check(
      focused?.selectedRange().location == 4 + "[网页](https://example.net)".utf16.count && focused?.selectedRange().length == 0,
      "new link insertion caret")
    let valid = session.document
    do {
      try commitLink(
        label: "bad", href: "javascript:alert(1)", context: linkContext()!, session: session,
        before: selection())
      throw BundleFailure("Formatting: unsafe link unexpectedly accepted")
    } catch let error as BundleFailure {
      try check(!error.message.contains("unexpectedly"), "unsafe address rejected")
    }
    try check(session.document == valid, "invalid address no edit")

    // Table rectangles apply a color only to selected cells and undo in one step.
    let table: JSONValue = .object([
      "type": .string("table"),
      "content": .array(
        (0..<2).map { row in
          .object([
            "type": .string("tableRow"),
            "content": .array(
              (0..<2).map { col in
                .object([
                  "type": .string("tableCell"),
                  "attrs": .object(["colspan": .number(1), "rowspan": .number(1)]),
                  "content": .array([.paragraph("Cell \(row),\(col)")]),
                ])
              }),
          ])
        }),
    ])
    load([.paragraph("原生格式工具栏"), table, paragraph])
    restoreSelection(
      EditorSelection(
        path: [1], range: NSRange(location: 0, length: 0),
        tableCells: TableCellSelection(path: [1], rows: 0...1, columns: 0...0)))
    setTextColor("#7954b3")
    try check(
      mark(session.document.node(at: [1, 1, 0, 0, 0]), "textColor")["attrs"]["color"].string
        == "#7954b3", "table selected column colored")
    try check(
      mark(session.document.node(at: [1, 1, 1, 0, 0]), "textColor") == .null,
      "table unselected column untouched")
    session.undo.undo()
    try check(
      session.document.children[1] == table && selectedTableCells != nil,
      "table color one undo selection")
    session.undo.redo()
    select([0], 0)
    setHeadingLevel(2)
    select([2], 0, 2)
    try commitLink(
      label: "中文", href: "https://example.org/native", context: linkContext()!, session: session,
      before: selection())
    select([2], 0, "[中文](https://example.org/native)".utf16.count)
    setTextColor("#e9bb32", highlight: true)
    try store.save(session.document)
    try check(
      try BundleStore(url: store.url).originalDocument == session.document,
      "formatted file save/reopen exact")
    select([2], 0, 2)
    window.contentView!.layoutSubtreeIfNeeded()
    showTextColors(formatButtons["textColor"]!)
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    try check(formatPopover?.isShown == true, "color popover visible")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-format.png")
    if let palette = formatPopover?.contentViewController?.view {
      try mediaScreenshot(palette, path: "/private/tmp/kangaroo-native-color-picker.png")
    }
    guard let palette = formatPopover as? FormatChoiceMenu else { throw BundleFailure("Missing text color panel") }
    palette.rows[3].performClick(nil)
    try check(
      mark(session.document.node(at: [2, 0]), "textColor")["attrs"]["color"].string == "#32865b",
      "actual color button applies to saved selection")
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    try check(formatPopover?.isShown == false, "color choice dismisses popover")
    guard let linkContext = focused.flatMap({ linkActionContext($0, offset: 0) }) else { throw BundleFailure("Missing selected link") }
    showContextLinkEditor(linkContext)
    guard let dialog = formatPopover as? ContextLinkDialog, dialog.isShown else { throw BundleFailure("Missing link dialog") }
    dialog.destination.stringValue = "https://example.com/edited"
    dialog.save()
    try check(
      mark(session.document.node(at: [2, 0]), "link")["attrs"]["href"].string
        == "https://example.com/edited", "actual link panel save")
    showHeadingPalette(formatButtons["heading"]!)
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    try check(formatPopover?.isShown == true, "heading popover visible")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-heading.png")
    if let panel = formatPopover?.contentViewController?.view {
      try mediaScreenshot(panel, path: "/private/tmp/kangaroo-native-heading-picker.png")
    }
    guard let headingMenu = formatPopover as? FormatChoiceMenu else { throw BundleFailure("Missing heading menu") }
    headingMenu.rows.last?.performClick(nil)
    try check(session.document.children[2]["attrs"]["level"].int == 6, "actual H6 menu selection")
    let inline = formatButtons["inline-math"]
    let block = formatButtons["block-math"]
    try check(inline?.image != nil && block?.image != nil && inline !== block,
      "separate inline and block formula toolbar buttons")
    print(
      "PASS native formatting: colors/highlights, metadata, H1–H6/task/list headings, link editing/insertion, mixed toolbar states, table rectangles, stored marks, undo and save/reopen"
    )
  }
}
