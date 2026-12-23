import Foundation
import KangarooCore

func runBlockCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: input)).array
  let results: [JSONValue] = cases.map { item in
    do {
      let edit = try BlockEditing.toggle(
        item["document"], anchor: item["from"].int,
        head: item["to"].int, type: item["type"].string)
      return .object([
        "document": edit.document, "from": .number(Decimal(edit.anchor)),
        "to": .number(Decimal(edit.head)),
      ])
    } catch { return .object(["error": .string(String(describing: error))]) }
  }
  try JSONValue.array(results).encoded().write(to: output)
}

extension BundleStoreTests {
  func testBlockWrappersPreserveMetadataAndSelection() throws {
    let sparse = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"{"type":"doc","content":[{"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph"}]}]}]}"#
          .utf8))
    XCTAssertEqual(
      try BlockEditing.toggle(sparse, anchor: 3, head: 3, type: "blockquote").document, sparse)
    var paragraph = JSONValue.paragraph("中文 😀")
    paragraph["attrs"]["future"] = .number(12)
    paragraph["_nativeTransient_user"] = .bool(true)
    var text = paragraph.children[0]
    text["future"] = .string("keep")
    text["marks"] = .array([.object(["type": .string("bold")])])
    paragraph["content"] = .array([text])
    let document: JSONValue = .object([
      "type": .string("doc"), "futureRoot": .bool(true),
      "content": .array([paragraph, .paragraph("after")]),
    ])
    let edit = try BlockEditing.toggle(document, anchor: 4, head: 4, type: "orderedList")
    XCTAssertEqual(edit.document.node(at: [0, 0, 0]), paragraph)
    XCTAssertEqual(edit.document["futureRoot"], .bool(true))
    XCTAssertEqual(edit.anchor, 6)
    let lifted = try BlockEditing.toggle(
      edit.document, anchor: edit.anchor, head: edit.head, type: "orderedList")
    XCTAssertEqual(lifted.document, document)
    XCTAssertEqual(lifted.anchor, 4)
    let task = try BlockEditing.toggle(document, anchor: 1, head: 1, type: "taskList")
    XCTAssertEqual(task.document.node(at: [0, 0])["attrs"]["id"].string.isEmpty, false)
    XCTAssertEqual(task.document.node(at: [0, 0])["attrs"]["checked"], .bool(false))
  }
  func testTaskHeadingLiftRetainsNestedContent() throws {
    var document = listDocument(["Parent", "After"])
    var parent = document.node(at: [0, 0])
    parent["attrs"]["headingLevel"] = .number(3)
    let children = listDocument(["Nested"]).children[0]
    parent["content"] = .array(parent.children + [.paragraph("extra"), children])
    document.replace(at: [0, 0], with: parent)
    let result = try BlockEditing.toggleTodo(document, anchor: 3, head: 3)
    XCTAssertEqual(result.document.children[0].type, "heading")
    XCTAssertEqual(result.document.children[0]["attrs"]["level"].int, 3)
    XCTAssertEqual(result.document.children[1], .paragraph("extra"))
    XCTAssertEqual(result.document.children[2], children)
    XCTAssertEqual(result.document.node(at: [3, 0]), document.node(at: [0, 1]))
    XCTAssertEqual(result.anchor, 1)
    let again = try BlockEditing.toggleTodo(result.document, anchor: 1, head: 1)
    XCTAssertEqual(again.document.node(at: [0, 0])["attrs"]["headingLevel"].int, 3)
  }
  func testTaskHeadingRetainsSelection() throws {
    var heading = JSONValue.paragraph("旅行🙂安排")
    heading["type"] = .string("heading")
    heading["attrs"] = .object(["level": .number(2)])
    let document = JSONValue.object(["type": .string("doc"), "content": .array([heading, .paragraph()])])
    let task = try BlockEditing.toggleTodo(document, anchor: 6, head: 2)
    XCTAssertEqual(task.anchor, 8)
    XCTAssertEqual(task.head, 4)
    let restored = try BlockEditing.toggleTodo(task.document, anchor: task.anchor, head: task.head)
    XCTAssertEqual(restored.anchor, 6)
    XCTAssertEqual(restored.head, 2)
  }
  func testTaskLiftDoesNotDuplicateIdentityAndSchedule() throws {
    var document = listDocument(["Parent", "Sibling"])
    var nested = listDocument(["Nested"]).children[0]
    var child = nested.children[0]
    child["attrs"]["id"] = .string("nested-id")
    nested["content"] = .array([child])
    var parent = document.node(at: [0, 0])
    parent["content"] = .array(parent.children + [nested, .paragraph("tail")])
    document.replace(at: [0, 0], with: parent)
    let position = try DocumentModel.position(in: document, path: [0, 0, 1, 0, 0], offset: 0)
    let result = try BlockEditing.toggle(
      document, anchor: position, head: position, type: "taskList")
    let items = result.document.children[0].children
    XCTAssertEqual(items.count, 4)
    XCTAssertEqual(items[0]["attrs"], parent["attrs"])
    XCTAssertEqual(items[1], child)
    XCTAssertEqual(items[2]["attrs"]["id"] == parent["attrs"]["id"], false)
    XCTAssertEqual(items[2]["attrs"]["calendar"], .null)
    XCTAssertEqual(items[2]["attrs"]["custom"], parent["attrs"]["custom"])
    XCTAssertEqual(items[3], document.node(at: [0, 1]))
  }
}
