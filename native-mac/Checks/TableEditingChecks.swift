import Foundation
import KangarooCore

extension BundleStoreTests {
  func sampleTable() -> JSONValue {
    var table = TableEditing.create(rows: 4, columns: 4)
    table["attrs"]["unknown"] = .string("table-metadata")
    for row in 0..<4 {
      var rowNode = table.children[row]
      rowNode["customRow"] = .number(Decimal(row))
      table.replace(at: [row], with: rowNode)
      for column in 0..<4 {
        var cell = table.node(at: [row, column])
        cell["attrs"]["identity"] = .string("cell-\(row)-\(column)")
        cell["content"] = .array([.paragraph("\(row),\(column) 中文 👩🏽‍💻")])
        table.replace(at: [row, column], with: cell)
      }
    }
    return table
  }
  func tableTexts(_ table: JSONValue) -> [String] {
    func texts(_ node: JSONValue) -> [String] {
      node.type == "text" ? [node["text"].string] : node.children.flatMap(texts)
    }
    return texts(table).sorted()
  }
  func testTableSpanGridAndContentPreservation() throws {
    let original = sampleTable()
    let merged = try TableEditing.merge(original, rows: 0...1, columns: 0...1)
    let grid = try TableGrid(merged)
    XCTAssertEqual(grid.rows, 4)
    XCTAssertEqual(grid.columns, 4)
    XCTAssertEqual(grid.cell(row: 1, column: 1)?.node, grid.cell(row: 0, column: 0)?.node)
    XCTAssertEqual(grid.cell(row: 1, column: 2)?.childIndex, 0)
    XCTAssertEqual(tableTexts(merged), tableTexts(original))
    XCTAssertEqual(merged["attrs"], original["attrs"])
    XCTAssertEqual(merged.node(at: [0, 0])["attrs"]["identity"], .string("cell-0-0"))
  }
  func testTableInsertDeleteInsideSpanIsReversible() throws {
    let table = try TableEditing.merge(sampleTable(), rows: 0...1, columns: 0...1)
    let row = try TableEditing.insertRow(table, at: 1)
    XCTAssertEqual(try TableGrid(row).cell(row: 0, column: 0)?.rowSpan, 3)
    XCTAssertEqual(try TableEditing.deleteRow(row, at: 1), table)
    let column = try TableEditing.insertColumn(table, at: 1)
    XCTAssertEqual(try TableGrid(column).cell(row: 0, column: 0)?.columnSpan, 3)
    XCTAssertEqual(try TableEditing.deleteColumn(column, at: 1), table)
  }
  func testDeletingSpanAnchorKeepsRemainingContent() throws {
    let table = try TableEditing.merge(sampleTable(), rows: 0...1, columns: 0...1)
    let rowDeleted = try TableEditing.deleteRow(table, at: 0)!
    XCTAssertEqual(try TableGrid(rowDeleted).cell(row: 0, column: 0)?.rowSpan, 1)
    XCTAssertEqual(rowDeleted.node(at: [0, 0]).children, table.node(at: [0, 0]).children)
    let columnDeleted = try TableEditing.deleteColumn(table, at: 0)!
    XCTAssertEqual(try TableGrid(columnDeleted).cell(row: 0, column: 0)?.columnSpan, 1)
    XCTAssertEqual(columnDeleted.node(at: [0, 0]).children, table.node(at: [0, 0]).children)
  }
  func testTableLayoutWideColumnsSurviveStructuralEdits() throws {
    let original = try TableLayout.applying([7000, 60, 9999, 96], to: sampleTable())
    let merged = try TableEditing.merge(original, rows: 0...1, columns: 0...1)
    XCTAssertEqual(try TableGrid(merged).columnWidths, [7000, 60, 9999, 96])
    let split = try TableEditing.split(merged, row: 0, column: 0)
    XCTAssertEqual(try TableGrid(split).columnWidths, [7000, 60, 9999, 96])
    let inserted = try TableEditing.insertRow(split, at: 1)
    XCTAssertEqual(inserted.node(at: [1, 0])["attrs"]["colwidth"], .array([.number(7000)]))
    XCTAssertEqual(try TableLayout.storedWidths(original), try TableGrid(inserted).columnWidths)
    XCTAssertEqual(original["attrs"]["unknown"], merged["attrs"]["unknown"])
    XCTAssertThrowsError(try TableLayout.applying([0, 1, 2, 3], to: original))
    XCTAssertThrowsError(try TableLayout.applying([60], to: original))
  }
  func testTableToolbarPreservesSpansAndMetadata() throws {
    let original = try TableEditing.merge(sampleTable(), rows: 0...1, columns: 0...1)
    let aligned = try TableToolbarEditing.align(original, columns: 1...2, alignment: "center")
    XCTAssertEqual(aligned["attrs"], original["attrs"])
    XCTAssertEqual(tableTexts(aligned), tableTexts(original))
    for cell in try TableGrid(aligned).cells {
      XCTAssertEqual(
        cell.node["attrs"]["identity"],
        original.node(at: [cell.row, cell.childIndex])["attrs"]["identity"])
      XCTAssertEqual(
        cell.node["attrs"]["align"].string,
        cell.column <= 2 && cell.column + cell.columnSpan > 1 ? "center" : "")
    }
    let resized = try TableToolbarEditing.layout(
      aligned, action: "columnWidth", column: 1,
      renderedWidths: [120, 240, 96, 100], value: 137)
    XCTAssertEqual(try TableLayout.storedWidths(resized), [120, 137, 96, 100])
    XCTAssertEqual(try TableGrid(resized).cell(row: 1, column: 1)?.rowSpan, 2)
    let reset = try TableToolbarEditing.layout(
      resized, action: "reset", column: 1,
      renderedWidths: [120, 137, 96, 100])
    XCTAssertEqual(reset["attrs"]["unknown"], original["attrs"]["unknown"])
    XCTAssertEqual(tableTexts(reset), tableTexts(original))
    XCTAssertEqual(
      try TableGrid(reset).cells.allSatisfy { $0.node["attrs"]["colwidth"] == .null }, true)
    XCTAssertThrowsError(try TableToolbarEditing.align(original, columns: 0...4, alignment: "left"))
    XCTAssertThrowsError(
      try TableToolbarEditing.layout(
        original, action: "columnWidth", column: 0,
        renderedWidths: [120, 240, 96, 100], value: 10001))
  }
  func testTableInsertionPreservesOpaqueNodesAndRejectsInvalidContext() throws {
    var paragraph = JSONValue.paragraph("中文 😀 tail")
    paragraph["attrs"]["identity"] = .string("existing")
    let doc: JSONValue = .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([paragraph]),
    ])
    let inserted = try TableToolbarEditing.insert(doc, at: 1, rows: 2, columns: 3)
    XCTAssertEqual(inserted.document["futureRoot"], doc["futureRoot"])
    XCTAssertEqual(inserted.document.children.contains(paragraph), true)
    XCTAssertEqual(try TableGrid(inserted.document.children[0]).columns, 3)
    XCTAssertThrowsError(try TableToolbarEditing.insert(doc, at: 1, rows: 101, columns: 1))
    XCTAssertThrowsError(try TableToolbarEditing.insert(doc, at: 1, rows: 1, columns: 31))
    XCTAssertThrowsError(
      try TableToolbarEditing.insert(inserted.document, at: 4, rows: 1, columns: 1))
    var code = paragraph
    code["type"] = .string("codeBlock")
    XCTAssertThrowsError(
      try TableToolbarEditing.insert(
        .object(["type": .string("doc"), "content": .array([code])]), at: 1, rows: 1, columns: 1))
  }
  func testTableSplitAndResizePreserveMetadata() throws {
    let original = sampleTable()
    let merged = try TableEditing.merge(original, rows: 0...1, columns: 0...1)
    let resized = try TableEditing.resizeColumn(merged, column: 1, width: 230)
    let grid = try TableGrid(resized)
    XCTAssertEqual(grid.columnWidths, [160, 230, 160, 160])
    XCTAssertEqual(tableTexts(resized), tableTexts(original))
    let split = try TableEditing.split(resized, row: 1, column: 1)
    XCTAssertEqual(try TableGrid(split).cells.count, 16)
    XCTAssertEqual(try TableGrid(split).columnWidths, [160, 230, 160, 160])
    XCTAssertEqual(tableTexts(split), tableTexts(original))
    XCTAssertEqual(split.node(at: [0, 0])["attrs"]["identity"], .string("cell-0-0"))
    XCTAssertEqual(split.node(at: [0, 1])["attrs"]["identity"], .null)
  }
  func testTableRejectsOverlapsHolesAndPartialMerges() throws {
    var broken = sampleTable()
    var cell = broken.node(at: [0, 1])
    cell["attrs"]["rowspan"] = .number(2)
    broken.replace(at: [0, 1], with: cell)
    XCTAssertThrowsError(try TableGrid(broken))
    var hole = sampleTable()
    var row = hole.children[1]
    row["content"] = .array(Array(row.children.dropLast()))
    hole.replace(at: [1], with: row)
    XCTAssertThrowsError(try TableGrid(hole))
    let merged = try TableEditing.merge(sampleTable(), rows: 0...1, columns: 0...1)
    XCTAssertThrowsError(try TableEditing.merge(merged, rows: 1...2, columns: 1...2))
    XCTAssertThrowsError(try TableEditing.resizeColumn(merged, column: 0, width: 0))
    XCTAssertThrowsError(try TableEditing.deleteRow(merged, at: -1))
    XCTAssertNil(try TableEditing.deleteRow(TableEditing.create(rows: 1, columns: 2), at: 0))
    XCTAssertNil(try TableEditing.deleteColumn(TableEditing.create(rows: 2, columns: 1), at: 0))
  }
  func testTableEveryInsertionBoundaryPreservesExistingCells() throws {
    let original = try TableEditing.merge(sampleTable(), rows: 1...2, columns: 1...2)
    for boundary in 0...4 {
      let row = try TableEditing.insertRow(original, at: boundary)
      XCTAssertEqual(try TableGrid(row).rows, 5)
      XCTAssertEqual(tableTexts(row), tableTexts(original))
      XCTAssertEqual(try TableEditing.deleteRow(row, at: boundary), original)
      let column = try TableEditing.insertColumn(original, at: boundary)
      XCTAssertEqual(try TableGrid(column).columns, 5)
      XCTAssertEqual(tableTexts(column), tableTexts(original))
      XCTAssertEqual(try TableEditing.deleteColumn(column, at: boundary), original)
    }
  }
  func testMergedTableSurvivesBundleSave() throws {
    let store = try make()
    let table = try TableEditing.merge(sampleTable(), rows: 1...3, columns: 1...2)
    var doc = store.originalDocument
    doc["content"] = .array([table])
    try store.save(doc)
    let reopened = try BundleStore(url: store.url)
    XCTAssertNil(reopened.warning)
    XCTAssertEqual(reopened.originalDocument, doc)
    XCTAssertEqual(try TableGrid(reopened.originalDocument.children[0]).columns, 4)
  }
}
