import Foundation
import KangarooCore

extension BundleStoreTests {
  func testExportLinkPolicyAndMixedAttachmentLabel() throws {
    func text(_ value: String, href: String, bold: Bool = false) -> JSONValue {
      var result = JSONValue.text(value)
      result["marks"] = .array(
        [
          .object([
            "type": .string("link"),
            "attrs": .object(["href": .string(href), "title": .string("引用标题")]),
          ])
        ] + (bold ? [.object(["type": .string("bold")])] : []))
      return result
    }
    let doc: JSONValue = .object([
      "type": .string("doc"),
      "content": .array([
        .object([
          "type": .string("paragraph"),
          "content": .array([
            text("资料", href: "attachments/report.zip"),
            text("压缩包", href: "attachments/report.zip", bold: true),
            .text(" "), text("Zotero", href: "zotero://select/library/items/ABC"),
            .text(" "), text("无效", href: "javascript:alert(1)"),
          ]),
        ])
      ]),
    ])
    let html = try DocumentExport.html(doc, title: "链接", image: { _ in nil })
    XCTAssertEqual(html.components(separatedBy: "附件未导出").count, 2)
    XCTAssertEqual(html.contains("zotero://select/library/items/ABC"), true)
    XCTAssertEqual(html.contains("javascript:"), false)
    XCTAssertEqual(html.contains("<strong>压缩包</strong>"), true)
    XCTAssertEqual(html.contains("title=\"引用标题\""), true)
  }
  func testExportProjectionPreservesLinkLabelsAndSource() throws {
    let link: JSONValue = .object([
      "type": .string("link"),
      "attrs": .object(["href": .string("https://example.com/a"), "future": .bool(true)]),
    ])
    func text(_ value: String, bold: Bool = false) -> JSONValue {
      var node = JSONValue.text(value)
      node["marks"] = .array([link] + (bold ? [.object(["type": .string("bold")])] : []))
      return node
    }
    let source: JSONValue = .object([
      "type": .string("doc"), "future": .bool(true),
      "content": .array([
        .object([
          "type": .string("paragraph"),
          "content": .array([
            .text("前😀 "), text("[甲\\["), text("乙\\]", bold: true), text("](https://example.com/a)"),
            .text(" 后"),
          ]),
        ]),
        .object([
          "type": .string("codeBlock"), "content": .array([text("[甲](https://example.com/a)")]),
        ]),
      ]),
    ])
    let before = try source.encoded()
    let display = DocumentExport.projection(source)
    XCTAssertEqual(display.children[0].children.map { $0["text"].string }.joined(), "前😀 甲[乙] 后")
    XCTAssertEqual(display.children[0].children[2]["marks"].array.last?.type, "bold")
    XCTAssertEqual(display.children[1], source.children[1])
    XCTAssertEqual(display["future"], .bool(true))
    XCTAssertEqual(try source.encoded(), before)
    let html = try DocumentExport.html(source, title: "<标题 & 测试>", image: { _ in nil })
    XCTAssertEqual(html.contains("<title>&lt;标题 &amp; 测试&gt;</title>"), true)
    XCTAssertEqual(html.contains("<strong>乙]</strong>") || html.contains(">乙]</a></strong>"), true)
    XCTAssertEqual(html.contains("<script"), false)
  }
  func testExportAttachmentsAndMissingImagesAreExplicit() throws {
    let doc: JSONValue = .object([
      "type": .string("doc"),
      "content": .array([
        .object([
          "type": .string("image"),
          "attrs": .object(["src": .string("attachments/images/test.png"), "alt": .string("<图片>")]),
        ]),
        .object([
          "type": .string("kangarooAttachment"),
          "attrs": .object(["href": .string("attachments/目录/文件.zip"), "label": .string("压缩包")]),
        ]),
        .object([
          "type": .string("kangarooInlineMath"), "attrs": .object(["latex": .string("x < y")]),
        ]),
      ]),
    ])
    let html = try DocumentExport.html(doc, title: "导出", image: { _ in nil })
    XCTAssertEqual(html.contains("图片未导出"), true)
    XCTAssertEqual(html.contains("附件未导出"), true)
    XCTAssertEqual(html.contains("&lt;图片&gt;"), true)
    XCTAssertEqual(html.contains("x &lt; y"), true)
    XCTAssertEqual(html.contains("href=\"attachments/"), false)
    XCTAssertEqual(html.contains("file://"), false)
  }
}
