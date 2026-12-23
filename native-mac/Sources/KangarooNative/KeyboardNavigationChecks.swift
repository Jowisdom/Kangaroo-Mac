import AppKit
import KangarooCore

extension NativeApp {
  func keyboardNavigationChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-navigation-" + UUID().uuidString)
    let session = Session(try BundleStore.create(at: root.appendingPathComponent("键盘导航.kangaroo")))
    sessions = [session]
    activeIndex = 0
    defer {
      session.undo.removeAllActions()
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Keyboard navigation: " + label) }
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object([
        "type": .string("doc"), "future": .bool(true), "content": .array(nodes),
      ])
      session.undo.removeAllActions()
      render()
      window.contentView?.layoutSubtreeIfNeeded()
    }
    func caret(_ path: [Int], _ offset: Int) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: offset, length: 0)))
    }
    func position(_ path: [Int], _ offset: Int) throws -> Int {
      try DocumentModel.position(in: session.document, path: path, offset: offset)
    }
    let long = "01234567890123456789"
    load([.paragraph(long), .paragraph("短"), .paragraph(long)])
    caret([0], 12)
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [1] && focused?.selectedRange().location == 1, "down to short paragraph")
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [2] && focused?.selectedRange().location == 12,
      "preferred horizontal column across short paragraph")
    focused!.moveUp(nil)
    focused!.moveUp(nil)
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == 12,
      "up restores preferred column")
    focused!.moveDownAndModifySelection(nil)
    focused!.moveDownAndModifySelection(nil)
    try check(
      documentSelection == DocumentSelection(anchor: position([0], 12), head: position([2], 12)),
      "Shift-Down spans paragraphs")
    focused!.moveUpAndModifySelection(nil)
    focused!.moveUpAndModifySelection(nil)
    try check(
      documentSelection == nil && focused?.nodePath == [0]
        && focused?.selectedRange().location == 12, "reverse movement shrinks to original anchor")
    caret([2], 12)
    focused!.moveUpAndModifySelection(nil)
    focused!.moveUpAndModifySelection(nil)
    let reverse = DocumentSelection(anchor: try position([2], 12), head: try position([0], 12))
    try check(documentSelection == reverse, "backward selection retains head")
    let before = session.document
    focused!.insertText("替换 😀", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(session.document != before, "vertical range accepts typing")
    session.undo.undo()
    try check(
      session.document == before && documentSelection == reverse, "undo restores backward range")
    caret([0], 12)
    focused!.moveLeftAndModifySelection(nil)
    try check(
      activeDocumentRange()
        == DocumentSelection(anchor: position([0], 12), head: position([0], 11)),
      "native backward local selection has directed anchor")
    focused!.moveDownAndModifySelection(nil)
    try check(
      documentSelection == nil && focused?.selectedRange().location == 12,
      "reversing vertical extension stops at native selection anchor")
    focused!.moveDownAndModifySelection(nil)
    try check(
      documentSelection?.anchor == position([0], 12),
      "next vertical extension continues beyond the collapsed anchor")
    caret([2], 12)
    focused!.moveLeft(nil)
    focused!.moveUp(nil)
    focused!.moveUp(nil)
    try check(
      focused?.selectedRange().location == 11, "horizontal movement resets preferred column")
    load([.paragraph(long), .paragraph(long), .paragraph(long), .paragraph(long)])
    applyDocumentSelection(
      DocumentSelection(anchor: try position([1], 5), head: try position([2], 12)))
    focused!.moveUp(nil)
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == 12
        && documentSelection == nil, "plain Up collapses from range start with head column")
    applyDocumentSelection(
      DocumentSelection(anchor: try position([2], 12), head: try position([1], 5)))
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [3] && focused?.selectedRange().location == 5
        && documentSelection == nil, "plain Down collapses backward range from its end")

    let code: JSONValue = .object([
      "type": .string("codeBlock"), "attrs": .object(["language": .string("swift")]),
      "content": .array([.text("abcdefghijk\nx\nabcdefghijk\n")]),
    ])
    load([.paragraph("前"), code, .paragraph("后")])
    caret([1], 8)
    focused!.moveDown(nil)
    try check(focused?.selectedRange().location == 13, "code short line")
    focused!.moveDown(nil)
    try check(focused?.selectedRange().location == 22, "code preferred column")
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [1] && focused?.selectedRange().location == 26,
      "code trailing empty line")
    focused!.moveDown(nil)
    try check(focused?.nodePath == [2], "leave final code line")
    var wideCode = code
    let wideLine = String(repeating: "a", count: 180)
    let scrolledColumn = 144
    wideCode["content"] = .array([
      .text(wideLine + "\nx\n" + wideLine)
    ])
    load([wideCode])
    caret([0], scrolledColumn)
    try check(
      focused!.enclosingScrollView!.contentView.bounds.minX > 0,
      "long code actually scrolled horizontally")
    focused!.moveDown(nil)
    focused!.moveDown(nil)
    try check(
      focused?.selectedRange().location == wideLine.utf16.count + 3 + scrolledColumn,
      "horizontal scrolling does not lose preferred code column")
    load([.paragraph(String(repeating: "中文 😀 wrapping text ", count: 22)), .paragraph("next")])
    caret([0], 0)
    let wrapped = focused!.visualLines()
    try check(wrapped.count > 3, "actual wrapped layout")
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == wrapped[1].range.location,
      "down follows visual wrapping")
    focused!.moveUp(nil)
    try check(focused?.selectedRange().location == 0, "up follows visual wrapping")
    caret([0], 4)  // inside a surrogate pair must not create a split caret after movement.
    focused!.moveDown(nil)
    let offset = focused!.selectedRange().location
    try check(
      (focused!.string as NSString).rangeOfComposedCharacterSequence(at: offset).location == offset,
      "Unicode movement stays at grapheme boundary")
    let media: JSONValue = .object([
      "type": .string("kangarooAttachment"),
      "attrs": .object(["href": .string("attachments/missing.pdf"), "label": .string("附件")]),
    ])
    load([.paragraph(long), media, .paragraph(long)])
    caret([0], 8)
    focused!.moveDown(nil)
    try check(selectedMediaPath == [1], "Down selects intervening attachment")
    caret([0], 8)
    focused!.moveDownAndModifySelection(nil)
    try check(documentSelection?.head == mediaRange([1])?.to, "Shift-Down includes attachment")
    focused!.moveDownAndModifySelection(nil)
    try check(
      documentSelection == DocumentSelection(anchor: position([0], 8), head: position([2], 8)),
      "next Shift-Down enters text after attachment at preferred column")
    focused!.moveUpAndModifySelection(nil)
    focused!.moveUpAndModifySelection(nil)
    try check(
      documentSelection == nil && focused?.nodePath == [0]
        && focused?.selectedRange().location == 8,
      "reverse Shift-Up across attachment returns to anchor")

    var table = TableEditing.create(rows: 3, columns: 3)
    for row in 0..<3 {
      for col in 0..<3 { table.replace(at: [row, col, 0], with: .paragraph("\(row)\(col) value")) }
    }
    load([.paragraph("before table"), table, .paragraph("after table")])
    caret([1, 0, 1, 0], 4)
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [1, 1, 1, 0] && focused?.selectedRange().location == 0,
      "table down stays in same column")
    focused!.moveUp(nil)
    try check(focused?.nodePath == [1, 0, 1, 0], "table up stays in same column")
    focused!.moveUp(nil)
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == 12,
      "top row exits before table")
    caret([1, 2, 1, 0], 3)
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [2] && focused?.selectedRange().location == 0,
      "bottom row exits after table")
    restoreSelection(
      EditorSelection(
        path: [1, 0, 1, 0], range: NSRange(location: 0, length: 8), headAtStart: true))
    focused!.moveRightAndModifySelection(nil)
    try check(
      selectedTableCells == nil
        && activeDocumentRange()
          == DocumentSelection(anchor: position([1, 0, 1, 0], 8), head: position([1, 0, 1, 0], 1)),
      "reverse cell text selection shrinks without entering rectangle")
    restoreSelection(EditorSelection(path: [1, 0, 1, 0], range: NSRange(location: 0, length: 8)))
    focused!.moveLeftAndModifySelection(nil)
    try check(
      selectedTableCells == nil
        && activeDocumentRange()
          == DocumentSelection(anchor: position([1, 0, 1, 0], 0), head: position([1, 0, 1, 0], 7)),
      "forward cell text selection shrinks without entering rectangle")
    caret([1, 0, 1, 0], 0)
    focused!.moveDownAndModifySelection(nil)
    try check(
      selectedTableCells?.rows == 0...1 && selectedTableCells?.columns == 1...1,
      "Shift-Down selects column rectangle")
    func arrow(_ key: UInt16, shift: Bool = true) {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!
      selectedTableView!.keyDown(with: event)
    }
    arrow(124)
    try check(selectedTableCells?.columns == 1...2, "Shift-Right extends grid selection")
    arrow(123)
    try check(selectedTableCells?.columns == 1...1, "Shift-Left shrinks grid selection")
    arrow(126)
    try check(selectedTableCells?.rows == 0...0, "Shift-Up shrinks to anchor cell")
    arrow(125, shift: false)
    try check(
      focused?.nodePath == [1, 0, 1, 0] && selectedTableCells == nil,
      "plain arrow returns from rectangle to head text")
    caret([1, 0, 0, 0], 8)
    focused!.moveRightAndModifySelection(nil)
    try check(
      selectedTableCells?.columns == 0...1 && selectedTableCells?.rows == 0...0,
      "Shift-Right at text edge selects adjacent cell")
    let cells = selection()
    clearTableSelection()
    restoreSelection(cells)
    arrow(124)
    try check(
      selectedTableCells?.columns == 0...2, "restored cell selection keeps directional endpoints")
    table = try TableEditing.merge(table, rows: 0...1, columns: 0...0)
    load([.paragraph("before"), table, .paragraph("after")])
    caret([1, 0, 0, 0], 0)
    // Merging preserves both paragraphs, so only the last one crosses the cell.
    focused!.moveDown(nil)
    try check(focused?.nodePath == [1, 0, 0, 1], "paragraph navigation stays inside merged cell")
    focused!.moveDown(nil)
    try check(focused?.nodePath == [1, 2, 0, 0], "row span skipped when leaving merged cell")
    focused!.moveUpAndModifySelection(nil)
    try check(
      selectedTableCells?.rows == 0...2 && selectedTableCells?.columns == 0...0,
      "selection expands over merged span")
    try check(!session.undo.canUndo, "navigation does not enter undo history")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-navigation.png")

    var nestedTable = TableEditing.create(rows: 1, columns: 2)
    var nestedCell = nestedTable.node(at: [0, 0])
    nestedCell["content"] = .array([
      .paragraph("first"),
      .object(["type": .string("blockquote"), "content": .array([.paragraph("nested")])]),
    ])
    nestedTable.replace(at: [0, 0], with: nestedCell)
    var neighbor = nestedTable.node(at: [0, 1])
    var tallCode = code
    tallCode["content"] = .array([.text(String(repeating: "neighbor\n", count: 10))])
    neighbor["content"] = .array([tallCode])
    nestedTable.replace(at: [0, 1], with: neighbor)
    load([.paragraph("before"), nestedTable, .paragraph("after")])
    caret([1, 0, 0, 0], 2)
    focused!.moveDown(nil)
    try check(
      focused?.nodePath == [1, 0, 0, 1, 0],
      "nested cell paragraphs do not jump into neighboring visual lines")
    var mediaTable = TableEditing.create(rows: 2, columns: 1)
    var mediaCell = mediaTable.node(at: [1, 0])
    mediaCell["content"] = .array([media])
    mediaTable.replace(at: [1, 0], with: mediaCell)
    load([.paragraph("before"), mediaTable, media, .paragraph("after")])
    caret([1, 0, 0, 0], 0)
    focused!.moveDown(nil)
    try check(selectedMediaPath == [1, 1, 0, 0], "vertical entry into media-only cell")
    load([
      .paragraph("before"), TableEditing.create(rows: 1, columns: 1), media, .paragraph("after"),
    ])
    caret([1, 0, 0, 0], 0)
    focused!.moveDown(nil)
    try check(selectedMediaPath == [2], "leaving table does not skip following media")
    try session.store.save(session.document)
    try check(
      try BundleStore(url: session.store.url).originalDocument == session.document,
      "navigation does not alter saved JSON")
    try documentNavigationChecks()
    try navigationOracleCases()
    try verticalNavigationOracleCases()
    print(
      "PASS native keyboard navigation: visual lines, preferred column, Unicode, reverse range/undo, code trailing line, table column boundaries, merged cells, rectangle extension/shrinking and saved data isolation."
    )
  }

  func verticalNavigationOracleCases() throws {
    guard let session = current else { return }
    session.document = .object([
      "type": .string("doc"),
      "content": .array((0..<4).map { _ in .paragraph("01234567890123456789") }),
    ])
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    var records: [JSONValue] = []
    let ranges = [
      [1, 5, 1, 12], [1, 12, 1, 5], [1, 5, 2, 12], [2, 12, 1, 5], [1, 8, 1, 8], [0, 0, 0, 0],
      [3, 20, 3, 20], [0, 5, 3, 12],
    ]
    for range in ranges {
      for forward in [false, true] {
        for shift in [false, true] {
          let anchor = try DocumentModel.position(
            in: session.document, path: [range[0]], offset: range[1])
          let head = try DocumentModel.position(
            in: session.document, path: [range[2]], offset: range[3])
          if range[0] == range[2] {
            restoreSelection(
              EditorSelection(
                path: [range[0]],
                range: NSRange(location: min(range[1], range[3]), length: abs(range[3] - range[1])),
                headAtStart: head < anchor))
          } else {
            applyDocumentSelection(DocumentSelection(anchor: anchor, head: head))
          }
          _ = moveVertically(focused!, forward: forward, extending: shift)
          guard let result = activeDocumentRange() else {
            throw BundleFailure("Vertical result missing")
          }
          records.append(
            .object([
              "doc": session.document,
              "selection": .object([
                "type": .string("text"), "anchor": .number(Decimal(anchor)),
                "head": .number(Decimal(head)),
              ]), "key": .string(forward ? "DOWN" : "UP"), "shift": .bool(shift),
              "native": .object([
                "type": .string("text"), "anchor": .number(Decimal(result.anchor)),
                "head": .number(Decimal(result.head)),
              ]),
            ]))
        }
      }
    }
    let path =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_VERTICAL_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-vertical-cases.json"
    try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: path))
  }

  func navigationOracleCases() throws {
    guard let session = current else { return }
    let base = TableEditing.create(rows: 3, columns: 3)
    let tables = [
      base, try TableEditing.merge(base, rows: 0...1, columns: 0...0),
      try TableEditing.merge(base, rows: 1...1, columns: 1...2),
    ]
    var records: [JSONValue] = []
    func number(_ value: Int) -> JSONValue { .number(Decimal(value)) }
    func selectionJSON() throws -> JSONValue {
      if let selected = selectedTableCells, let context = selectedTableContext(),
        let anchor = selected.anchor, let head = selected.head,
        let first = context.grid.cell(row: anchor.row, column: anchor.column),
        let last = context.grid.cell(row: head.row, column: head.column)
      {
        return .object([
          "type": .string("cell"),
          "anchor": number(
            try DocumentModel.position(
              in: session.document, path: selected.path + [first.row, first.childIndex], offset: 0)
              - 1),
          "head": number(
            try DocumentModel.position(
              in: session.document, path: selected.path + [last.row, last.childIndex], offset: 0)
              - 1),
        ])
      }
      guard let range = activeDocumentRange() else {
        throw BundleFailure("Missing navigation selection")
      }
      return .object([
        "type": .string("text"), "anchor": number(range.anchor), "head": number(range.head),
      ])
    }
    let directions: [(String, Bool, Bool)] = [
      ("ArrowLeft", true, false), ("ArrowRight", true, true), ("ArrowUp", false, false),
      ("ArrowDown", false, true),
    ]
    for table in tables {
      session.document = .object([
        "type": .string("doc"),
        "content": .array([.paragraph("before"), table, .paragraph("after")]),
      ])
      render()
      window.contentView?.layoutSubtreeIfNeeded()
      let model = try TableGrid(table)
      for cell in model.cells {
        for (key, horizontal, forward) in directions {
          for shift in [false, true] {
            if shift
              && adjacentCell(cell, in: model, horizontal: horizontal, forward: forward) == nil
            {
              continue
            }
            let values = textViews.filter {
              $0.nodePath.starts(with: [1, cell.row, cell.childIndex])
            }
            let text = (forward ? values.last : values.first)!
            restoreSelection(
              EditorSelection(
                path: text.nodePath,
                range: NSRange(location: forward ? (text.string as NSString).length : 0, length: 0))
            )
            let input = try selectionJSON()
            if horizontal {
              _ = moveAcrossDocument(text, forward: forward, extending: shift)
            } else {
              _ = moveVertically(text, forward: forward, extending: shift)
            }
            records.append(
              .object([
                "doc": session.document, "selection": input, "key": .string(key),
                "shift": .bool(shift), "native": try selectionJSON(),
              ]))
          }
        }
      }
      for anchor in model.cells {
        for head in model.cells {
          for (key, horizontal, forward) in directions {
            for shift in [false, true] {
              if shift
                && adjacentCell(head, in: model, horizontal: horizontal, forward: forward) == nil
              {
                continue
              }
              selectTableCells(path: [1], model: model, anchor: anchor, head: head)
              let input = try selectionJSON()
              moveSelectedCells(horizontal: horizontal, forward: forward, extending: shift)
              records.append(
                .object([
                  "doc": session.document, "selection": input, "key": .string(key),
                  "shift": .bool(shift), "native": try selectionJSON(),
                ]))
            }
          }
        }
      }
    }
    let path =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_NAVIGATION_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-navigation-cases.json"
    try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: path))
  }
}
