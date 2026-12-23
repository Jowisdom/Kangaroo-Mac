import Foundation
import KangarooCore

func runHTMLCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: input)).array
  let results = cases.map { item -> JSONValue in
    do {
      let slice: DocumentSlice
      if item["html"] != .null {
        slice = try HTMLClipboard.parse(item["html"].string)
      } else {
        slice = DocumentSlice(content: item["content"].array)
      }
      return .object([
        "content": .array(slice.content), "html": .string(try HTMLClipboard.render(slice)),
        "openStart": .number(Decimal(slice.openStart)), "openEnd": .number(Decimal(slice.openEnd)),
      ])
    } catch { return .object(["error": .string(error.localizedDescription)]) }
  }
  try JSONValue.array(results).encoded().write(to: output)
}
extension BundleStoreTests {
  func testHTMLFormattingListsTablesAndUnicode() throws {
    let invalid = try HTMLClipboard.parse("<p style='color:rgb(nan%,0%,0%)'>invalid</p>")
    XCTAssertEqual(invalid.content.first?.children.first?["marks"].array.isEmpty, true)
    _ = try HTMLClipboard.parse("<p style='color:rgb(1e200%,0%,0%)'>large</p>")
    let slice = try HTMLClipboard.parse(
      "<h2>标题 &amp; emoji 👩🏽‍💻</h2><p>A <b>bold <i>both</i></b> <span style='color:rgb(255,0,128)'>pink</span><mark>hi</mark><br>end</p><ol start='4'><li>one<ul><li>nested</li></ul></li><li>two</li></ol><pre><code class='language-swift'>a\n b\n</code></pre><table><tr><th colspan='2'>title</th></tr><tr><td>A<td>B</table>"
    )
    XCTAssertEqual(slice.content[0]["attrs"]["level"].int, 2)
    XCTAssertEqual(DocumentModel.plainText([slice.content[0]]), "标题 & emoji 👩🏽‍💻")
    XCTAssertEqual(slice.content[2]["attrs"]["start"].int, 4)
    XCTAssertEqual(slice.content[2].children[0].children[1].type, "bulletList")
    XCTAssertEqual(slice.content[3].children[0]["text"].string, "a\n b\n")
    XCTAssertEqual(try TableGrid(slice.content[4]).columns, 2)
    let html = try HTMLClipboard.render(slice)
    let reopened = try HTMLClipboard.parse(html)
    XCTAssertEqual(reopened.content, slice.content)
  }
  func testHTMLWordListsAndClassStyles() throws {
    let html = """
      <html><head><style>.emphasis {font-weight:700;color:#123456} @list l0:level1 {mso-level-number-format:decimal;} @list l0:level2 {mso-level-number-format:bullet;}</style></head><body>
      <p class="MsoListParagraph" style="mso-list:l0 level1 lfo1"><span style="mso-list:Ignore">3. </span><span class="emphasis">One</span></p>
      <p style="mso-list:l0 level2 lfo1"><span style="mso-list:Ignore">• </span>Nested</p>
      <p style="mso-list:l0 level1 lfo1"><span style="mso-list:Ignore">4. </span>Two</p><p>End</p>
      </body></html>
      """
    let content = try HTMLClipboard.parse(html).content
    guard content.count == 2, content[0].children.first?.children.count == 2 else {
      throw BundleFailure("Word list structure: \(content)")
    }
    XCTAssertEqual(content.count, 2)
    XCTAssertEqual(content[0].type, "orderedList")
    XCTAssertEqual(content[0]["attrs"]["start"].int, 3)
    XCTAssertEqual(content[0].children.count, 2)
    XCTAssertEqual(content[0].children[0].children[1].type, "bulletList")
    XCTAssertEqual(DocumentModel.plainText([content[0]]), "One\nNested\nTwo")
    XCTAssertEqual(
      content[0].children[0].children[0].children[0]["marks"].array.map(\.type),
      ["bold", "textColor"])
  }
  func testHTMLClipboardHeaderTasksMathAndBaseURL() throws {
    let html =
      "<html><head><style>.special {color:#123456} p {color:red}</style><base href='https://example.com/docs/'></head><body><p class='special'><a href='next'>链接</a><span data-kangaroo-math='inline' data-latex='x^2' data-delimiter='dollar'>x²</span></p><ul data-type='taskList'><li data-type='taskItem' data-checked='true'><p>Done</p></li></ul><div data-kangaroo-math='block' data-latex='a+b' data-delimiter='bracket'></div><img src='figure.png' style='width:230px'></body></html>"
    var header = "Version:1.0\r\nStartHTML:0000000000\r\nSourceURL:https://example.com/original\r\n"
    header = header.replacingOccurrences(
      of: "0000000000", with: String(format: "%010d", header.utf8.count))
    let slice = try HTMLClipboard.parse(header + html)
    XCTAssertEqual(
      slice.content[0].children[0]["marks"].array.first(where: { $0.type == "textColor" })?[
        "attrs"]["color"].string, "#123456")
    XCTAssertEqual(
      slice.content[0].children[0]["marks"].array.first(where: { $0.type == "link" })?["attrs"][
        "href"
      ].string, "https://example.com/docs/next")
    XCTAssertEqual(slice.content[0].children[1]["attrs"]["latex"].string, "x^2")
    XCTAssertEqual(slice.content[1].children[0]["attrs"]["checked"].bool, true)
    XCTAssertEqual(slice.content[2]["attrs"]["latex"].string, "a+b")
    XCTAssertEqual(slice.content[3]["attrs"]["src"].string, "https://example.com/docs/figure.png")
    XCTAssertEqual(slice.content[3]["attrs"]["width"].int, 230)
    let again = try HTMLClipboard.parse(HTMLClipboard.render(slice))
    XCTAssertEqual(again.content[1].children[0]["attrs"]["checked"].bool, true)
    XCTAssertEqual(again.content[2], slice.content[2])
  }
  func testOfficeEquationsAndEmbeddedPicture() throws {
    let html = """
      <p>前<m:oMath><m:sSup><m:e><m:r><m:t>x</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:oMath>后</p>
      <m:oMathPara><m:oMath><m:f><m:num><m:t>a</m:t></m:num><m:den><m:rad><m:e><m:t>b</m:t></m:e></m:rad></m:den></m:f></m:oMath></m:oMathPara>
      <v:shape><v:imagedata src="https://example.com/figure.png" o:title="图片"/></v:shape>
      """
    let nodes = try HTMLClipboard.parse(html).content
    XCTAssertEqual(nodes.map(\.type), ["paragraph", "kangarooBlockMath", "image"])
    XCTAssertEqual(nodes.first?.node(at: [1])["attrs"]["latex"].string, "{x}^{2}")
    XCTAssertEqual(nodes.first { $0.type == "kangarooBlockMath" }?["attrs"]["latex"].string, "\\frac{a}{\\sqrt{b}}")
    XCTAssertEqual(nodes.last?["attrs"]["src"].string, "https://example.com/figure.png")
  }

