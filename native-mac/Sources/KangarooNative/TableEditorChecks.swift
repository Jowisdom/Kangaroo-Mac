import AppKit
import KangarooCore

extension NativeApp {
  func tableEditorChecks() throws {
    guard let session = current else { throw BundleFailure("Missing table session") }
    let original = session.document
    defer {
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Table editor check failed: " + label) }
    }
    func focus(_ path: [Int]) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: 0, length: 0)))
    }
    var table = TableEditing.create()
    table["attrs"]["layoutMode"] = .string("fixed")
    for r in 0..<3 {
      for c in 0..<3 {
        var cell = table.node(at: [r, c])
        cell["content"] = .array([.paragraph("单元格 \(r),\(c)")])
        table.replace(at: [r, c], with: cell)
      }
    }
    session.document = .object(["type": .string("doc"), "content": .array([table])])
    session.undo.removeAllActions()
    render()
    focus([0, 0, 0, 0])
    focused!.insertTab(nil)
    try check(focused?.nodePath == [0, 0, 1, 0], "Tab next cell")
    focused!.insertBacktab(nil)
    try check(focused?.nodePath == [0, 0, 0, 0], "Shift Tab previous cell")
    focus([0, 2, 2, 0])
    performTableCommand("headerColumn")
    try check(session.document.node(at: [0, 2, 0]).type == "tableHeader"
      && session.document.node(at: [0, 2, 2]).type == "tableCell" && focused?.nodePath == [0, 2, 2, 0],
      "header column always targets first column and keeps caret")
    performTableCommand("headerRow")
    try check(session.document.node(at: [0, 0, 0]).type == "tableHeader"
      && session.document.node(at: [0, 0, 1]).type == "tableCell", "column header keeps corner")
    session.undo.undo()
    session.undo.undo()
    try check(session.document.children.first == table, "header change undo")
    focus([0, 0, 0, 0])
    performTableCommand("mergeRight")
    try check(session.document.node(at: [0, 0, 0])["attrs"]["colspan"].int == 2, "merge command")
    window.contentView!.layoutSubtreeIfNeeded()
    guard let grid = focused?.enclosingScrollView?.documentView as? NativeTableGridView else {
      throw BundleFailure("Native grid not found")
    }
    grid.layoutSubtreeIfNeeded()
    let merged = grid.cell(atColumnIndex: 0, rowIndex: 0).contentView!
    try check(abs(merged.frame.width - 320) < 2, "merged cell renders full width")
    try check(grid.numberOfColumns == 3 && grid.numberOfRows == 3, "visual dimensions")
    performTableCommand("split")
    try check(session.document.node(at: [0, 0]).children.count == 3, "split restores cells")
    session.undo.undo()
    try check(session.document.node(at: [0, 0]).children.count == 2, "split undo")
    session.undo.redo()
    performTableCommand("rowAfter")
    try check(session.document.children[0].children.count == 4, "insert row and focus")
    try check(focused?.nodePath == [0, 0, 0, 0], "row insertion retains original cell caret")
    focus([0, 1, 0, 0])
    performTableCommand("deleteRow")
    try check(session.document.children[0].children.count == 3, "delete inserted row")
    performTableCommand("columnAfter")
    try check(try TableGrid(session.document.children[0]).columns == 4, "insert column")
    focus([0, 1, 1, 0])
    performTableCommand("deleteColumn")
    try check(try TableGrid(session.document.children[0]).columns == 3, "delete inserted column")
    focus([0, 2, 2, 0])
    focused!.insertTab(nil)
    try check(
      session.document.children[0].children.count == 4 && focused?.nodePath == [0, 3, 0, 0],
      "Tab at table end adds row")
    session.undo.undo()
    try check(
      session.document.children[0].children.count == 3 && focused?.nodePath == [0, 2, 2, 0],
      "table undo restores caret")
    focus([0, 0, 0, 0])
    window.contentView!.layoutSubtreeIfNeeded()
    guard let resizeGrid = focused?.enclosingScrollView?.documentView as? NativeTableGridView else {
      throw BundleFailure("Resize grid not found")
    }
    let before = session.document
    let start = resizeGrid.convert(NSPoint(x: 160, y: 20), to: nil)
    let end = NSPoint(x: start.x + 70, y: start.y)
    func event(_ kind: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
      NSEvent.mouseEvent(
        with: kind, location: location, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    let hit = resizeGrid.hitTest(
      resizeGrid.convert(NSPoint(x: 160, y: 20), to: resizeGrid.superview))
    try check(hit === resizeGrid, "column boundary receives pointer events")
    resizeGrid.mouseDown(with: event(.leftMouseDown, start))
    resizeGrid.mouseDragged(with: event(.leftMouseDragged, end))
    resizeGrid.mouseUp(with: event(.leftMouseUp, end))
    try check(
      try TableGrid(session.document.children[0]).columnWidths[0] == 230,
      "native drag commits column width")
    session.undo.undo()
    try check(session.document == before, "resize undo")
    focus([0, 0, 0, 0])
    window.contentView!.layoutSubtreeIfNeeded()
    let selectionGrid = focused!.enclosingScrollView!.documentView as! NativeTableGridView
    let topCell = selectionGrid.regions.first { $0.cell.row == 0 && $0.cell.column == 0 }!.view
    let bottomCell = selectionGrid.regions.first { $0.cell.row == 1 && $0.cell.column == 1 }!.view
    let selectionStart = topCell.convert(NSPoint(x: 4, y: topCell.bounds.midY), to: nil)
    let selectionEnd = bottomCell.convert(NSPoint(x: 4, y: bottomCell.bounds.midY), to: nil)
    selectionGrid.mouseDown(with: event(.leftMouseDown, selectionStart))
    selectionGrid.mouseDragged(with: event(.leftMouseDragged, selectionEnd))
    selectionGrid.mouseUp(with: event(.leftMouseUp, selectionEnd))
    try check(
      selectedTableCells?.rows == 0...1 && selectedTableCells?.columns == 0...1,
      "drag selects cell rectangle")
    performTableCommand("mergeSelection")
    try check(
      session.document.node(at: [0, 0, 0])["attrs"]["rowspan"].int == 2, "rectangle merge rowspan")
    try check(
      session.document.node(at: [0, 0, 0])["attrs"]["colspan"].int == 2, "rectangle merge colspan")
    window.contentView!.layoutSubtreeIfNeeded()
    let preview = window.contentView!
    let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds)!
    preview.cacheDisplay(in: preview.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-table.png"))
    session.undo.undo()
    try check(
      session.document == before && selectedTableCells?.rows == 0...1,
      "undo restores cell rectangle and document")
    performTableCommand("delete")
    try check(
      session.document.children[0].type == "paragraph", "table deletion leaves editable paragraph")
    session.undo.undo()
    try check(session.document == before, "table deletion undo")
    print(
      "PASS native tables: merged layout, menu edits, cell Tab navigation, appended row, pointer resize, cell rectangle selection, undo/caret"
    )
  }
}
