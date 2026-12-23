import Foundation
import KangarooCore

extension BundleStoreTests {
  func testEditableLinksPreserveFormattingMetadataAndMappedAssets() throws {
    func text(_ value: String, bold: Bool = false) -> JSONValue {
      var node = JSONValue.text(value)
      node["future"] = .number(7)
      node["marks"] = .array(
        [
          .object([
            "type": .string("link"), "future": .bool(true),
            "attrs": .object([
              "href": .string("attachments/old.pdf"), "title": .string("说明"), "future": .number(8),
            ]),
          ])
        ] + (bold ? [.object(["type": .string("bold")])] : []))
      return node
    }
    let nodes = [
      text("["), text("中文", bold: true), text("](attachments/old.pdf \"说明\")"), .text(" 中间 "),
      text("[二](attachments/old.pdf \"说明\")"),
    ]
    let mapped = try DocumentAssets.map(nodes) {
      $0 == "attachments/old.pdf" ? "attachments/new file.pdf" : $0
    }
    XCTAssertEqual(
      DocumentModel.plainText(mapped),
      "[中文](<attachments/new file.pdf> \"说明\") 中间 [二](<attachments/new file.pdf> \"说明\")")
    XCTAssertEqual(mapped[1]["text"].string, "中文")
    XCTAssertEqual(mapped[1]["marks"].array.contains { $0.type == "bold" }, true)
    for node in mapped where node["future"].int == 7 {
      let mark = node["marks"].array.first { $0.type == "link" }!
      XCTAssertEqual(mark["attrs"]["href"].string, "attachments/new file.pdf")
      XCTAssertEqual(mark["attrs"]["future"].int, 8)
      XCTAssertEqual(mark["future"].bool, true)
    }
    let paragraph: JSONValue = .object(["type": .string("paragraph"), "content": .array(mapped)])
    XCTAssertEqual(
      try Markdown.render(paragraph),
      "[**中文**](<attachments/new file.pdf> \"说明\") 中间 [二](<attachments/new file.pdf> \"说明\")")
    XCTAssertEqual(try DocumentAssets.references(in: mapped), Set(["attachments/new file.pdf"]))
    XCTAssertEqual(try DocumentAssets.map(nodes) { $0 }, nodes)
    var edited = paragraph
    var children = edited.children
    children[2]["text"] = .string("](https://new \"changed\")")
    edited["content"] = .array(children)
    let normalized = try EditableLinks.normalize(edited)
    let firstMark = normalized.children[1]["marks"].array.first { $0.type == "link" }!
    XCTAssertEqual(firstMark["attrs"]["href"].string, "https://new")
    XCTAssertEqual(firstMark["attrs"]["future"].int, 8)
    XCTAssertEqual(firstMark["future"].bool, true)
    XCTAssertEqual(normalized.children[1]["future"].int, 7)
    XCTAssertEqual(try EditableLinks.normalize(normalized), normalized)
    var plain = text("old label")
    let legacy: JSONValue = .object(["type": .string("paragraph"), "content": .array([plain])])
    XCTAssertEqual(try EditableLinks.normalize(legacy, preserveLegacyLabels: true), legacy)
    plain["text"] = .string("x")
    XCTAssertEqual(
      EditableLinks.unescapeLabelRuns([.text("a\\"), plain, .text("\\]b")]).map {
        $0["text"].string
      }.joined(), "a\\x]b")
  }
}
