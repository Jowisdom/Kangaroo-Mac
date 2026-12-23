import Foundation

/// Maps ProseMirror row/column spans to a rectangular grid without changing source JSON.
public struct TableGrid {
  public struct Cell {
    public var node: JSONValue
    public var row: Int
    public var column: Int
    public let childIndex: Int
    public var rowSpan: Int { max(1, node["attrs"]["rowspan"].int) }
    public var columnSpan: Int { max(1, node["attrs"]["colspan"].int) }
    public func covers(row: Int, column: Int) -> Bool {
      (self.row..<self.row + rowSpan).contains(row)
        && (self.column..<self.column + columnSpan).contains(column)
    }
  }
  public let table: JSONValue
  public let rows: Int
  public let columns: Int
  public let cells: [Cell]
  private let slots: [[Int]]

  public init(_ table: JSONValue) throws {
    guard table.type == "table", !table.children.isEmpty, table.children.count <= 10_000 else {
      throw BundleFailure("表格结构无效。")
    }
    let height = table.children.count
    var map = Array(repeating: [Int: Int](), count: height)
    var placed: [Cell] = []
    var width = 0
    for (r, row) in table.children.enumerated() {
      guard row.type == "tableRow" else { throw BundleFailure("表格包含无效的行。") }
      var c = 0
      for (index, node) in row.children.enumerated() {
        guard ["tableCell", "tableHeader"].contains(node.type) else {
          throw BundleFailure("表格包含无效的单元格。")
        }
        let rs = node["attrs"]["rowspan"] == .null ? 1 : node["attrs"]["rowspan"].int
        let cs = node["attrs"]["colspan"] == .null ? 1 : node["attrs"]["colspan"].int
        guard rs > 0, cs > 0, rs <= height - r, cs <= 10_000 else {
          throw BundleFailure("单元格跨度超出表格。")
        }
        while map[r][c] != nil { c += 1 }
        guard c + cs <= 10_000, (c + cs) * height <= 1_000_000 else {
          throw BundleFailure("表格尺寸过大。")
        }
        let cell = Cell(node: node, row: r, column: c, childIndex: index)
        for rr in r..<r + rs {
          for cc in c..<c + cs {
            guard map[rr][cc] == nil else { throw BundleFailure("表格单元格存在重叠。") }
            map[rr][cc] = placed.count
          }
        }
        placed.append(cell)
        c += cs
        width = max(width, c)
      }
    }
    guard width > 0, map.allSatisfy({ $0.count == width }) else {
      throw BundleFailure("表格存在缺失单元格。")
    }
    self.table = table
    rows = height
    columns = width
    cells = placed
    slots = map.map { row in (0..<width).map { row[$0]! } }
  }

  public func cell(row: Int, column: Int) -> Cell? {
    guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
    return cells[slots[row][column]]
  }

  public var columnWidths: [Int] { TableLayout.storedWidths(self) }

}

