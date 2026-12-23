import AppKit
import KangarooCore

extension NativeApp {
  func pointerSelectionChecks() throws {
    guard let session = current else { throw BundleFailure("Missing pointer session") }
    let original = session.document
    let originalSelection = selection()
    let board = NSPasteboard.withUniqueName()
    defer {
      board.releaseGlobally()
      pointerGesture = nil
      session.document = original
      session.undo.removeAllActions()
      render()
      restoreSelection(originalSelection)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Pointer selection: " + label) }
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object([
        "type": .string("doc"), "future": .bool(true), "content": .array(nodes),
      ])
      session.undo.removeAllActions()
      render()
      window.contentView?.layoutSubtreeIfNeeded()
    }
    func event(_ type: NSEvent.EventType, _ point: NSPoint, _ count: Int, shift: Bool = false)
      -> NSEvent
    {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: shift ? [.shift] : [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count,
        pressure: 1)!
    }
    func point(_ path: [Int], _ offset: Int, fraction: CGFloat) throws -> (
      BlockTextView, NSPoint, Int
    ) {
      window.contentView?.layoutSubtreeIfNeeded()
      guard let text = textViews.first(where: { $0.nodePath == path }),
        let start = text.insertionRect(at: offset)
      else { throw BundleFailure("Missing pointer geometry") }
      let value = text.string as NSString
      let end =
        offset < value.length
        ? NSMaxRange(value.rangeOfComposedCharacterSequence(at: offset)) : offset
      let next = text.insertionRect(at: end) ?? start
      let x =
        start.minX
        + (abs(start.minY - next.minY) < 1 ? max(2, next.minX - start.minX) * fraction : 2)
      let windowPoint = text.convert(NSPoint(x: x, y: start.midY), to: nil)
      if let expected = tableContext(text) {
        try check(
          samePointerCell(tablePointerContext(at: windowPoint), expected),
          "fixture point hits visible cell \(path)")
      }
      return (text, windowPoint, end - offset)
    }
    func oracleSelection() throws -> JSONValue? {
      if let selected = selectedTableCells, let context = selectedTableContext() {
        let anchor =
          selected.anchor.flatMap { context.grid.cell(row: $0.row, column: $0.column) }
          ?? context.cell
        let head =
          selected.head.flatMap { context.grid.cell(row: $0.row, column: $0.column) }
          ?? context.cell
        func position(_ cell: TableGrid.Cell) throws -> JSONValue {
          .number(
            Decimal(
              try DocumentModel.position(
                in: session.document,
                path: selected.path + [cell.row, cell.childIndex], offset: 0) - 1))
        }
        return .object([
          "type": .string("cell"), "anchor": try position(anchor), "head": try position(head),
        ])
      }
      guard let range = activeDocumentRange() else { return nil }
      return .object([
        "type": .string("text"), "anchor": .number(Decimal(range.anchor)),
        "head": .number(Decimal(range.head)),
      ])
    }
    var records: [JSONValue] = []
    func gesture(
      _ path: [Int], _ offset: Int, count: Int, fraction: CGFloat = 0.25,
      moves: [([Int], Int)] = [], shift: Bool = false, record: Bool = true
    ) throws {
      let origin = try point(path, offset, fraction: fraction)
      var steps: [JSONValue] = []
      let initial = try oracleSelection()
      let before = session.document
      for (path, offset) in moves {
        let destination = try point(path, offset, fraction: fraction)
        NSApp.postEvent(
          event(.leftMouseDragged, destination.1, count, shift: shift), atStart: false)
        steps.append(
          .object([
            "position": .number(
              Decimal(try DocumentModel.position(in: session.document, path: path, offset: offset))),
            "length": .number(Decimal(destination.2)),
          ]))
      }
      let last = try moves.last.map { try point($0.0, $0.1, fraction: fraction).1 } ?? origin.1
      NSApp.postEvent(event(.leftMouseUp, last, count, shift: shift), atStart: false)
      origin.0.mouseDown(with: event(.leftMouseDown, origin.1, count, shift: shift))
      try check(pointerGesture == nil, "mouse up releases gesture and session snapshot")
      try check(session.document == before, "pointer selection never edits the source document")
      guard let native = try oracleSelection() else {
        throw BundleFailure("Missing pointer result")
      }
      if record {
        var row: JSONValue = .object([
          "doc": session.document, "clicks": .number(Decimal(count)),
          "fraction": .number(Decimal(Double(fraction))),
          "start": .number(
            Decimal(try DocumentModel.position(in: session.document, path: path, offset: offset))),
          "length": .number(Decimal(origin.2)), "moves": .array(steps), "shift": .bool(shift),
          "native": native,
        ])
        if let initial { row["selection"] = initial }
        records.append(row)
      }
    }
    // Exercise AppKit's target and enabled-state checks, not just the serializer.
    let clipboard = NSPasteboard.editorClipboard
    func copyShortcut(_ expected: String) throws {
      clipboard.clearContents()
      let selected = documentSelection
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c",
        charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
      try check(NSApp.mainMenu?.performKeyEquivalent(with: event) == true &&
        clipboard.string(forType: .string) == expected && clipboard.data(forType: Self.richClipboardType) != nil &&
        selected != nil && documentSelection == selected, "Command-C preserves and exports a document selection")
    }
    load([.paragraph("测试中文复制"), .paragraph("第二段")])
    try gesture([0], 2, count: 1, moves: [([0], 4)], record: false)
    try copyShortcut("中文")
    try gesture([1], 2, count: 1, moves: [([0], 2)], record: false)
    let cross = "中文复制\n第二"
    try copyShortcut(cross)
    let click = try point([1], 1, fraction: 0.25)
    guard let menu = click.0.menu(for: event(.rightMouseDown, click.1, 1)),
      let copy = menu.items.first(where: { $0.action == #selector(NSText.copy(_:)) })
    else { throw BundleFailure("Missing text selection context menu") }
    menu.update()
    clipboard.clearContents()
    menu.performActionForItem(at: menu.index(of: copy))
    try check(copy.isEnabled && clipboard.string(forType: .string) == cross,
      "context-click on another selected paragraph keeps the full selection")
    selectEntireDocument()
    try copyShortcut("测试中文复制\n第二段")
    let sample = "hello-world foo_bar can't 3.14  ... 中文分词测试 👩🏽‍💻 😀 école"
    load([.paragraph(sample), .paragraph("next paragraph")])
    let value = sample as NSString
    var offset = 0
    while offset < value.length {
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      try gesture([0], offset, count: 2)
      offset = NSMaxRange(value.rangeOfComposedCharacterSequence(at: offset))
    }
    for offset in [4, 10, 18, 24] { try gesture([0], offset, count: 2, fraction: 0.75) }
    for sample in ["😀 next", "a😀b end", "one  😀 next", "👩🏽‍💻😀 école", "中文😀文字", "𠮷野家 𝒜lpha"] {
      load([.paragraph(sample), .paragraph("last")])
      let value = sample as NSString
      var offset = 0
      while offset < value.length {
        for fraction: CGFloat in [0.25, 0.75] {
          try gesture([0], offset, count: 2, fraction: fraction)
        }
        offset = NSMaxRange(value.rangeOfComposedCharacterSequence(at: offset))
      }
    }
    let code: JSONValue = .object([
      "type": .string("codeBlock"), "content": .array([.text("let first = 1\nlet second = 2\n")]),
    ])
    let list: JSONValue = .object([
      "type": .string("bulletList"),
      "content": .array([
        .object(["type": .string("listItem"), "content": .array([.paragraph("nested words")])])
      ]),
    ])
    load([
      .paragraph("first words here"), .paragraph("middle words here"), list, code,
      .paragraph("last words here"),
    ])
    for count in [1, 2, 3] {
      for (start, moves) in [
        (([0], 7), [([1], 8)]), (([1], 8), [([0], 7)]),
        (([0], 7), [([1], 8), ([0], 7)]), (([1], 8), [([0], 7), ([4], 7)]),
        (([0], 7), [([2, 0, 0], 8)]), (([3], 5), [([4], 7)]),
      ] {
        try gesture(start.0, start.1, count: count, moves: moves)
      }
      try gesture([3], 18, count: count)
    }
    for count in [2, 3] {
      restoreSelection(EditorSelection(path: [4], range: NSRange(location: 8, length: 0)))
      try gesture([0], 7, count: count, shift: true)
    }
    for path in [[0], [1], [2, 0, 0], [4]] {
      let length =
        (session.document.node(at: path).children.map { $0["text"].string }.joined() as NSString)
        .length
      try gesture(path, length - 1, count: 2, fraction: 0.75)
    }
    let before = session.document
    try gesture([0], 7, count: 2, moves: [([4], 7)])
    let range = documentSelection!
    try mediaScreenshot(
      window.contentView!, path: "/private/tmp/kangaroo-native-word-selection.png")
    try check(copyDocumentSelection(to: board), "copy word-based cross-block range")
    try check(
      board.string(forType: .string)?.contains("middle words") == true,
      "copy includes intermediate blocks")
    focused!.insertText("替换", replacementRange: NSRange(location: NSNotFound, length: 0))
    session.undo.undo()
    try check(
      session.document == before && documentSelection == range,
      "undo restores original word range and document")
    try check(copyDocumentSelection(to: board, cut: true), "cut selected words")
    session.undo.undo()
    try check(
      session.document == before && documentSelection == range, "cut undo restores directed range")
    restoreSelection(EditorSelection(path: [4], range: NSRange(location: 8, length: 0)))
    try gesture([0], 7, count: 1, shift: true)
    let cell: (String) -> JSONValue = {
      .object([
        "type": .string("tableCell"),
        "content": .array([.paragraph($0), .paragraph("second paragraph")]),
      ])
    }
    let table: JSONValue = .object([
      "type": .string("table"),
      "content": .array([
        .object([
          "type": .string("tableRow"), "content": .array([cell("cell words"), cell("other cell")]),
        ])
      ]),
    ])
    load([.paragraph("before table"), table, .paragraph("after table")])
    for path in [[1, 0, 0, 0], [1, 0, 0, 1], [1, 0, 1, 0]] {
      try gesture(path, 2, count: 3)
      try gesture(path, 2, count: 3, moves: [([2], 2)])
    }
    var regular = TableEditing.create()
    for row in 0..<3 {
      for column in 0..<3 {
        var cell = regular.node(at: [row, column])
        cell["attrs"]["futureCell"] = .string("identity-\(row)-\(column)")
        cell["content"] = .array([.paragraph("cell \(row) \(column) words")])
        if row == 0 && column == 0 {
          cell["content"] = .array([.paragraph("cell 0 0 words"), .paragraph("second line words")])
        }
        regular.replace(at: [row, column], with: cell)
      }
    }
    load([.paragraph("before"), regular, .paragraph("between"), regular, .paragraph("after")])
    for count in [1, 2, 3] {
      for (start, moves) in [
        ([1, 0, 0, 0], [[1, 0, 2, 0]]), ([1, 0, 0, 0], [[1, 2, 0, 0]]),
        ([1, 2, 2, 0], [[1, 0, 0, 0]]), ([1, 0, 0, 0], [[1, 2, 2, 0], [1, 0, 0, 0]]),
        ([1, 0, 0, 0], [[1, 0, 0, 1]]), ([1, 0, 0, 0], [[2], [1, 1, 1, 0]]),
        ([1, 0, 0, 0], [[1, 1, 1, 0], [2]]), ([1, 0, 0, 0], [[3, 0, 1, 0]]),
      ] { try gesture(start, 2, count: count, moves: moves.map { ($0, 3) }) }
      for target in [[1, 0, 0, 0], [1, 2, 2, 0], [3, 0, 1, 0]] {
        restoreSelection(
          EditorSelection(path: [1, 0, 0, 0], range: NSRange(location: 2, length: 0)))
        try gesture(target, 3, count: count, shift: true)
      }
      let model = try TableGrid(regular)
      for target in [[1, 1, 1, 0], [2], [3, 0, 1, 0]] {
        selectTableCells(
          path: [1], model: model, anchor: model.cell(row: 2, column: 2)!,
          head: model.cell(row: 0, column: 0)!)
        try gesture(target, 3, count: count, shift: true)
      }
    }
    for path in [[0], [1, 0, 0, 0], [1, 0, 0, 1], [1, 0, 1, 0], [1, 0, 2, 0], [1, 2, 2, 0]] {
      let length = (DocumentModel.plainText(session.document.node(at: path).children) as NSString)
        .length
      try gesture(path, length - 1, count: 2, fraction: 0.75)
    }
    let paddingGrid = tableViews[[1]]!
    let paddingModel = try TableGrid(regular)
    func paddingPoint(_ row: Int, _ column: Int) -> NSPoint {
      let region = paddingGrid.regions.first { $0.cell.row == row && $0.cell.column == column }!
      return region.view.convert(NSPoint(x: 8, y: region.view.bounds.midY), to: nil)
    }
    selectTableCells(
      path: [1], model: paddingModel, anchor: paddingModel.cell(row: 2, column: 2)!,
      head: paddingModel.cell(row: 0, column: 0)!)
    paddingGrid.mouseDown(with: event(.leftMouseDown, paddingPoint(1, 1), 1, shift: true))
    paddingGrid.mouseDragged(with: event(.leftMouseDragged, paddingPoint(0, 2), 1, shift: true))
    paddingGrid.mouseUp(with: event(.leftMouseUp, paddingPoint(0, 2), 1, shift: true))
    try check(
      selectedTableCells?.anchor?.row == 2 && selectedTableCells?.anchor?.column == 2
        && selectedTableCells?.head?.row == 0 && selectedTableCells?.head?.column == 2
        && selectedTableCells?.rows == 0...2 && selectedTableCells?.columns == 2...2,
      "Shift drag from cell padding preserves and reverses rectangle anchor")
    try check(pointerGesture == nil, "grid mouse up releases gesture")
    paddingGrid.mouseDown(with: event(.leftMouseDown, paddingPoint(0, 0), 1))
    let paddingBefore = session.document
    let paddingSelection = try oracleSelection()
    session.document["futurePointerMutation"] = .bool(true)
    paddingGrid.mouseDragged(with: event(.leftMouseDragged, paddingPoint(2, 2), 1))
    try check(
      (try oracleSelection()) == paddingSelection, "changed document cancels in-flight grid drag")
    session.document = paddingBefore
    paddingGrid.mouseUp(with: event(.leftMouseUp, paddingPoint(2, 2), 1))
    restoreSelection(EditorSelection(path: [1, 0, 0, 0], range: NSRange(location: 0, length: 0)))
    let compositionBefore = session.document
    let composing = focused!
    composing.setMarkedText(
      "组合", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    paddingGrid.mouseDown(with: event(.leftMouseDown, paddingPoint(1, 1), 1, shift: true))
    paddingGrid.mouseUp(with: event(.leftMouseUp, paddingPoint(1, 1), 1, shift: true))
    try check(
      !composing.hasMarkedText()
        && DocumentModel.plainText(session.document.node(at: [1, 0, 0]).children).hasPrefix("组合")
        && selectedTableCells?.rows == 0...1 && selectedTableCells?.columns == 0...1,
      "cell padding commits composition before extending selection")
    session.undo.undo()
    try check(session.document == compositionBefore, "composition commit remains one undo")
    let staleSelection = try oracleSelection()
    try check(
      paddingGrid.onPointerSelection?(event(.leftMouseDown, .zero, 1), false) == false,
      "removed table grid rejects pointer callback")
    paddingGrid.onCellSelection?(0...0, 0...0)
    paddingGrid.onResize?([999, 160, 160])
    try check(
      session.document == compositionBefore && (try oracleSelection()) == staleSelection,
      "removed grid cannot resize or select a replacement table")
    try gesture([1, 1, 1, 0], 2, count: 2, moves: [([1, 0, 0, 0], 3)])
    window.contentView?.layoutSubtreeIfNeeded()
    let selectedGrid = selectedTableView!
    for region in selectedGrid.regions {
      let selected =
        selectedTableCells!.rows.contains(region.cell.row)
        && selectedTableCells!.columns.contains(region.cell.column)
      try check(region.selectionOverlay.isHidden != selected, "cell tint follows rectangle")
      try check(
        region.selectionOverlay.hitTest(.zero) == nil,
        "cell tint never intercepts text or resize input")
      try check(
        region.selectionOverlay.frame == region.view.bounds, "cell tint follows merged cell bounds")
    }
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-table-pointer.png")
    let tableBefore = session.document
    let rectangleBefore = try oracleSelection()
    try check(copyTableSelection(to: board, cut: true), "cross-cell drag cut")
    session.undo.undo()
    try check(
      session.document == tableBefore && (try oracleSelection()) == rectangleBefore,
      "cross-cell cut undo restores rectangle direction and opaque cell data")
    let merged = try TableEditing.merge(regular, rows: 0...1, columns: 0...1)
    load([.paragraph("before"), merged, .paragraph("after")])
    let model = try TableGrid(merged)
    for count in [1, 2, 3] {
      for (start, end) in [
        (model.cells.first!, model.cells.last!), (model.cells.last!, model.cells.first!),
        (model.cell(row: 0, column: 2)!, model.cell(row: 2, column: 0)!),
      ] {
        try gesture(
          [1, start.row, start.childIndex, 0], 2, count: count,
          moves: [([1, end.row, end.childIndex, 0], 3)])
      }
    }
    var nested = TableEditing.create(rows: 1, columns: 2)
    var inner = TableEditing.create(rows: 1, columns: 2)
    for column in 0..<2 {
      var cell = inner.node(at: [0, column])
      cell["content"] = .array([.paragraph("inner words")])
      inner.replace(at: [0, column], with: cell)
    }
    var outerCell = nested.node(at: [0, 0])
    outerCell["attrs"]["colwidth"] = .array([.number(400)])
    outerCell["content"] = .array([.paragraph("outer words"), inner, .paragraph("outer ending")])
    nested.replace(at: [0, 0], with: outerCell)
    var otherCell = nested.node(at: [0, 1])
    otherCell["content"] = .array([.paragraph("other words")])
    nested.replace(at: [0, 1], with: otherCell)
    load([.paragraph("before"), nested, .paragraph("after")])
    for count in [1, 2, 3] {
      try gesture([1, 0, 0, 1, 0, 0, 0], 2, count: count, moves: [([1, 0, 0, 1, 0, 1, 0], 3)])
      try gesture([1, 0, 0, 1, 0, 0, 0], 2, count: count, moves: [([1, 0, 1, 0], 3)])
      try gesture([1, 0, 0, 0], 2, count: count, moves: [([1, 0, 0, 1, 0, 1, 0], 3)])
    }
    load([.paragraph("before"), regular, .paragraph()])
    restoreSelection(EditorSelection(path: [1, 0, 0, 0], range: NSRange(location: 0, length: 0)))
    let firstCellStart = try DocumentModel.position(
      in: session.document, path: [1, 0, 0, 0], offset: 0)
    try check(
      navigateDocument(.page(forward: true, extending: true)),
      "page selection across table boundary handled")
    try check(
      documentSelection == DocumentSelection(anchor: firstCellStart, head: firstCellStart + 14)
        && focused?.nodePath == [1, 0, 0, 0] && window.firstResponder === focused,
      "normalized page selection retains the corrected first responder and caret")
    load([.paragraph("before"), TableEditing.create(rows: 2, columns: 2), .paragraph("after")])
    for count in [1, 2, 3] {
      try gesture([1, 0, 0, 0], 0, count: count)
      try gesture([1, 0, 0, 0], 0, count: count, moves: [([1, 1, 1, 0], 0)])
      try gesture([1, 1, 1, 0], 0, count: count, moves: [([1, 0, 0, 0], 0)])
    }
    let inline: JSONValue = .object([
      "type": .string("kangarooInlineMath"), "attrs": .object(["latex": .string("x^2")]),
    ])
    load([
      .object([
        "type": .string("paragraph"),
        "content": .array([.text("before "), inline, .text(" after")]),
      ])
    ])
    let formula = try point([0], 7, fraction: 0.25)
    NSApp.postEvent(event(.leftMouseUp, formula.1, 2), atStart: false)
    formula.0.mouseDown(with: event(.leftMouseDown, formula.1, 2))
    _ = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
    try check(
      mathEditor?.window?.isVisible == true && mathEditor?.source.string == "x^2",
      "double-click still opens inline math")
    mathEditor?.close()
    try check(
      session.document.children[0].children[1] == inline, "opening formula does not mutate it")
    // A callback from a removed view must never use its path in the new document.
    let stale = textViews[0]
    render()
    try check(
      !handleDocumentPointer(stale, event: event(.leftMouseDown, .zero, 2), dragging: false),
      "stale pointer source rejected")
    load([TableEditing.create(rows: 45, columns: 3), .paragraph()])
    scrollDocument(to: 0)
    let tall = tableViews[[0]]!
    let firstCell = tall.regions[0].view
    let firstPoint = firstCell.convert(NSPoint(x: 8, y: firstCell.bounds.midY), to: nil)
    let clip = editorScroll.contentView
    let edge = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.maxY + 8), to: nil)
    tall.mouseDown(with: event(.leftMouseDown, firstPoint, 1))
    tall.mouseDragged(with: event(.leftMouseDragged, edge, 1))
    let initialY = clip.bounds.minY
    for _ in 0..<12 { scrollTableSelection(at: edge) }
    try check(tableScrollTimer != nil && clip.bounds.minY > initialY && selectedTableCells?.rows.lowerBound == 0
      && (selectedTableCells?.rows.upperBound ?? 0) > 5, "stationary edge advances rectangle")
    let high = selectedTableCells?.rows.upperBound ?? 0
    let reverse = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.minY - 8), to: nil)
    for _ in 0..<12 { scrollTableSelection(at: reverse) }
    try check((selectedTableCells?.rows.upperBound ?? high) < high, "edge selection reverses")
    tall.mouseUp(with: event(.leftMouseUp, reverse, 1))
    try check(pointerGesture == nil && tableScrollTimer == nil, "mouse up stops continuous scrolling")
    let output =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_POINTER_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-pointer-cases.json"
    try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: output))
    print(
      "PASS native multi-click pointer selection: word/paragraph drag, reversal, nested blocks, code, Unicode, copy/cut/typing/undo and gesture lifetime. \(records.count) oracle cases."
    )
  }
}
