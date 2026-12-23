import AppKit
import KangarooCore

extension NativeApp {
  func tableLayoutChecks() throws {
    guard let session = current else { throw BundleFailure("Missing table layout session") }
    let original = session.document
    let windowSize = window.frame.size
    defer {
      session.document = original
      session.undo.removeAllActions()
      window.setContentSize(NSSize(width: windowSize.width, height: windowSize.height))
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Table layout: " + label) }
    }
    func layout() { window.contentView!.layoutSubtreeIfNeeded() }
    func load(_ table: JSONValue) -> NativeTableGridView {
      session.document = .object([
        "type": .string("doc"), "content": .array([table, .paragraph("after")]),
      ])
      session.undo.removeAllActions()
      render()
      layout()
      return tableViews[[0]]!
    }
    func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    var table = try TableLayout.applying(
      [160, 240, 80], to: TableEditing.create(rows: 3, columns: 3), fixed: false)
    table["futureLayout"] = .string("preserved")
    for row in 0..<3 {
      for column in 0..<3 {
        var cell = table.node(at: [row, column])
        cell["attrs"]["futureCell"] = .string("\(row)-\(column)")
        cell["content"] = .array([.paragraph("cell \(row) \(column)")])
        table.replace(at: [row, column], with: cell)
      }
    }
    var geometry: [JSONValue] = []
    func capture(_ grid: NativeTableGridView) {
      let scroll = grid.enclosingScrollView!
      let cells: [JSONValue] = grid.regions.map { region in
        let box = region.view as! NSStackView
        let text = textViews.first {
          $0.nodePath == [0, region.cell.row, region.cell.childIndex, 0]
        }
        return .object([
          "row": .number(Decimal(region.cell.row)), "column": .number(Decimal(region.cell.column)),
          "width": .number(Decimal(Double(region.view.frame.width))),
          "height": .number(Decimal(Double(region.view.frame.height))),
          "paddingX": .number(Decimal(Double(box.edgeInsets.left))),
          "paddingY": .number(Decimal(Double(box.edgeInsets.top))),
          "bold": .bool(
            text.map { NSFontManager.shared.traits(of: $0.baseFont).contains(.boldFontMask) }
              ?? false),
        ])
      }
      geometry.append(
        .object([
          "document": session.document,
          "available": .number(Decimal(Double(scroll.contentSize.width))),
          "widths": .array(grid.widths.map { .number(Decimal(Double($0))) }),
          "tableWidth": .number(Decimal(Double(grid.frame.width))),
          "cells": .array(cells),
        ]))
    }
    var grid = load(table)
    let scroll = grid.enclosingScrollView as! NativeTableScrollView
    let before = session.document
    capture(grid)
    try check(
      grid.widths.map(Int.init)
        == TableLayout.fit([160, 240, 80], to: Double(scroll.contentSize.width)),
      "auto widths follow editor viewport")
    try check(
      !scroll.drawsBackground && !scroll.contentView.drawsBackground && !scroll.hasVerticalScroller,
      "transparent table wrapper without nested vertical scrolling")
    try check(
      abs(scroll.frame.height - grid.frame.height) < 1,
      "no empty horizontal-scroller strip when table fits")
    try check(
      abs(grid.regions[0].view.frame.maxX - grid.regions[1].view.frame.minX) < 1,
      "collapsed cell boundaries without a gap")
    let header = textViews.first { $0.nodePath == [0, 0, 0, 0] }!
    let body = textViews.first { $0.nodePath == [0, 1, 0, 0] }!
    try check(
      NSFontManager.shared.traits(of: header.baseFont).contains(.boldFontMask),
      "header inherits bold appearance")
    try check(
      !NSFontManager.shared.traits(of: body.baseFont).contains(.boldFontMask),
      "body retains regular appearance")
    let box = grid.regions[0].view as! NSStackView
    try check(
      box.edgeInsets.left == 12 && box.edgeInsets.top == 8 && header.textContainerInset.height == 0,
      "original cell padding and paragraph inset")
    try check(
      RichText.encode(header.attributedString()) == table.node(at: [0, 0, 0]).children,
      "header display weight is not serialized as a bold mark")
    restoreSelection(EditorSelection(path: [0, 1, 0, 0], range: NSRange(location: 0, length: 8)))
    let compactHeight = grid.frame.height
    focused!.insertText(String(repeating: "wrapping words ", count: 20), replacementRange: focused!.selectedRange())
    layout()
    try check(
      grid.frame.height > compactHeight + 60, "typing grows wrapped cell and document height")
    focused!.setSelectedRange(NSRange(location: 0, length: (focused!.string as NSString).length))
    focused!.insertText("cell 1 0", replacementRange: focused!.selectedRange())
    layout()
    try check(
      abs(grid.frame.height - compactHeight) < 1,
      "deleting wrapped text shrinks the same table view")
    try check(session.document == before, "display metrics preserve document after restoring text")
    session.undo.removeAllActions()
    let wide = grid.widths
    window.setContentSize(NSSize(width: windowSize.width - 180, height: windowSize.height))
    layout()
    capture(grid)
    try check(
      grid.widths != wide && session.document == before,
      "window resizing refits auto table without mutating source or history")
    window.setContentSize(windowSize)
    layout()
    let initial = grid.widths.map { Int($0.rounded()) }
    let start = grid.convert(NSPoint(x: grid.widths[0], y: 20), to: nil)
    let end = NSPoint(x: start.x + 35, y: start.y)
    grid.mouseDown(with: event(.leftMouseDown, start))
    grid.mouseDragged(with: event(.leftMouseDragged, end))
    try check(
      grid.widths.map(Int.init) == TableLayout.resized(initial, boundary: 0, delta: 35),
      "drag previews adjacent-column redistribution")
    grid.cancelResize()
    try check(
      session.document == before && grid.widths.map(Int.init) == initial && !session.undo.canUndo,
      "cancel restores auto sizing without history")
    for notification in [
      NSWindow.didResignKeyNotification, NSWindow.willStartLiveResizeNotification,
    ] {
      grid.mouseDown(with: event(.leftMouseDown, start))
      grid.mouseDragged(with: event(.leftMouseDragged, end))
      NotificationCenter.default.post(name: notification, object: window)
      try check(
        !grid.isResizing && session.document == before && grid.widths.map(Int.init) == initial,
        "window deactivation and live resize cancel column dragging")
    }
    grid.mouseDown(with: event(.leftMouseDown, start))
    grid.mouseDragged(with: event(.leftMouseDragged, end))
    grid.mouseUp(with: event(.leftMouseUp, end))
    let resized = session.document.children[0]
    try check(
      resized["attrs"]["layoutMode"].string == "fixed", "drag locks displayed widths as fixed")
    try check(
      try TableLayout.storedWidths(resized) == TableLayout.resized(initial, boundary: 0, delta: 35),
      "all row widths commit together")
    try check(
      resized["futureLayout"] == table["futureLayout"]
        && resized.node(at: [2, 2])["attrs"]["futureCell"]
          == table.node(at: [2, 2])["attrs"]["futureCell"],
      "resize preserves opaque table and cell metadata")
    session.undo.undo()
    try check(session.document == before, "one undo restores auto mode and original width weights")
    layout()
    grid = tableViews[[0]]!
    let edge = grid.convert(NSPoint(x: grid.widths.reduce(0, +), y: 20), to: nil)
    let wider = NSPoint(x: edge.x + 100, y: edge.y)
    let wholeInitial = grid.widths.map(Int.init)
    grid.mouseDown(with: event(.leftMouseDown, edge))
    grid.mouseDragged(with: event(.leftMouseDragged, wider))
    grid.mouseUp(with: event(.leftMouseUp, wider))
    try check(
      try TableLayout.storedWidths(session.document.children[0])
        == TableLayout.resized(wholeInitial, boundary: 2, delta: 100),
      "last boundary resizes whole table proportionally")
    session.undo.undo()
    layout()
    grid = tableViews[[0]]!
    let staleStart = grid.convert(NSPoint(x: grid.widths[0], y: 20), to: nil)
    grid.mouseDown(with: event(.leftMouseDown, staleStart))
    session.document["externalMutation"] = .bool(true)
    let mutation = session.document
    grid.mouseDragged(
      with: event(.leftMouseDragged, NSPoint(x: staleStart.x + 100, y: staleStart.y)))
    grid.mouseUp(with: event(.leftMouseUp, staleStart))
    try check(
      session.document == mutation && !grid.isResizing, "changed document cancels stale resize")
    let fixed = try TableLayout.applying([400, 300, 200], to: table)
    grid = load(fixed)
    try check(grid.widths == [400, 300, 200], "fixed table may overflow viewport")
    capture(grid)
    let fixedScroll = grid.enclosingScrollView as! NativeTableScrollView
    try check(
      grid.frame.width > fixedScroll.contentSize.width,
      "wide fixed table has real horizontal overflow")
    fixedScroll.contentView.scroll(to: NSPoint(x: 100, y: 0))
    fixedScroll.reflectScrolledClipView(fixedScroll.contentView)
    try check(fixedScroll.contentView.bounds.minX > 0, "fixed table scrolls horizontally")
    let tall = try TableLayout.applying([180, 180], to: TableEditing.create(rows: 30, columns: 2))
    grid = load(tall)
    try check(
      grid.frame.height > 500
        && abs(grid.enclosingScrollView!.frame.height - grid.frame.height) < 1,
      "long table participates in document scrolling without 500-point clipping")
    grid = load(try TableEditing.merge(table, rows: 0...1, columns: 0...1))
    capture(grid)
    let merged = grid.regions.first { $0.cell.columnSpan == 2 }!
    try check(
      abs(merged.view.frame.width - grid.widths[0] - grid.widths[1]) < 1,
      "merged cell width follows fitted columns")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-table-layout.png")
    var unequal = try TableEditing.merge(table, rows: 0...1, columns: 0...1)
    var tallCell = unequal.node(at: [0, 0])
    tallCell["content"] = .array((0..<6).map { .paragraph("span \($0)") })
    unequal.replace(at: [0, 0], with: tallCell)
    var neighbor = unequal.node(at: [1, 0])
    neighbor["content"] = .array([.paragraph("first"), .paragraph("second")])
    unequal.replace(at: [1, 0], with: neighbor)
    capture(load(unequal))
    var completeSpan = try TableEditing.merge(table, rows: 0...1, columns: 0...2)
    var spanning = completeSpan.node(at: [0, 0])
    spanning["content"] = .array((0..<4).map { .paragraph("span \($0)") })
    completeSpan.replace(at: [0, 0], with: spanning)
    capture(load(completeSpan))
    let fixture =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_TABLE_LAYOUT_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-table-layout-cases.json"
    try JSONValue.array(geometry).encoded().write(to: URL(fileURLWithPath: fixture))
    print(
      "PASS native table layout: responsive/fixed widths, transparent wrapper, padding/header display, adjacent/whole-table resize, cancel/stale/undo, metadata, merged cells and horizontal/document scrolling."
    )
  }
}
