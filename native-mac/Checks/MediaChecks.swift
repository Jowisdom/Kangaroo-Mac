import Foundation
import KangarooCore

extension BundleStoreTests {
  func testLegacyInlineMediaMigration() throws {
    func node(_ type: String, _ content: [JSONValue]) -> JSONValue {
      .object(["type": .string(type), "content": .array(content)])
    }
    let bold: JSONValue = .object(["type": .string("bold")])
    var text = JSONValue.text("图前 🧩")
    text["marks"] = .array([bold])
    let image: JSONValue = .object(["type": .string("image"), "attrs": .object([
      "id": .string("img-a"), "src": .string("attachments/images/中文 🔥.jpg"),
      "width": .number(330), "custom": .bool(true)])])
    var marked = image
    marked["marks"] = .array([bold])
    let files = ["kangarooAttachment", "kangarooPdf", "kangarooVideo"].map {
      JSONValue.object(["type": .string($0), "attrs": .object([
        "id": .string($0), "href": .string("attachments/a  b"), "identity": .string("1:2")])])
    }
    let equation: JSONValue = .object(["type": .string("kangarooInlineMath")])
    var heading = node("heading", [text, marked, files[0], equation, .text("后")])
    heading["attrs"] = .object(["level": .number(2), "id": .string("old")])
    let cell = node("tableCell", [node("paragraph", [files[1]])])
    let list = node("taskItem", [node("paragraph", [files[2]])])
    let input = node("doc", [heading, node("table", [node("tableRow", [cell])]),
      node("taskList", [list]), node("blockquote", [node("codeBlock", [image])]), .paragraph()])
    guard let result = MediaEditing.liftingInlineMedia(in: input) else {
      throw BundleFailure("Legacy inline cards did not migrate")
    }
    XCTAssertEqual(result.children.count, 8)
    XCTAssertEqual(result.children[0].children, [text])
    XCTAssertEqual(result.children[0]["attrs"], .object(["level": .number(2)]))
    XCTAssertEqual(result.children[1], image)
    XCTAssertEqual(result.children[2], files[0])
    XCTAssertEqual(result.children[3].children, [equation, .text("后")])
    XCTAssertEqual(result.children[3]["attrs"], result.children[0]["attrs"])
    XCTAssertEqual(result.node(at: [4, 0, 0]).children, [files[1]])
    XCTAssertEqual(result.node(at: [5, 0]).children, [.paragraph(), files[2]])
    XCTAssertEqual(result.children[6].children, [image])
    XCTAssertEqual(result.children[7], .paragraph())
    XCTAssertEqual(MediaEditing.liftingInlineMedia(in: result), nil)
    XCTAssertEqual(MediaEditing.liftingInlineMedia(in: node("doc", [image, .paragraph()])), nil)
  }

  func testMediaResizeRetainsIdentityAndOriginalImageSemantics() throws {
    let store = try make()
    let image: JSONValue = .object([
      "type": .string("image"),
      "attrs": .object([
        "src": .string("attachments/image.png"), "width": .number(400), "height": .number(300),
        "id": .string("image-stable"), "future": .array([.bool(true), .number(5)]),
      ]),
    ])
    var document = assetDocument()
    document["content"] = .array([
      .object(["type": .string("blockquote"), "content": .array([image, document.children[0]])])
    ])
    let resized = try MediaEditing.resize(document, path: [0, 0], width: 240)
    XCTAssertEqual(resized.node(at: [0, 0])["attrs"]["height"], .null)
    XCTAssertEqual(resized.node(at: [0, 0])["attrs"]["width"], .number(240))
    XCTAssertEqual(resized.node(at: [0, 0])["attrs"]["future"], image["attrs"]["future"])
    XCTAssertEqual(resized.node(at: [0, 0])["attrs"]["id"], image["attrs"]["id"])
    var withTitle = resized
    var card = resized.node(at: [0, 1])
    card["attrs"]["title"] = .string("报告 [kangaroo-attachment-id=12:34] [kangaroo-pdf-width=420]")
    withTitle.replace(at: [0, 1], with: card)
    let pdf = try MediaEditing.resize(withTitle, path: [0, 1], width: 2000)
    XCTAssertEqual(pdf.node(at: [0, 1])["attrs"]["title"], .string("报告 [kangaroo-attachment-id=12:34] [kangaroo-pdf-width=1600]"))
    XCTAssertEqual(pdf.node(at: [0, 1])["attrs"]["width"], .number(1600))
    try store.save(pdf)
    XCTAssertEqual(try BundleStore(url: store.url).originalDocument, pdf)
    XCTAssertEqual(
      try String(contentsOf: store.url.appendingPathComponent("text.md"), encoding: .utf8).contains(
        "kangaroo-pdf-width=1600"), true)
  }
  func testMediaRangeDeleteRetainsContainerAndSibling() throws {
    let atom: JSONValue = .object([
      "type": .string("image"), "attrs": .object(["src": .string("attachments/a.png")]),
    ])
    let document: JSONValue = .object([
      "type": .string("doc"),
      "content": .array([
        .object(["type": .string("blockquote"), "content": .array([atom, .paragraph("after")])]),
        .paragraph("outside"),
      ]),
    ])
    let range = try MediaEditing.range(in: document, path: [0, 0])
    XCTAssertEqual(range, 1..<2)
    XCTAssertEqual(
      try DocumentModel.slice(document, from: range.lowerBound, to: range.upperBound).content,
      [atom])
    let result = try DocumentModel.replaceFitted(
      document, from: range.lowerBound, to: range.upperBound, with: DocumentSlice(content: []))
    XCTAssertEqual(result.document.node(at: [0]).children, [.paragraph("after")])
    XCTAssertEqual(result.document.node(at: [1]), .paragraph("outside"))
    XCTAssertThrowsError(try MediaEditing.resize(document, path: [9], width: 400))
    XCTAssertThrowsError(try MediaEditing.range(in: document, path: [0, 1]))
  }
}