public enum TableEditing {
  private static func emptyCell(like source: JSONValue, width: Int? = nil) -> JSONValue {
    var attrs: [String: JSONValue] = ["colspan": .number(1), "rowspan": .number(1)]
    for key in ["align", "textAlign", "backgroundColor", "verticalAlign"] where source["attrs"][key] != .null
    { attrs[key] = source["attrs"][key] }
    if let width { attrs["colwidth"] = .array([.number(Decimal(width))]) }
    return .object([
      "type": .string(source.type == "tableHeader" ? "tableHeader" : "tableCell"),
      "attrs": .object(attrs), "content": .array([.paragraph()]),
    ])
  }
  public static func create(rows: Int = 3, columns: Int = 3) -> JSONValue {
    .object([
      "type": .string("table"),
      "content": .array(
        (0..<max(1, min(100, rows))).map { row in
          .object([
            "type": .string("tableRow"),
            "content": .array(
              (0..<max(1, min(100, columns))).map { _ in
                emptyCell(
                  like: .object(["type": .string(row == 0 ? "tableHeader" : "tableCell")]),
                  width: 160)
              }),
          ])
        }),
    ])
  }
  private static func rebuild(_ table: JSONValue, rows: [JSONValue], cells: [TableGrid.Cell]) throws
    -> JSONValue
  {
    var result = table
    let byRow = Dictionary(grouping: cells, by: \.row)
    result["content"] = .array(
      rows.enumerated().map { index, original in
        var row = original
        row["content"] = .array(
          (byRow[index] ?? []).sorted { $0.column < $1.column }.map(\.node))
        return row
      })
    _ = try TableGrid(result)
    return result
  }
  private static func widths(_ cell: TableGrid.Cell) -> [JSONValue] {
    let values = cell.node["attrs"]["colwidth"].array
    return (0..<cell.columnSpan).map { values.indices.contains($0) ? values[$0] : .number(0) }
  }
  public static func insertRow(_ table: JSONValue, at index: Int) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard (0...grid.rows).contains(index) else { throw BundleFailure("插入行位置无效。") }
    var cells = grid.cells
    for i in cells.indices {
      if cells[i].row < index && cells[i].row + cells[i].rowSpan > index {
        cells[i].node["attrs"]["rowspan"] = .number(Decimal(cells[i].rowSpan + 1))
      } else if cells[i].row >= index {
        cells[i].row += 1
      }
    }
    let columnWidths = grid.columnWidths
    for column in 0..<grid.columns
    where !cells.contains(where: { $0.covers(row: index, column: column) }) {
      let neighbor = grid.cell(row: min(index, grid.rows - 1), column: column)!
      cells.append(
        .init(
          node: emptyCell(like: neighbor.node, width: columnWidths[column]), row: index,
          column: column, childIndex: 0))
    }
    var rows = table.children
    rows.insert(.object(["type": .string("tableRow")]), at: index)
    return try rebuild(table, rows: rows, cells: cells)
  }
  public static func insertColumn(_ table: JSONValue, at index: Int) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard (0...grid.columns).contains(index) else { throw BundleFailure("插入列位置无效。") }
    var cells = grid.cells
    for i in cells.indices {
      if cells[i].column < index && cells[i].column + cells[i].columnSpan > index {
        var values = widths(cells[i])
        values.insert(.number(160), at: index - cells[i].column)
        cells[i].node["attrs"]["colspan"] = .number(Decimal(cells[i].columnSpan + 1))
        cells[i].node["attrs"]["colwidth"] = .array(values)
      } else if cells[i].column >= index {
        cells[i].column += 1
      }
    }
    for row in 0..<grid.rows where !cells.contains(where: { $0.covers(row: row, column: index) }) {
      cells.append(
        .init(
          node: emptyCell(
            like: grid.cell(row: row, column: min(index, grid.columns - 1))!.node, width: 160),
          row: row, column: index, childIndex: 0))
    }
    return try rebuild(table, rows: table.children, cells: cells)
  }
  /// nil means the final row/column was deleted; the caller removes the table node.
  public static func deleteRow(_ table: JSONValue, at index: Int) throws -> JSONValue? {
    let grid = try TableGrid(table)
    guard (0..<grid.rows).contains(index) else { throw BundleFailure("删除行位置无效。") }
    if grid.rows == 1 { return nil }
    var cells: [TableGrid.Cell] = []
    for var cell in grid.cells {
      if cell.row == index && cell.rowSpan == 1 { continue }
      if cell.row <= index && cell.row + cell.rowSpan > index {
        cell.node["attrs"]["rowspan"] = .number(Decimal(cell.rowSpan - 1))
      }
      if cell.row > index { cell.row -= 1 }
      cells.append(cell)
    }
    var rows = table.children
    rows.remove(at: index)
    return try rebuild(table, rows: rows, cells: cells)
  }
  public static func deleteColumn(_ table: JSONValue, at index: Int) throws -> JSONValue? {
    let grid = try TableGrid(table)
    guard (0..<grid.columns).contains(index) else { throw BundleFailure("删除列位置无效。") }
    if grid.columns == 1 { return nil }
    var cells: [TableGrid.Cell] = []
    for var cell in grid.cells {
      if cell.column == index && cell.columnSpan == 1 { continue }
      if cell.column <= index && cell.column + cell.columnSpan > index {
        var values = widths(cell)
        values.remove(at: index - cell.column)
        cell.node["attrs"]["colspan"] = .number(Decimal(cell.columnSpan - 1))
        cell.node["attrs"]["colwidth"] = .array(values)
      }
      if cell.column > index { cell.column -= 1 }
      cells.append(cell)
    }
    return try rebuild(table, rows: table.children, cells: cells)
  }
  public static func merge(_ table: JSONValue, rows: ClosedRange<Int>, columns: ClosedRange<Int>)
    throws -> JSONValue
  {
    let grid = try TableGrid(table)
    guard rows.lowerBound >= 0, rows.upperBound < grid.rows, columns.lowerBound >= 0,
      columns.upperBound < grid.columns
    else { throw BundleFailure("合并范围超出表格。") }
    let selected = grid.cells.filter { cell in
      cell.row <= rows.upperBound && cell.row + cell.rowSpan > rows.lowerBound
        && cell.column <= columns.upperBound && cell.column + cell.columnSpan > columns.lowerBound
    }
    guard selected.count > 1 else { return table }
    guard
      selected.allSatisfy({
        rows.contains($0.row) && rows.contains($0.row + $0.rowSpan - 1)
          && columns.contains($0.column) && columns.contains($0.column + $0.columnSpan - 1)
      })
    else { throw BundleFailure("合并范围切断了现有合并单元格。") }
    var anchor = selected[0]
    anchor.node["attrs"]["rowspan"] = .number(Decimal(rows.count))
    anchor.node["attrs"]["colspan"] = .number(Decimal(columns.count))
    if !anchor.node["attrs"]["colwidth"].array.isEmpty {
      let expanded = widths(selected[0]) + Array(repeating: JSONValue.number(0), count: columns.count - selected[0].columnSpan)
      anchor.node["attrs"]["colwidth"] = .array(expanded)
    }
    // ProseMirror treats one empty text block as an empty cell. Keep the
    // original anchor block only if all selected cells are empty.
    let content = selected.flatMap { cell -> [JSONValue] in
      let parts = cell.node.children
      if parts.count == 1 && DocumentModel.isTextBlock(parts[0]) && parts[0].children.isEmpty { return [] }
      return parts
    }
    if !content.isEmpty { anchor.node["content"] = .array(content) }
    let remaining = grid.cells.filter { !rows.contains($0.row) || !columns.contains($0.column) }
    return try TableClipboard.normalizeWidths(rebuild(table, rows: table.children, cells: remaining + [anchor]))
  }

  public static func toggleHeader(_ table: JSONValue, row: Bool) throws -> JSONValue {
    let grid = try TableGrid(table)
    let firstRow = grid.cells.filter { $0.row == 0 }
    let firstColumn = grid.cells.filter { $0.column == 0 }
    let rowEnabled = firstRow.allSatisfy { $0.node.type == "tableHeader" }
    let columnEnabled = firstColumn.allSatisfy { $0.node.type == "tableHeader" }
    let enable = !(row ? rowEnabled : columnEnabled)
    var updated = table
    for cell in row ? firstRow : firstColumn {
      if row ? (columnEnabled && cell.column == 0) : (rowEnabled && cell.row == 0) { continue }
      var node = cell.node
      node["type"] = .string(enable ? "tableHeader" : "tableCell")
      updated.replace(at: [cell.row, cell.childIndex], with: node)
    }
    return updated
  }

  public static func split(_ table: JSONValue, row: Int, column: Int) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard let anchor = grid.cell(row: row, column: column) else { throw BundleFailure("拆分位置无效。") }
    if anchor.rowSpan == 1 && anchor.columnSpan == 1 { return table }
    var cells = grid.cells.filter { !($0.row == anchor.row && $0.column == anchor.column) }
    let values = widths(anchor)
    for r in anchor.row..<anchor.row + anchor.rowSpan {
      for c in anchor.column..<anchor.column + anchor.columnSpan {
        let width = values[c - anchor.column]
        var node = r == anchor.row && c == anchor.column ? anchor.node : emptyCell(like: anchor.node)
        node["attrs"]["colspan"] = .number(1)
        node["attrs"]["rowspan"] = .number(1)
        node["attrs"]["colwidth"] = width.int > 0 ? .array([width]) : .null
        cells.append(.init(node: node, row: r, column: c, childIndex: 0))
      }
    }
    return try rebuild(table, rows: table.children, cells: cells)
  }
  public static func resizeColumn(_ table: JSONValue, column: Int, width: Int) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard (0..<grid.columns).contains(column),
      (TableLayout.minimumWidth...TableLayout.maximumWidth).contains(width)
    else {
      throw BundleFailure("列宽超出有效范围。")
    }
    var cells = grid.cells
    for i in cells.indices
    where (cells[i].column..<cells[i].column + cells[i].columnSpan).contains(column) {
      var values = widths(cells[i])
      values[column - cells[i].column] = .number(Decimal(width))
      cells[i].node["attrs"]["colwidth"] = .array(values)
    }
    return try rebuild(table, rows: table.children, cells: cells)
  }
}
