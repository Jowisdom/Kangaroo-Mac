import Foundation

/// Commands exposed by the existing table toolbar, without a browser runtime.
public enum TableToolbarEditing {
  public static func layout(
    _ table: JSONValue, action: String, column: Int,
    renderedWidths: [Int], value: Int? = nil
  ) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard renderedWidths.count == grid.columns, (0..<grid.columns).contains(column) else {
      throw BundleFailure("表格选区已失效。")
    }
    if action == "reset" {
      var result = table
      result["attrs"]["layoutMode"] = .string("auto")
      for cell in grid.cells {
        var node = cell.node
        node["attrs"]["colwidth"] = .null
        result.replace(at: [cell.row, cell.childIndex], with: node)
      }
      return result
    }
    var widths = renderedWidths
    var fixed = table["attrs"]["layoutMode"].string == "fixed"
    switch action {
    case "fit": fixed = false
    case "equal": widths = TableLayout.fit(widths.map { _ in 1 }, to: Double(widths.reduce(0, +)))
    case "columnWidth":
      guard let value, (60...10_000).contains(value) else {
        throw BundleFailure("请输入 60–10000 之间的整数。")
      }
      widths[column] = value
      fixed = true
    default: throw BundleFailure("未知的表格布局操作。")
    }
    return try TableLayout.applying(widths, to: table, fixed: fixed)
  }

  public static func align(_ table: JSONValue, columns: ClosedRange<Int>, alignment: String) throws
    -> JSONValue
  {
    let grid = try TableGrid(table)
    guard ["left", "center", "right"].contains(alignment), columns.lowerBound >= 0,
      columns.upperBound < grid.columns
    else { throw BundleFailure("表格对齐选区无效。") }
    var result = table
    for cell in grid.cells
    where cell.column <= columns.upperBound && cell.column + cell.columnSpan > columns.lowerBound {
      var node = cell.node
      node["attrs"]["align"] = .string(alignment)
      // This native/HTML compatibility attribute must not override an explicit command.
      if node["attrs"]["textAlign"] != .null { node["attrs"]["textAlign"] = .string(alignment) }
      result.replace(at: [cell.row, cell.childIndex], with: node)
    }
    return result
  }

  public static func insert(_ document: JSONValue, at position: Int, rows: Int, columns: Int) throws
    -> FittedDocumentEdit
  {
    guard (1...100).contains(rows), (1...30).contains(columns) else {
      throw BundleFailure("请输入 1–100 行、1–30 列的整数。")
    }
    let point = try DocumentModel.resolve(document, position)
    guard !point.frames.contains(where: { ["table", "codeBlock"].contains($0.node.type) }) else {
      throw BundleFailure("当前位置不能插入表格。")
    }
    let table: JSONValue = .object([
      "type": .string("table"), "attrs": .object(["layoutMode": .string("auto")]),
      "content": .array(
        (0..<rows).map { row in
          .object([
            "type": .string("tableRow"),
            "content": .array(
              (0..<columns).map { _ in
                .object([
                  "type": .string(row == 0 ? "tableHeader" : "tableCell"),
                  "attrs": .object([
                    "colspan": .number(1), "rowspan": .number(1), "colwidth": .null, "align": .null,
                  ]),
                  "content": .array([.paragraph()]),
                ])
              }),
          ])
        }),
    ])
    var insertion = position
    if DocumentModel.contentSize(point.node(point.depth)) > 0 {
      func accepts(_ depth: Int, _ index: Int) -> Bool {
        let parent = point.node(depth)
        let content =
          Array(parent.children.prefix(index)) + [table] + Array(parent.children.dropFirst(index))
        return ContentMatch(type: parent.type).match(content)?.validEnd == true
      }
      if !accepts(point.depth, point.index(point.depth)), point.depth > 0 {
        if point.parentOffset == 0 {
          for depth in (0..<point.depth).reversed() {
            let index = point.index(depth)
            if accepts(depth, index) {
              insertion = point.start(depth + 1) - 1
              break
            }
            if index > 0 { break }
          }
        } else if point.parentOffset == DocumentModel.contentSize(point.node(point.depth)) {
          for depth in (0..<point.depth).reversed() {
            let index = point.index(depth) + 1
            if accepts(depth, index) {
              insertion =
                point.start(depth + 1) + DocumentModel.contentSize(point.node(depth + 1)) + 1
              break
            }
            if index < point.node(depth).children.count { break }
          }
        }
      }
    }
    var edited = try DocumentModel.replaceRange(
      document, from: insertion, to: insertion, with: DocumentSlice(content: [table])
    ).document
    let near = min(DocumentModel.contentSize(edited), position + 1)
    let blocks = DocumentModel.textBlocks(in: edited)
    let caret =
      blocks.first(where: { $0.start + $0.length >= near }).map { max($0.start, near) }
      ?? blocks.last.map { $0.start + $0.length } ?? 0
    let target = try DocumentModel.resolve(edited, caret)
    if let depth = target.frames.indices.last(where: { target.node($0).type == "table" }), depth > 0
    {
      let parentPath = Array(target.frames.prefix(depth - 1).map(\.index))
      let index = target.index(depth - 1)
      var parent = edited.node(at: parentPath)
      if index == parent.children.count - 1 {
        parent["content"] = .array(parent.children + [.paragraph()])
        edited.replace(at: parentPath, with: parent)
      }
    }
    return FittedDocumentEdit(document: edited, caret: caret)
  }
}
