import Foundation
import KangarooCore

func runTableClipboardCases(input: URL, output: URL) throws {
  let cases = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: input)).array
  let results = cases.map { item -> JSONValue in
    do {
      let result: JSONValue
      let operation = item["operation"].string
      if operation == "merge" {
        result = try TableEditing.merge(item["table"], rows: item["top"].int...item["bottom"].int,
          columns: item["left"].int...item["right"].int)
      } else if operation == "split" {
        result = try TableEditing.split(item["table"], row: item["top"].int, column: item["left"].int)
      } else if operation == "row" || operation == "column" {
        result = try TableEditing.toggleHeader(item["table"], row: operation == "row")
      } else if operation == "crop" {
        result = try TableClipboard.crop(
          item["table"], rows: item["top"].int..<item["bottom"].int,
          columns: item["left"].int..<item["right"].int)
      } else if item["operation"].string == "tile" {
        result = try TableClipboard.tile(
          item["table"], rows: item["height"].int, columns: item["width"].int)
      } else {
        result = try TableClipboard.insert(
          item["source"], into: item["table"], row: item["top"].int, column: item["left"].int)
      }
      return .object(["table": result])
    } catch { return .object(["error": .string(error.localizedDescription)]) }
  }
  try JSONValue.array(results).encoded().write(to: output)
}
extension BundleStoreTests {
  func testTableClipboardMetadataTSVAndSpanClipping() throws {
    var table = sampleTable()
    table["attrs"]["opaque"] = .string("keep")
    table = try TableEditing.merge(table, rows: 1...2, columns: 1...2)
    let merged = try TableEditing.merge(sampleTable(), rows: 0...1, columns: 0...0)
    let single = try TableClipboard.fromTSV("x")
    let leading = try TableClipboard.insert(single, into: merged, row: 0, column: 0)
    let later = try TableClipboard.insert(single, into: merged, row: 0, column: 0, atDocumentStart: false)
    XCTAssertEqual(try TableGrid(leading).rows, merged.children.count + 1)
    XCTAssertEqual(try TableGrid(later).rows, merged.children.count)
    XCTAssertEqual(later.node(at: [1, 1]), merged.node(at: [1, 0]))
    let crop = try TableClipboard.crop(table, rows: 1..<3, columns: 1..<3)
    XCTAssertEqual(crop["attrs"], table["attrs"])
    XCTAssertEqual(crop.children[0].children[0], table.node(at: [1, 1]))
    let tiled = try TableClipboard.tile(crop, rows: 3, columns: 3)
    XCTAssertEqual(try TableGrid(tiled).rows, 3)
    XCTAssertEqual(try TableGrid(tiled).columns, 3)
    let strings = "\"多行\n中文\"\t\"quote\"\" and tab\t\"\n尾行\t"
    let parsed = try TableClipboard.fromTSV(strings)
    let projected = try TableClipboard.plainText(parsed)
    if projected != strings {
      throw BundleFailure(
        "TSV mismatch: \(projected.debugDescription) != \(strings.debugDescription)")
    }
    XCTAssertEqual(try TableGrid(TableClipboard.fromTSV("a\tb\n")).rows, 1)
    XCTAssertThrowsError(try TableClipboard.crop(table, rows: -1..<2, columns: 0..<2))
  }
}