  func testHTMLSpreadsheetWidthsAndListRestart() throws {
    let table = try HTMLClipboard.parse(
      "<table><tr><td style='width:72pt;text-align:right;background-color:#e0ffff'>Cell</td><td width='80'>Second</td></tr></table>"
    ).content[0]
    XCTAssertEqual(try TableGrid(table).columnWidths, [96, 80])
    XCTAssertEqual(table.node(at: [0, 0, 0, 0])["marks"].array.isEmpty, true)
    let roundtrip = try HTMLClipboard.parse(HTMLClipboard.render(DocumentSlice(content: [table])))
      .content[0]
    XCTAssertEqual(roundtrip, table)
    let lists = try HTMLClipboard.parse(
      "<p style='mso-list:l0 level1 lfo1'><span style='mso-list:Ignore'>1. </span>First</p><p style='mso-list:l1 level1 lfo2'><span style='mso-list:Ignore'>1. </span>Restart</p>"
    ).content
    XCTAssertEqual(lists.count, 2)
    XCTAssertEqual(lists.map { $0["attrs"]["start"].int }, [1, 1])
  }
  func testHTMLDoesNotExecuteOrExpandExternalContent() throws {
    let secret = root.appendingPathComponent("secret.txt")
    try Data("PRIVATE-CONTENT".utf8).write(to: secret)
    let html =
      "<!DOCTYPE html [<!ENTITY xxe SYSTEM '\(secret.absoluteString)'>]><html><head><style>p {color:blue}</style></head><body><script>bad()</script><iframe src='\(secret.absoluteString)'></iframe><p><a href='javascript:bad()'>Safe</a> &xxe;</p></body></html>"
    let parsed = try HTMLClipboard.parse(html)
    XCTAssertEqual(DocumentModel.plainText(parsed.content).contains("PRIVATE-CONTENT"), false)
    XCTAssertEqual(try HTMLClipboard.render(parsed).contains("javascript:"), false)
    XCTAssertEqual(try HTMLClipboard.render(parsed).contains("<script"), false)
    XCTAssertThrowsError(try HTMLClipboard.parse("<script>nothing</script>"))
  }
}
