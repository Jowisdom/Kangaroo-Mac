import Foundation
import KangarooCore

extension BundleStoreTests {
  func listDocument(_ items: [String], ordered: Bool = false) -> JSONValue {
    .object([
      "type": .string("doc"),
      "content": .array([
        .object([
          "type": .string(ordered ? "orderedList" : "taskList"),
          "attrs": .object(["start": .number(7), "unknownList": .bool(true)]),
          "content": .array(
            items.enumerated().map { index, title in
              .object([
                "type": .string(ordered ? "listItem" : "taskItem"),
                "attrs": .object([
                  "id": .string("task-\(index)"), "checked": .bool(true),
                  "calendar": .object(["startDate": .string("2026-11-30")]), "custom": .number(42),
                ]), "content": .array([.paragraph(title)]),
              ])
            }),
        ])
      ]),
    ])
  }
  func testTaskSplitDoesNotDuplicateIdentityOrSchedule() throws {
    let original = listDocument(["左边右边", "后续"])
    let edit = ListEditing.split(
      original, blockPath: [0, 0, 0], left: .paragraph("左边"), right: .paragraph("右边"), atEnd: false)!
    let old = edit.document.node(at: [0, 0])
    let new = edit.document.node(at: [0, 1])
    XCTAssertEqual(old["attrs"], original.node(at: [0, 0])["attrs"])
    XCTAssertEqual(new["attrs"]["id"], .null)
    XCTAssertEqual(new["attrs"]["calendar"], .null)
    XCTAssertEqual(new["attrs"]["checked"], .bool(false))
    XCTAssertEqual(new["attrs"]["custom"], .number(42))
    XCTAssertEqual(edit.document.node(at: [0, 2]), original.node(at: [0, 1]))
    XCTAssertEqual(edit.focusPath, [0, 1, 0])
  }
  func testTaskEndEnterPreservesNestedSubtree() throws {
    var original = listDocument(["父任务", "后续"])
    var parent = original.node(at: [0, 0])
    parent["content"] = .array(parent.children + [listDocument(["子任务"]).children[0]])
    original.replace(at: [0, 0], with: parent)
    let edit = ListEditing.split(
      original, blockPath: [0, 0, 0], left: .paragraph("父任务"), right: .paragraph(), atEnd: true)!
    XCTAssertEqual(edit.document.node(at: [0, 0]), parent)
    XCTAssertEqual(edit.document.node(at: [0, 1]).children, [.paragraph()])
    XCTAssertEqual(edit.document.node(at: [0, 2]), original.node(at: [0, 1]))
  }
  func testIndentThenLiftIsLossless() throws {
    let original = listDocument(["A", "B", "C"])
    let indented = ListEditing.indent(original, itemPath: [0, 1])!
    XCTAssertEqual(indented.document.node(at: [0, 0, 1, 0]), original.node(at: [0, 1]))
    XCTAssertEqual(indented.focusPath, [0, 0, 1, 0, 0])
    let lifted = ListEditing.lift(indented.document, itemPath: [0, 0, 1, 0])!
    XCTAssertEqual(lifted.document, original)
    XCTAssertEqual(lifted.focusPath, [0, 1, 0])
  }
  func testLiftKeepsFollowingNestedItemsInOrder() throws {
    let original = listDocument(["A", "B", "C"])
    let first = ListEditing.indent(original, itemPath: [0, 1])!
    let second = ListEditing.indent(first.document, itemPath: [0, 1])!
    let lifted = ListEditing.lift(second.document, itemPath: [0, 0, 1, 0])!
    XCTAssertEqual(lifted.document.node(at: [0, 1, 0]), .paragraph("B"))
    XCTAssertEqual(lifted.document.node(at: [0, 1, 1, 0]), original.node(at: [0, 2]))
    XCTAssertEqual(lifted.document.node(at: [0, 0]).children, [.paragraph("A")])
  }
  func testEmptyListExitPreservesOrderedNumbering() throws {
    let original = listDocument(["A", "", "C"], ordered: true)
    let edit = ListEditing.split(
      original, blockPath: [0, 1, 0], left: .paragraph(), right: .paragraph(), atEnd: true)!
    XCTAssertEqual(edit.document.children.count, 3)
    XCTAssertEqual(edit.document.children[1], .paragraph())
    XCTAssertEqual(edit.document.children[0]["attrs"]["start"].int, 7)
    XCTAssertEqual(edit.document.children[2]["attrs"]["start"].int, 9)
    XCTAssertEqual(edit.document.children[2].children[0], original.node(at: [0, 2]))
    XCTAssertEqual(edit.focusPath, [1])
  }
  func testListCommandsRejectInvalidContext() throws {
    XCTAssertNil(ListEditing.indent(.emptyDocument, itemPath: [0]))
    XCTAssertNil(ListEditing.lift(.emptyDocument, itemPath: [0]))
    XCTAssertNil(ListEditing.indent(listDocument(["A"]), itemPath: [0, 0]))
    XCTAssertNil(
      ListEditing.split(
        .emptyDocument, blockPath: [0], left: .paragraph(), right: .paragraph(), atEnd: true))
  }
}
