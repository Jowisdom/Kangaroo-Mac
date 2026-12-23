import AppKit
import KangarooCore

extension NativeApp {
  func blockEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-block-" + UUID().uuidString)
    let fixture = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_BLOCK_FIXTURE"].map {
      URL(fileURLWithPath: $0)
    }
    let store = try BundleStore.create(
      at: fixture ?? root.appendingPathComponent("blocks.kangaroo"))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    defer {
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Block editor: " + label) }
    }
    func load(_ content: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(content)])
      session.undo.removeAllActions()
      render()
    }
    func focus(_ path: [Int], _ offset: Int = 0) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: offset, length: 0)))
    }
    var grid = TableEditing.create(rows: 2, columns: 3)
    for row in 0...1 {
      for col in 0...2 { grid.replace(at: [row,col,0], with: .paragraph("cell")) }
    }
    let cells = TableCellSelection(path: [0], rows: 0...1, columns: 1...2)
    for type in ["bulletList", "orderedList", "taskList", "blockquote", "codeBlock"] {
      load([grid])
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0), tableCells: cells))
      applyBlockFormat(type)
      try check(selectedTableCells == cells && blockFormatState(type) == .on
        && session.document.node(at: [0,0,0,0]).type == "paragraph"
        && session.document.node(at: [0,1,2,0]).type == type, "rectangle " + type)
      session.undo.undo()
      try check(session.document.children == [grid] && selectedTableCells == cells, "rectangle undo")
      session.undo.redo()
      try check(blockFormatState(type) == .on && selectedTableCells == cells, "rectangle redo")
    }
    load([.paragraph("中文 😀 List"), .paragraph("Second"), .paragraph("Last")])
    let original = session.document
    focus([0], 3)
    formatButtons["bulletList"]!.performClick(nil)
    try check(
      session.document.children[0].type == "bulletList" && focused?.nodePath == [0, 0, 0],
      "toolbar creates list")
    try check(
      focused?.selectedRange().location == 3 && formatButtons["bulletList"]?.state == .on,
      "list caret and toolbar")
    session.undo.undo()
    try check(
      session.document == original && focused?.nodePath == [0]
        && focused?.selectedRange().location == 3, "list undo caret")
    session.undo.redo()
    toggleOrderedList()
    try check(session.document.children[0].type == "orderedList", "list type switches")
    focused!.insertNewline(nil)
    try check(session.document.children[0].children.count == 2, "Enter splits new native list")
    focused!.insertTab(nil)
    try check(focused!.nodePath.count == 5, "Tab nests list item")
    focused!.insertBacktab(nil)
    try check(focused!.nodePath.count == 3, "Shift Tab lifts list item")
    toggleOrderedList()
    try check(focused?.nodePath == [1], "toggle lifts selected item")

    load([.paragraph("Alpha"), .paragraph("Beta"), .paragraph("Gamma")])
    let from = try DocumentModel.position(in: session.document, path: [0], offset: 1)
    let to = try DocumentModel.position(in: session.document, path: [1], offset: 3)
    applyDocumentSelection(DocumentSelection(anchor: to, head: from))
    let beforeQuote = session.document
    toggleBlockquote()
    try check(session.document.children[0].type == "blockquote", "cross-block quote")
    try check(
      documentSelection!.anchor > documentSelection!.head, "backward range direction retained")
    try check(textViews[0].superview is NativeQuoteStack, "native quote border container")
    session.undo.undo()
    try check(
      session.document == beforeQuote && documentSelection?.head == from
        && documentSelection?.anchor == to, "quote undo selection")
    session.undo.redo()
    focus([0, 1], 2)
    toggleBlockquote()
    try check(
      session.document.children[1] == .paragraph("Beta"), "part of quote lifts independently")

    load([
      .object([
        "type": .string("heading"), "attrs": .object(["level": .number(3)]),
        "content": .array([.text("计划安排")]),
      ]), .paragraph("尾段"),
    ])
    focus([0], 2)
    toggleTaskList()
    let task = session.document.node(at: [0, 0])
    try check(
      task["attrs"]["headingLevel"].int == 3 && !task["attrs"]["id"].string.isEmpty,
      "heading becomes stable task heading")
    let control = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    control.identifier = NSUserInterfaceItemIdentifier("0.0")
    control.state = .on
    toggleTask(control)
    try check(session.document.node(at: [0, 0])["attrs"]["checked"].bool, "new task checkbox")
    toggleTaskList()
    try check(
      session.document.children[0].type == "heading"
        && session.document.children[0]["attrs"]["level"].int == 3,
      "task heading returns to heading")
    session.undo.undo()
    try check(
      session.document.node(at: [0, 0])["attrs"]["id"] == task["attrs"]["id"], "task identity undo")

    load([.paragraph("let x = 1"), .paragraph("print(x)"), .paragraph("继续")])
    let end = try DocumentModel.position(in: session.document, path: [1], offset: 8)
    applyDocumentSelection(DocumentSelection(anchor: 1, head: end))
    let codeBefore = session.document
    toggleCodeBlock()
    try check(
      session.document.children[0].type == "codeBlock"
        && session.document.children[0].children[0]["text"].string == "let x = 1\nprint(x)",
      "multi-block unified code")
    try check(
      documentSelection != nil && focused?.enclosingScrollView is NativeCodeScrollView,
      "code selection and native scroll surface")
    session.undo.undo()
    try check(
      session.document == codeBefore && documentSelection != nil,
      "code undo restores blocks and range")
    session.undo.redo()
    focus([0], 12)
    toggleCodeBlock()
    try check(
      session.document.children.map(\.type) == ["paragraph", "paragraph", "paragraph"],
      "code splits into lines")
    try check(
      focused?.nodePath == [1] && focused?.selectedRange().location == 2,
      "code conversion line/column caret")

    load([
      .paragraph("列表、引用与代码"), .paragraph("第一项"), .paragraph("第二项"), .paragraph("原生引用"),
      .paragraph(String(repeating: "let longLine = 123; ", count: 10)),
    ])
    focus([0])
    setHeadingLevel(2)
    let listFrom = try DocumentModel.position(in: session.document, path: [1], offset: 0)
    let listTo = try DocumentModel.position(in: session.document, path: [2], offset: 3)
    applyDocumentSelection(DocumentSelection(anchor: listFrom, head: listTo))
    toggleTaskList()
    focus([2])
    toggleBlockquote()
    focus([3])
    toggleCodeBlock()
    window.contentView!.layoutSubtreeIfNeeded()
    let codeView = focused!
    let codeScroll = codeView.enclosingScrollView as! NativeCodeScrollView
    codeScroll.updateTextSize()
    try check(
      codeView.frame.width > codeScroll.contentView.bounds.width
        && codeScroll.hasHorizontalScroller, "long code uses horizontal scrolling")
    codeView.setSelectedRange(NSRange(location: (codeView.string as NSString).length, length: 0))
    let heightBeforeNewline = codeView.intrinsicContentSize.height
    codeView.insertNewline(nil)
    try check(
      codeView.intrinsicContentSize.height > heightBeforeNewline,
      "empty last code line has visible caret space")
    codeView.insertText("print(\"完成\")", replacementRange: codeView.selectedRange())
    try check(
      session.document.children[3].children.allSatisfy { $0.type == "text" },
      "code input retains literal newlines")
    try store.save(session.document)
    try check(
      try BundleStore(url: store.url).originalDocument == session.document,
      "block structure save/reopen")
    focus([1, 0, 0])
    window.contentView!.layoutSubtreeIfNeeded()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-blocks.png")
    let readonlyURL = root.appendingPathComponent("readonly.kangaroo")
    let readonlyStore = try BundleStore.create(at: readonlyURL)
    try Data("external".utf8).write(to: readonlyURL.appendingPathComponent("text.md"))
    let readonly = Session(try BundleStore(url: readonlyStore.url))
    sessions = [readonly]
    activeIndex = 0
    render()
    focus([0])
    let unchanged = readonly.document
    toggleBulletList()
    toggleCodeBlock()
    try check(
      readonly.document == unchanged && formatButtons["bulletList"]?.isEnabled == false,
      "read-only guard and toolbar")
    print(
      "PASS native block editor: list creation/switch/lift, task headings and IDs, Enter/Tab, quote selection, unified code/line caret, horizontal code scrolling, real toolbar buttons, undo and save/reopen"
    )
  }
}
