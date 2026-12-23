import AppKit
import KangarooCore

extension NativeApp {
  func tableClipboardChecks() throws {
    let originalSessions = sessions
    let originalIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "table-clipboard-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      pasteboard.releaseGlobally()
      sessions = originalSessions
      activeIndex = originalIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Table clipboard: " + label) }
    }
    let source = Session(try BundleStore.create(at: root.appendingPathComponent("source.kangaroo")))
    let target = Session(try BundleStore.create(at: root.appendingPathComponent("target.kangaroo")))
    sessions = [source, target]
    activeIndex = 0
    var table = try TableClipboard.fromTSV("A\tB\tC\nD\tE\tF\nG\tH\tI")
    table["attrs"]["unknown"] = .string("metadata")
    source.document = .object(["type": .string("doc"), "content": .array([table])])
    render()
    func select(_ rows: ClosedRange<Int>, _ columns: ClosedRange<Int>) {
      restoreSelection(
        EditorSelection(
          path: [0], range: NSRange(location: 0, length: 0),
          tableCells: TableCellSelection(path: [0], rows: rows, columns: columns)))
    }
    select(0...1, 0...1)
    try check(window.firstResponder === tableViews[[0]], "grid owns keyboard focus")
    try check(copyDocumentSelection(to: pasteboard), "selection copy route")
    try check(pasteboard.string(forType: .string) == "A\tB\nD\tE", "rectangular TSV")
    mark("bold")
    try check(
      source.document.node(at: [0, 1, 1, 0, 0])["marks"].array.first?.type == "bold",
      "format all selected cells")
    try check(
      source.document.node(at: [0, 2, 2, 0, 0])["marks"].array.isEmpty, "format outside unchanged")
    mark("bold")
    try check(
      source.document == .object(["type": .string("doc"), "content": .array([table])]),
      "toggle mark removes consistently")
    let before = source.document
    try check(copyDocumentSelection(to: pasteboard, cut: true), "cut route")
    try check(
      DocumentModel.plainText(source.document.node(at: [0, 1, 1]).children).isEmpty,
      "cut clears selected cell content")
    try check(
      source.document.node(at: [0, 2, 2]) == table.node(at: [2, 2]), "cut outside unchanged")
    source.undo.undo()
    try check(
      source.document == before && selectedTableCells?.rows == 0...1, "cut undo restores rectangle")
    pasteboard.clearContents()
    pasteboard.setString("X\tY", forType: .string)
    try check(pasteDocument(from: pasteboard), "TSV selection paste")
    try check(
      try TableClipboard.plainText(source.document.children[0]) == "X\tY\tC\nX\tY\tF\nG\tH\tI",
      "repeat rows across selection")
    source.undo.undo()
    try check(source.document == before, "paste one undo")
    clearTableSelection()
    restoreSelection(EditorSelection(path: [0, 2, 2, 0], range: NSRange(location: 0, length: 0)))
    pasteboard.clearContents()
    pasteboard.setString("1\t2\n3\t4", forType: .string)
    try check(pasteDocument(from: pasteboard), "paste at text caret")
    try check(
      try TableGrid(source.document.children[0]).columns == 4
        && TableGrid(source.document.children[0]).rows == 4, "caret paste grows table")
    source.undo.undo()
    select(0...1, 0...1)
    let compositionBefore = source.document
    let composing = beginTableTyping()!
    composing.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.cancelOperation(nil)
    try check(
      source.document == compositionBefore && selectedTableCells?.rows == 0...1,
      "cancel typing restores cells")
    let committing = beginTableTyping()!
    committing.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(
      DocumentModel.plainText(source.document.node(at: [0, 0, 0]).children) == "你",
      "composition replaces rectangle in first cell")
    try check(
      DocumentModel.plainText(source.document.node(at: [0, 1, 1]).children).isEmpty,
      "typing clears remaining selected cells")
    source.undo.undo()
    try check(
      source.document == compositionBefore && selectedTableCells?.rows == 0...1,
      "composition and cell replacement one undo")
    let rich = NSAttributedString(
      string: "Rich", attributes: [.font: NSFont.boldSystemFont(ofSize: 16)])
    pasteboard.clearContents()
    pasteboard.setData(
      rich.rtf(from: NSRange(location: 0, length: 4), documentAttributes: [:])!, forType: .rtf)
    try check(pasteDocument(from: pasteboard), "RTF cell selection paste")
    try check(
      source.document.node(at: [0, 1, 1, 0, 0])["marks"].array.contains(where: { $0.type == "bold" }
      ), "RTF keeps formatting in all cells")
    source.undo.undo()
    // Clipboard includes unsaved bytes inside a cell; repeated pasted cells get unique node IDs.
    let bytes = Data([0, 1, 255])
    source.stagedAssets = ["attachments/cell.bin": bytes]
    var mediaCell = table.node(at: [0, 0])
    mediaCell["content"] = .array([
      .object([
        "type": .string("kangarooAttachment"),
        "attrs": .object([
          "href": .string("attachments/cell.bin"), "label": .string("Cell file"),
          "id": .string("old-media"),
        ]),
      ])
    ])
    table.replace(at: [0, 0], with: mediaCell)
    source.document.replace(at: [0], with: table)
    render()
    select(0...0, 0...0)
    try check(copyDocumentSelection(to: pasteboard), "media-only cell copy")
    activeIndex = 1
    target.document = .object([
      "type": .string("doc"), "content": .array([TableEditing.create(rows: 2, columns: 2)]),
    ])
    render()
    select(0...1, 0...1)
    let targetBefore = target.document
    try check(pasteDocument(from: pasteboard), "cross-document media tile")
    let nodes = try TableGrid(target.document.children[0]).cells.map { $0.node.children[0] }
    try check(
      nodes.count == 4 && Set(nodes.map { $0["attrs"]["id"].string }).count == 4,
      "unique identities after repetition")
    try check(
      target.stagedAssets.count == 1 && target.stagedAssets.values.first == bytes,
      "clipboard bytes staged once")
    try check(selectedTableView === tableViews[[0]], "media-only table selection restores")
    target.undo.undo()
    try check(
      target.document == targetBefore && target.stagedAssets.isEmpty,
      "composite undo restores files and table")
    target.undo.redo()
    try target.store.save(target.document, assets: target.stagedAssets)
    let reopened = try BundleStore(url: target.store.url)
    try check(reopened.originalDocument == target.document, "saved rich cells reopen exactly")
    try Data("external".utf8).write(to: target.store.url.appendingPathComponent("text.md"))
    let readonly = Session(try BundleStore(url: target.store.url))
    sessions.append(readonly)
    activeIndex = 2
    render()
    select(0...1, 0...1)
    let readonlyBefore = readonly.document
    try check(readonly.store.warning != nil, "readonly fixture")
    let cutItem = NSMenuItem(
      title: "cut", action: #selector(NativeTableGridView.cut(_:)), keyEquivalent: "")
    try check(selectedTableView?.validateMenuItem(cutItem) == false, "readonly cut menu disabled")
    try check(copyDocumentSelection(to: pasteboard, cut: true), "readonly copy still available")
    clearSelectedCells()
    mark("bold")
    try check(
      !pasteTableSelection(from: pasteboard) && beginTableTyping() == nil,
      "readonly mutation routes rejected")
    try check(
      readonly.document == readonlyBefore && readonly.stagedAssets.isEmpty,
      "readonly contents and assets untouched")
    print(
      "PASS native table clipboard: rectangle copy/cut, TSV, repeated paste, growth, batch marks, media-only cells, unsaved cross-document assets and composite undo/save"
    )
  }
}
