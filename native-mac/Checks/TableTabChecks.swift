import Foundation
import KangarooCore

extension BundleStoreTests {
  func testTableTabSelectionLimitsAndOpaqueMetadata() throws {
    var doc = JSONValue.emptyDocument
    doc["future"] = .string("root")
    doc["content"] = .array([sampleTable()])
    func text(_ a: Int, _ h: Int? = nil) -> JSONValue {
      .object(["type": .string("text"), "anchor": .number(Decimal(a)), "head": .number(Decimal(h ?? a))])
    }
    let first = try DocumentModel.position(in: doc, path: [0, 0, 0, 0], offset: 0)
    let second = try DocumentModel.position(in: doc, path: [0, 0, 1, 0], offset: 0)
    let next = try TableStructureEditing.tab(doc, selection: text(first), backward: false, editable: false)
    XCTAssertEqual(next.accepted, true)
    XCTAssertEqual(next.document, doc)
    XCTAssertEqual(next.selection, text(second, second + DocumentModel.contentSize(doc.node(at: [0, 0, 1, 0]))))
    let last = try DocumentModel.position(in: doc, path: [0, 3, 3, 0], offset: 0)
    let readonly = try TableStructureEditing.tab(doc, selection: text(last), backward: false, editable: false)
    XCTAssertEqual(readonly.accepted, false)
    XCTAssertEqual(readonly.document, doc)
    XCTAssertEqual(readonly.selection, text(last))
    let appended = try TableStructureEditing.tab(doc, selection: text(last), backward: false)
    XCTAssertEqual(appended.accepted, true)
    XCTAssertEqual(try TableGrid(appended.document.children[0]).rows, 5)
    XCTAssertEqual(appended.document["future"], doc["future"])
    XCTAssertEqual(appended.document.node(at: [0, 3, 3])["attrs"]["identity"], .string("cell-3-3"))
    let store = try make()
    try store.save(appended.document)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, appended.document)

    let item: JSONValue = .object(["type": .string("listItem"), "futureItem": .bool(true),
      "content": .array([.paragraph("item"), TableEditing.create(rows: 100, columns: 1)])])
    doc["content"] = .array([.object(["type": .string("orderedList"), "attrs": .object(["start": .number(9), "futureList": .bool(true)]),
      "content": .array([.object(["type": .string("listItem"), "content": .array([.paragraph("before")])]), item])])])
    let end = try DocumentModel.position(in: doc, path: [0, 1, 1, 99, 0, 0], offset: 0)
    let indented = try TableStructureEditing.tab(doc, selection: text(end), backward: false)
    XCTAssertEqual(indented.accepted, true)
    XCTAssertEqual(indented.document.node(at: [0, 0, 1, 0]), item)
    XCTAssertEqual(indented.document.node(at: [0])["attrs"], doc.node(at: [0])["attrs"])
    XCTAssertEqual(indented.document.node(at: [0, 0, 1])["attrs"], .object(["start": .number(1), "type": .null]))
    XCTAssertEqual(indented.selection["head"].int, try DocumentModel.position(in: indented.document, path: [0, 0, 1, 0, 1, 99, 0, 0], offset: 0))
    let beginning = try DocumentModel.position(in: indented.document, path: [0, 0, 1, 0, 1, 0, 0, 0], offset: 0)
    let lifted = try TableStructureEditing.tab(indented.document, selection: text(beginning), backward: true)
    XCTAssertEqual(lifted.accepted, true)
    XCTAssertEqual(lifted.document, doc)
  }
  func testCrossTableDeleteAnchorAndNormalization() throws {
    var table = TableEditing.create(rows: 1, columns: 1)
    var cell = table.node(at: [0, 0]); cell["type"] = .string("tableCell")
    cell["attrs"]["future"] = .string("retained")
    cell["content"] = .array([.paragraph("inside")])
    table.replace(at: [0, 0], with: cell)
    var doc = JSONValue.emptyDocument
    doc["content"] = .array([.paragraph("before"), table, .paragraph("after")])
    let inside = try DocumentModel.position(in: doc, path: [1, 0, 0, 0], offset: 1)
    let selected: JSONValue = .object(["type": .string("text"), "anchor": .number(2), "head": .number(Decimal(inside))])
    XCTAssertEqual(TableStructureEditing.canApply(doc, selection: selected, action: "delete"), true)
    let refused = try TableStructureEditing.apply(doc, selection: selected, action: "delete")
    XCTAssertEqual(refused.accepted, false)
    XCTAssertEqual(refused.document.children.count, 3)
    XCTAssertEqual(refused.document.node(at: [1, 0, 0]).type, "tableHeader")
    XCTAssertEqual(refused.document.node(at: [1, 0, 0])["attrs"]["future"], .string("retained"))
    XCTAssertEqual(refused.selection, selected)
    doc["content"] = .array([table, .paragraph("between"), table])
    let a = try DocumentModel.position(in: doc, path: [0, 0, 0, 0], offset: 0)
    let h = try DocumentModel.position(in: doc, path: [2, 0, 0, 0], offset: 0)
    let deleted = try TableStructureEditing.apply(doc, selection: .object([
      "type": .string("text"), "anchor": .number(Decimal(a)), "head": .number(Decimal(h))]), action: "delete")
    XCTAssertEqual(deleted.accepted, true)
    XCTAssertEqual(deleted.document.children.map(\.type), ["paragraph", "table"])
    XCTAssertEqual(deleted.document.children[0], doc.children[1])
    XCTAssertEqual(deleted.document.node(at: [1, 0, 0])["attrs"]["future"], .string("retained"))
  }
}
