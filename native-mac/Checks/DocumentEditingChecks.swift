import Foundation
import KangarooCore

extension BundleStoreTests {
  func testRangePastePreservesDefiningStructureAndMetadata() throws {
    var heading: JSONValue = .object([
      "type": .string("heading"), "attrs": .object(["level": .number(2)]),
      "content": .array([.text("新标题")]), "future": .string("preserve"),
    ])
    let slice = DocumentSlice(content: [heading], openStart: 1, openEnd: 1)
    var empty = JSONValue.emptyDocument
    empty["futureRoot"] = .string("keep")
    let result = try DocumentModel.replaceRange(empty, from: 1, to: 1, with: slice)
    XCTAssertEqual(result.document.children, [heading])
    XCTAssertEqual(result.document["futureRoot"], empty["futureRoot"])
    XCTAssertEqual(result.caret, 5)  // Insertion boundary after the heading; UI resolves into its text.
    heading["content"] = .array([.text("前后")])
    heading["future"] = .string("target")
    let target: JSONValue = .object(["type": .string("doc"), "content": .array([heading])])
    let partial = try DocumentModel.replaceRange(target, from: 2, to: 2, with: slice)
    XCTAssertEqual(partial.document.children[0]["future"], .string("target"))
    XCTAssertEqual(DocumentModel.plainText(partial.document.children), "前新标题后")
    XCTAssertEqual(partial.caret, 5)
    XCTAssertThrowsError(
      try DocumentModel.replaceRange(
        empty, from: 1, to: 1, with: DocumentSlice(content: [.paragraph()], openStart: 3)))
  }

  func testRangeDeleteStartsOfBlocksRetainsFollowingIdentity() throws {
    var first = JSONValue.paragraph("one")
    var second = JSONValue.paragraph("two")
    first["future"] = .string("first")
    second["future"] = .string("second")
    let doc: JSONValue = .object([
      "type": .string("doc"), "content": .array([first, second, .paragraph("tail")]),
    ])
    let end = try DocumentModel.position(in: doc, path: [1], offset: 0)
    let result = try DocumentModel.deleteRange(doc, from: 1, to: end)
    XCTAssertEqual(result.document.children, [second, .paragraph("tail")])
    XCTAssertEqual(result.caret, 0)
    let noChange = try DocumentModel.deleteRange(doc, from: 2, to: 2)
    XCTAssertEqual(noChange.document, doc)
    XCTAssertEqual(noChange.caret, 2)
  }

  func testDocumentCrossParagraphReplacementPreservesFormatting() throws {
    var marked = JSONValue.text("后半段")
    marked["marks"] = .array([.object(["type": .string("bold")])])
    marked["future"] = .number(42)
    var first = JSONValue.paragraph("前半段")
    first["attrs"]["unknown"] = .bool(true)
    let last: JSONValue = .object(["type": .string("paragraph"), "content": .array([marked])])
    let doc: JSONValue = .object([
      "type": .string("doc"), "unknownRoot": .string("keep"),
      "content": .array([first, .paragraph("删除整个段落"), last]),
    ])
    let from = try DocumentModel.position(in: doc, path: [0], offset: 1)
    let to = try DocumentModel.position(in: doc, path: [2], offset: 1)
    let result = try DocumentModel.replaceText(doc, from: from, to: to, text: "插入")
    XCTAssertEqual(result.children.count, 1)
    XCTAssertEqual(DocumentModel.plainText(result.children), "前插入半段")
    XCTAssertEqual(result["unknownRoot"], doc["unknownRoot"])
    XCTAssertEqual(result.children[0]["attrs"], first["attrs"])
    XCTAssertEqual(result.children[0].children.last?["future"], .number(42))
    XCTAssertEqual(result.children[0].children.last?["marks"], marked["marks"])
  }
  func testDocumentSliceReinsertionIsLossless() throws {
    let doc = listDocument(["中文 👩🏽‍💻 ABC", "第二项"])
    let from = try DocumentModel.position(in: doc, path: [0, 0, 0], offset: 3)
    let to = try DocumentModel.position(in: doc, path: [0, 1, 0], offset: 2)
    let slice = try DocumentModel.slice(doc, from: from, to: to)
    XCTAssertEqual(try DocumentModel.replace(doc, from: from, to: to, with: slice), doc)
  }
  func testDocumentUnicodeOffsetsCannotSplitSurrogates() throws {
    let doc: JSONValue = .object(["type": .string("doc"), "content": .array([.paragraph("A😀B")])])
    XCTAssertEqual(DocumentModel.textBlocks(in: doc)[0].length, 4)
    XCTAssertThrowsError(try DocumentModel.replaceText(doc, from: 3, to: 3, text: "x"))
    XCTAssertEqual(
      DocumentModel.plainText(
        try DocumentModel.replaceText(doc, from: 2, to: 4, text: "好").children), "A好B")
  }
  func testDocumentMultilinePasteAndSelectAllReplacement() throws {
    let doc: JSONValue = .object([
      "type": .string("doc"), "content": .array([.paragraph("before"), .paragraph("after")]),
    ])
    let to = try DocumentModel.position(in: doc, path: [1], offset: 2)
    let result = try DocumentModel.replaceText(doc, from: 3, to: to, text: "A\r\nB")
    XCTAssertEqual(DocumentModel.plainText(result.children), "beA\nBter")
    let empty = try DocumentModel.replaceText(
      doc, from: 0, to: DocumentModel.contentSize(doc), text: "")
    XCTAssertEqual(empty, .emptyDocument)
  }
  func testDocumentInvalidReplacementCannotBreakTables() throws {
    let doc: JSONValue = .object([
      "type": .string("doc"), "content": .array([TableEditing.create(rows: 2, columns: 2)]),
    ])
    let from = try DocumentModel.position(in: doc, path: [0, 0, 0, 0], offset: 0)
    let to = try DocumentModel.position(in: doc, path: [0, 0, 1, 0], offset: 0)
    XCTAssertThrowsError(try DocumentModel.replaceText(doc, from: from, to: to, text: ""))
  }
}

func runDocumentCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: input)).array
  let results: [JSONValue] = cases.map { item in
    do {
      let document = item["document"]
      let from = item["from"].int
      let to = item["to"].int
      if item["operation"].string == "moveMedia" {
        let path = item["path"].array.map(\.int)
        let edit = try MediaEditing.move(document, path: path, to: to)
        let result = edit?.document ?? document
        let range = try MediaEditing.range(in: result, path: edit?.path ?? path)
        return .object(["document": result, "position": .number(Decimal(range.lowerBound))])
      }
      if item["operation"].string == "tableTab" {
        let result = try TableStructureEditing.tab(document, selection: item["selection"], backward: item["backward"].bool, editable: item["editable"] != .bool(false))
        return .object(["document": result.document, "selection": result.selection, "accepted": .bool(result.accepted)])
      }
      if item["operation"].string == "tableStructure" {
        let result = try TableStructureEditing.apply(document, selection: item["selection"], action: item["action"].string)
        return .object(["document": result.document, "selection": result.selection, "accepted": .bool(result.accepted)])
      }
      if item["operation"].string == "tableToolbarLayout" {
        return try TableToolbarEditing.layout(
          document, action: item["action"].string,
          column: item["column"].int, renderedWidths: item["widths"].array.map(\.int),
          value: item["value"] == .null ? nil : item["value"].int)
      }
      if item["operation"].string == "tableToolbarAlign" {
        return try TableToolbarEditing.align(
          document, columns: from...to, alignment: item["alignment"].string)
      }
      if item["operation"].string == "tableInsert" {
        let result = try TableToolbarEditing.insert(
          document, at: to, rows: item["rows"].int, columns: item["columns"].int)
        return .object(["document": result.document, "caret": .number(Decimal(result.caret))])
      }
      if item["operation"].string == "tableLayout" {
        let widths = try TableLayout.storedWidths(document)
        let fitted = TableLayout.fit(widths, to: Double(item["available"].int))
        let resized = TableLayout.resized(
          fitted, boundary: item["boundary"].int, delta: item["delta"].int)
        return .object([
          "stored": .array(widths.map { .number(Decimal($0)) }),
          "fitted": .array(fitted.map { .number(Decimal($0)) }),
          "resized": .array(resized.map { .number(Decimal($0)) }),
          "document": try TableLayout.applying(resized, to: document),
        ])
      }
      if item["operation"].string == "normalizeSelection" {
        let result = try DocumentModel.normalizeTableTextSelection(document, anchor: from, head: to)
        return .object([
          "type": .string("text"), "anchor": .number(Decimal(result.anchor)),
          "head": .number(Decimal(result.head)),
        ])
      }
      if item["operation"].string == "slice" {
        let slice = try DocumentModel.slice(document, from: from, to: to)
        return .object([
          "content": .array(slice.content), "openStart": .number(Decimal(slice.openStart)),
          "openEnd": .number(Decimal(slice.openEnd)),
        ])
      }
      let slice = item["slice"]
      if ["fit", "range"].contains(item["operation"].string) {
        let operation =
          item["operation"].string == "range"
          ? DocumentModel.replaceRange : DocumentModel.replaceFitted
        let result = try operation(
          document, from, to,
          DocumentSlice(
            content: slice["content"].array, openStart: slice["openStart"].int,
            openEnd: slice["openEnd"].int))
        return .object(["document": result.document, "caret": .number(Decimal(result.caret))])
      }
      return .object([
        "document": try DocumentModel.replace(
          document, from: from, to: to,
          with: DocumentSlice(
            content: slice["content"].array, openStart: slice["openStart"].int,
            openEnd: slice["openEnd"].int))
      ])
    } catch { return .object(["error": .string(error.localizedDescription)]) }
  }
  try JSONValue.array(results).encoded().write(to: output)
}
