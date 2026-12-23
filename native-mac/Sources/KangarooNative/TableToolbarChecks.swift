import AppKit
import KangarooCore

extension NativeApp {
  func tableToolbarChecks() throws {
    guard let session = current else { throw BundleFailure("Missing table toolbar session") }
    let original = session.document
    defer {
      formatPopover?.close()
      tablePanel = nil
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try condition() else { throw BundleFailure("Table toolbar: " + label) }
    }
    func load(_ document: JSONValue, path: [Int], range: NSRange = NSRange(location: 0, length: 0))
    {
      formatPopover?.close()
      session.document = document
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: path, range: range))
      window.contentView!.layoutSubtreeIfNeeded()
    }
    func open() throws -> NativeTablePanel {
      let button = formatButtons["table"]!
      button.scrollToVisible(button.bounds)
      button.performClick(nil)
      guard let panel = tablePanel, formatPopover?.isShown == true else {
        throw BundleFailure("Missing native table popover (enabled \(button.isEnabled), visible \(button.visibleRect), window \(window.frame.size))")
      }
      panel.view.layoutSubtreeIfNeeded()
      try check(panel.isCurrent, "popover captures current session/document")
      return panel
    }
    let plain: JSONValue = .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([.paragraph("alpha beta"), .paragraph("after")]),
    ])
    load(plain, path: [0], range: NSRange(location: 0, length: 5))
    let beforeSelection = selection()!
    let previousLanguage = NativeLanguage.current
    defer { NativeLanguage.current = previousLanguage }
    NativeLanguage.current = "en"
    var panel = try open()
    try check(panel.heading.stringValue == "3 columns × 3 rows" &&
      panel.buttons["custom"]?.title == "Custom size", "English dimensions and actions")
    panel.buttons["custom"]?.performClick(nil)
    try check(panel.rowInput.accessibilityLabel() == "Rows incl. header", "localized picker fields")
    try mediaScreenshot(panel.view, path: "/private/tmp/kangaroo-native-table-picker-en.png")
    panel.dismiss(restore: true)
    NativeLanguage.current = previousLanguage
    panel = try open()
    try check(panel.mode == "insert" && panel.sizeButtons.count == 64, "8 by 8 insertion picker")
    panel.pick(2, 4)
    panel.movePicker(124)
    try check(
      panel.pickedRows == 2 && panel.pickedColumns == 5
        && panel.sizeButtons.filter(\.currentCell).count == 1
        && (panel.sizeButtons[12].accessibilityValue() as? NSNumber)?.intValue == 1,
      "pointer and keyboard share picker focus")
    panel.buttons["custom"]!.performClick(nil)
    panel.rowInput.stringValue = "1.5"
    panel.columnInput.stringValue = "3"
    panel.buttons["insert"]!.performClick(nil)
    try check(
      !panel.error.isHidden && session.document == plain && !session.undo.canUndo,
      "invalid custom dimensions preserve selection/document")
    panel.rowInput.stringValue = "2"
    panel.columnInput.stringValue = "3"
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.rowInput))
    panel.view.layoutSubtreeIfNeeded()
    try check(panel.error.isHidden && panel.pickedRows == 2 && panel.pickedColumns == 3,
      "typing updates grid and clears stale validation")
    panel.sizeButtons[63].onHover?()
    try check(panel.pickedRows == 8 && panel.pickedColumns == 8, "temporary grid preview")
    panel.sizeButtons[63].onExit?()
    try check(panel.pickedRows == 2 && panel.pickedColumns == 3, "leaving grid restores typed dimensions")
    panel.movePicker(124)
    try check(panel.columnInput.integerValue == 4, "arrow updates custom input")
    panel.movePicker(123)
    panel.view.window?.makeFirstResponder(panel.rowInput)
    let centers = panel.sizeButtons.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: panel.view) }
    for i in centers.indices {
      if i % 8 > 0 { try check(abs(centers[i].x - centers[i - 1].x - 26) < 0.5, "uniform picker columns") }
      if i >= 8 { try check(abs(abs(centers[i].y - centers[i - 8].y) - 26) < 0.5, "uniform picker rows") }
    }
    try mediaScreenshot(panel.view, path: "/private/tmp/kangaroo-native-table-picker.png")
    panel.buttons["insert"]!.performClick(nil)
    try check(
      tablePanel == nil && formatPopover?.isShown == false, "successful insertion closes picker")
    try check(
      DocumentModel.plainText(session.document.children).contains("alpha")
        && DocumentModel.plainText(session.document.children).contains(" beta"),
      "insertion preserves previously selected text")
    let insertedPath = focused!.nodePath
    let tablePath = Array(insertedPath.dropLast(3))
    let table = session.document.node(at: tablePath)
    try check(
      try TableGrid(table).rows == 2 && TableGrid(table).columns == 3,
      "custom dimensions and first-cell focus")
    try check(
      table.node(at: [0, 0])["attrs"]["colwidth"] == .null
        && table["attrs"]["layoutMode"].string == "auto", "insertion uses original auto defaults")
    session.undo.undo()
    try check(
      session.document == plain && focused?.selectedRange() == beforeSelection.range,
      "one undo restores text selection")
    session.undo.redo()
    try check(focused?.nodePath == insertedPath, "redo restores inserted table caret")
    panel = try open()
    try check(
      panel.mode == "edit" && panel.buttons["layout"] != nil,
      "same toolbar trigger opens editing actions")
    panel.buttons["layout"]!.performClick(nil)
    try check(
      panel.mode == "layout" && panel.widthInput.integerValue > 0,
      "layout page shows rendered column width")
    panel.widthInput.stringValue = "59"
    panel.buttons["columnWidth"]!.performClick(nil)
    try check(!panel.error.isHidden && tablePanel === panel, "invalid width stays in panel")
    panel.widthInput.stringValue = "237"
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.widthInput))
    try check(panel.error.isHidden, "correcting width clears validation")
    panel.view.layoutSubtreeIfNeeded()
    try mediaScreenshot(panel.view, path: "/private/tmp/kangaroo-native-table-layout-panel.png")
    panel.buttons["columnWidth"]!.performClick(nil)
    try check(
      try TableLayout.storedWidths(session.document.node(at: tablePath))[0] == 237,
      "width form commits first column")
    try check(
      session.document.node(at: tablePath)["attrs"]["layoutMode"].string == "fixed",
      "width form switches to fixed mode")
    var rectangular = try TableLayout.applying(
      [120, 240, 96], to: TableEditing.create(rows: 3, columns: 3))
    rectangular["attrs"]["future"] = .string("preserve")
    var cell = rectangular.node(at: [0, 0])
    cell["attrs"]["textAlign"] = .string("right")
    rectangular.replace(at: [0, 0], with: cell)
    load(
      .object(["type": .string("doc"), "content": .array([rectangular, .paragraph("after")])]),
      path: [0, 0, 0, 0])
    let grid = try TableGrid(rectangular)
    selectTableCells(
      path: [0], model: grid, anchor: grid.cell(row: 1, column: 1)!,
      head: grid.cell(row: 0, column: 0)!)
    let saved = session.document
    panel = try open()
    try check(panel.buttons["alignRight"]?.state == .on, "toolbar reflects imported text alignment")
    panel.buttons["layout"]!.performClick(nil)
    panel.buttons["equal"]!.performClick(nil)
    try check(
      try TableLayout.storedWidths(session.document.children[0]) == [152, 152, 152],
      "equal widths preserve total")
    try check(
      selectedTableCells?.anchor?.row == 1 && selectedTableCells?.head?.row == 0,
      "layout preserves directed rectangle")
    session.undo.undo()
    try check(
      session.document == saved && selectedTableCells?.anchor?.row == 1,
      "layout undo restores rectangle and opaque metadata")
    panel = try open()
    panel.buttons["alignCenter"]!.performClick(nil)
    for row in 0..<3 {
      for column in 0..<3 {
        let alignment = session.document.node(at: [0, row, column])["attrs"]["align"].string
        try check(
          column < 2 ? alignment == "center" : alignment.isEmpty,
          "alignment covers selected columns in every row")
      }
    }
    try check(
      session.document.node(at: [0, 0, 0])["attrs"]["textAlign"].string == "center",
      "legacy alignment cannot override explicit command")
    session.undo.undo()
    panel = try open()
    panel.buttons["layout"]!.performClick(nil)
    panel.buttons["reset"]!.performClick(nil)
    let reset = session.document.children[0]
    try check(
      reset["attrs"]["future"].string == "preserve"
        && reset["attrs"]["layoutMode"].string == "auto", "reset preserves table metadata")
    try check(
      try TableGrid(reset).cells.allSatisfy { $0.node["attrs"]["colwidth"] == .null },
      "reset clears all stored widths")
    session.undo.undo()
    panel = try open()
    panel.buttons["layout"]!.performClick(nil)
    panel.buttons["fit"]!.performClick(nil)
    try check(
      session.document.children[0]["attrs"]["layoutMode"].string == "auto",
      "fit enables responsive layout")
    session.undo.undo()
    panel = try open()
    panel.buttons["layout"]!.performClick(nil)
    let stale = panel
    session.document["externalChange"] = .bool(true)
    let changed = session.document
    stale.widthInput.stringValue = "800"
    stale.buttons["columnWidth"]!.performClick(nil)
    try check(
      session.document == changed && tablePanel == nil,
      "stale input cannot mutate a changed document")
    load(plain, path: [0], range: NSRange(location: 1, length: 3))
    panel = try open()
    panel.dismiss(restore: true)
    try check(
      focused?.selectedRange() == NSRange(location: 1, length: 3),
      "cancel restores editor selection")
    let dismissed = panel
    panel = try open()
    dismissed.insert(rows: 8, columns: 8)
    try check(
      tablePanel === panel && panel.isCurrent && session.document == plain,
      "dismissed panel callback cannot close a newer panel or insert a table")
    for (name, object) in [
      (NSWindow.willStartLiveResizeNotification, window as AnyObject),
      (NSWindow.didResizeNotification, window as AnyObject),
      (NSApplication.didResignActiveNotification, NSApp as AnyObject),
      (NSView.boundsDidChangeNotification, editorScroll.contentView as AnyObject),
    ] {
      NotificationCenter.default.post(name: name, object: object)
      try check(
        tablePanel == nil && formatPopover?.isShown == false && session.document == plain,
        "resize, deactivation and editor scroll dismiss without a document change")
      panel = try open()
    }
    panel.dismiss()
    panel = try open()
    panel.sizeButtons[0].performClick(nil)
    try check(
      try TableGrid(tableContext()!.grid.table).rows == 1, "grid button inserts selected size")
    panel = try open()
    try check(
      panel.buttons["deleteRow"]?.isEnabled == false
        && panel.buttons["deleteColumn"]?.isEnabled == false,
      "last row/column cannot be deleted separately")
    try mediaScreenshot(panel.view, path: "/private/tmp/kangaroo-native-table-actions.png")
    panel.dismiss()
    load(
      .object([
        "type": .string("doc"),
        "content": .array([
          .object(["type": .string("codeBlock"), "content": .array([.text("code")])])
        ]),
      ]), path: [0])
    try check(
      !formatButtons["table"]!.isEnabled && !insertNativeTable(rows: 2, columns: 2),
      "code blocks disable insertion")
    print(
      "PASS native table toolbar: picker, keyboard/custom sizes, preserved text, layout fields/validation, column alignment, directed selection/undo, stale callbacks, cancellation, limits and native popovers."
    )
  }
}
