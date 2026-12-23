import Foundation
import KangarooCore

extension BundleStoreTests {
  func testTableStructureKeepsMetadataAndBundleCompatibility() throws {
    var table = sampleTable()
    table["attrs"]["layoutMode"] = .string("auto")
    var cell = table.node(at: [1, 2])
    cell["attrs"]["align"] = .string("center")
    table.replace(at: [1, 2], with: cell)
    let doc: JSONValue = .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([.paragraph("before"), table, .paragraph("after")]),
    ])
    let anchor = try DocumentModel.position(in: doc, path: [1, 2, 2], offset: 0) - 1
    let head = try DocumentModel.position(in: doc, path: [1, 1, 1], offset: 0) - 1
    let selected: JSONValue = .object([
      "type": .string("cell"), "anchor": .number(Decimal(anchor)), "head": .number(Decimal(head)),
    ])
    let edit = try TableStructureEditing.apply(doc, selection: selected, action: "deleteRow")
    XCTAssertEqual(edit.accepted, true)
    XCTAssertEqual(edit.document["futureRoot"], .bool(true))
    XCTAssertEqual(edit.document.children[0], doc.children[0])
    XCTAssertEqual(edit.document.children[2], doc.children[2])
    let result = edit.document.children[1]
    let grid = try TableGrid(result)
    XCTAssertEqual(grid.rows, 2)
    XCTAssertEqual(result["attrs"]["unknown"], table["attrs"]["unknown"])
    XCTAssertEqual(result.children[1]["customRow"], .number(3))
    for cell in grid.cells {
      XCTAssertEqual(
        cell.node["attrs"]["identity"].string, "cell-\(cell.row == 0 ? 0 : 3)-\(cell.column)")
      XCTAssertEqual(cell.node.type, cell.row == 0 ? "tableHeader" : "tableCell")
    }
    let store = try make()
    try store.save(edit.document)
    let reopened = try BundleStore(url: store.url)
    XCTAssertNil(reopened.warning)
    XCTAssertEqual(reopened.originalDocument, edit.document)
  }
  func testTableStructureLimitsAndMergedRowRepair() throws {
    let sole: JSONValue = .object([
      "type": .string("doc"), "content": .array([TableEditing.create(rows: 1, columns: 1)]),
    ])
    let selection: JSONValue = .object([
      "type": .string("text"), "anchor": .number(4), "head": .number(4),
    ])
    for action in ["deleteRow", "deleteColumn"] {
      let edit = try TableStructureEditing.apply(sole, selection: selection, action: action)
      XCTAssertEqual(edit.accepted, false)
      XCTAssertEqual(edit.document, sole)
      XCTAssertEqual(edit.selection, selection)
    }
    let deleted = try TableStructureEditing.apply(sole, selection: selection, action: "delete")
    XCTAssertEqual(deleted.document.children.map(\.type), ["paragraph"])
    XCTAssertEqual(deleted.selection["head"].int, 1)
    let table = try TableEditing.merge(
      TableEditing.create(rows: 3, columns: 3), rows: 0...1, columns: 0...1)
    let doc: JSONValue = .object([
      "type": .string("doc"), "content": .array([table, .paragraph("tail")]),
    ])
    let position = try DocumentModel.position(in: doc, path: [0, 0, 1, 0], offset: 0)
    let edit = try TableStructureEditing.apply(
      doc,
      selection: .object([
        "type": .string("text"),
        "anchor": .number(Decimal(position)), "head": .number(Decimal(position)),
      ]), action: "rowAfter")
    let grid = try TableGrid(edit.document.children[0])
    XCTAssertEqual(grid.rows, 4)
    XCTAssertEqual(grid.cell(row: 0, column: 0)?.rowSpan, 3)
    XCTAssertEqual(grid.cell(row: 1, column: 2)?.node["attrs"]["colwidth"], .null)
    XCTAssertEqual(edit.selection["head"].int, position)
    XCTAssertThrowsError(
      try MediaEditing.resize(
        .object([
          "type": .string("doc"), "content": .array([.object(["type": .string("horizontalRule")])]),
        ]), path: [0], width: 200))
  }
}
