import Foundation

/// Rectangular table operations keep spans and opaque cell/row attributes intact.
public enum TableClipboard {
  public static func crop(_ table: JSONValue, rows: Range<Int>, columns: Range<Int>) throws
    -> JSONValue
  {
    let grid = try TableGrid(table)
    guard !rows.isEmpty, !columns.isEmpty, rows.lowerBound >= 0, columns.lowerBound >= 0,
      rows.upperBound <= grid.rows, columns.upperBound <= grid.columns
    else { throw BundleFailure("表格选区无效。") }
    var cells: [TableGrid.Cell] = []
    for cell in grid.cells {
      let top = max(rows.lowerBound, cell.row)
      let bottom = min(rows.upperBound, cell.row + cell.rowSpan)
      let left = max(columns.lowerBound, cell.column)
      let right = min(columns.upperBound, cell.column + cell.columnSpan)
      guard top < bottom, left < right else { continue }
      var part = fragment(cell, rows: top..<bottom, columns: left..<right)
      part.row -= rows.lowerBound
      part.column -= columns.lowerBound
      cells.append(part)
    }
    return try rebuild(table, rows: Array(table.children[rows]), cells: cells)
  }
  private static func fragment(_ cell: TableGrid.Cell, rows: Range<Int>, columns: Range<Int>)
    -> TableGrid.Cell
  {
    var result = cell
    result.node["attrs"]["rowspan"] = .number(Decimal(rows.count))
    result.node["attrs"]["colspan"] = .number(Decimal(columns.count))
    if !cell.node["attrs"]["colwidth"].array.isEmpty {
      let widths = cell.node["attrs"]["colwidth"].array
      result.node["attrs"]["colwidth"] = .array(
        columns.map { index in
          let offset = index - cell.column
          return widths.indices.contains(offset) ? widths[offset] : .number(0)
        })
    }
    if rows.lowerBound != cell.row || columns.lowerBound != cell.column {
      result.node["content"] = .array([.paragraph()])
    }
    result.row = rows.lowerBound
    result.column = columns.lowerBound
    return result
  }
  private static func rebuild(_ table: JSONValue, rows: [JSONValue], cells: [TableGrid.Cell]) throws
    -> JSONValue
  {
    var result = table
    let byRow = Dictionary(grouping: cells, by: \.row)
    result["content"] = .array(
      rows.enumerated().map { index, source in
        var row = source
        row["content"] = .array(
          (byRow[index] ?? []).sorted { $0.column < $1.column }.map(\.node))
        return row
      })
    _ = try TableGrid(result)
    return result
  }
  /// Repeat a copied rectangle over the selection; clip spans at its outer edges.
  public static func tile(_ table: JSONValue, rows: Int, columns: Int) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard rows > 0, columns > 0, rows <= 10_000, columns <= 10_000, rows * columns <= 1_000_000
    else { throw BundleFailure("粘贴表格尺寸过大。") }
    var cells: [TableGrid.Cell] = []
    // Clip the spans of the repeating pattern without rebuilding a grid for
    // every tile. v3 retains the original width vector on the final partial cell.
    for r in stride(from: 0, to: rows, by: grid.rows) {
      for c in stride(from: 0, to: columns, by: grid.columns) {
        for original in grid.cells where original.row + r < rows && original.column + c < columns {
          var cell = original
          cell.row += r
          cell.column += c
          cell.node["attrs"]["rowspan"] = .number(Decimal(min(original.rowSpan, rows - cell.row)))
          cell.node["attrs"]["colspan"] = .number(Decimal(min(original.columnSpan, columns - cell.column)))
          cells.append(cell)
        }
      }
    }
    return try rebuild(table, rows: (0..<rows).map { table.children[$0 % grid.rows] }, cells: cells)
  }
  /// Match the existing editor's grow → split boundary spans → replace rectangle order.
  public static func insert(_ source: JSONValue, into table: JSONValue, row: Int, column: Int, atDocumentStart: Bool = true)
    throws -> JSONValue
  {
    let sourceGrid = try TableGrid(source)
    let grid = try TableGrid(table)
    guard row >= 0, row < grid.rows, column >= 0, column < grid.columns else {
      throw BundleFailure("粘贴位置已不存在。")
    }
    let bottom = row + sourceGrid.rows
    let right = column + sourceGrid.columns
    let height = max(grid.rows, bottom)
    let width = max(grid.columns, right)
    guard height <= 10_000, width <= 10_000, height * width <= 1_000_000 else {
      throw BundleFailure("粘贴表格尺寸过大。")
    }
    var cells = grid.cells
    func empty(_ type: String, _ r: Int, _ c: Int) -> TableGrid.Cell {
      .init(
        node: .object([
          "type": .string(type),
          "attrs": .object(["rowspan": .number(1), "colspan": .number(1), "colwidth": .null]),
          "content": .array([.paragraph()]),
        ]), row: r, column: c, childIndex: 0)
    }
    for r in 0..<grid.rows {
      for c in grid.columns..<width {
        cells.append(
          empty(
            table.children[r].children.last?.type == "tableHeader" ? "tableHeader" : "tableCell", r,
            c))
      }
    }
    for r in grid.rows..<height {
      for c in 0..<width {
        cells.append(
          empty(
            c < grid.columns ? grid.cell(row: grid.rows - 1, column: c)!.node.type : "tableCell", r,
            c))
      }
    }
    // Only split spans intersecting the insertion rectangle. The original content
    // stays in the top/left fragment, as in ProseMirror's isolate operations.
    for boundary in [row, bottom] {
      cells = cells.flatMap { cell -> [TableGrid.Cell] in
        guard cell.row < boundary, cell.row + cell.rowSpan > boundary,
          cell.column < right, cell.column + cell.columnSpan > column
        else { return [cell] }
        return [
          fragment(
            cell, rows: cell.row..<boundary, columns: cell.column..<cell.column + cell.columnSpan),
          fragment(
            cell, rows: boundary..<cell.row + cell.rowSpan,
            columns: cell.column..<cell.column + cell.columnSpan),
        ]
      }
    }
    for boundary in [column, right] {
      cells = cells.flatMap { cell -> [TableGrid.Cell] in
        guard cell.column < boundary, cell.column + cell.columnSpan > boundary,
          cell.row < bottom, cell.row + cell.rowSpan > row
        else { return [cell] }
        return [
          fragment(cell, rows: cell.row..<cell.row + cell.rowSpan, columns: cell.column..<boundary),
          fragment(
            cell, rows: cell.row..<cell.row + cell.rowSpan,
            columns: boundary..<cell.column + cell.columnSpan),
        ]
      }
    }
    cells.removeAll { $0.row >= row && $0.row < bottom && $0.column >= column && $0.column < right }
    cells += sourceGrid.cells.map { source in
      var cell = source
      cell.row += row
      cell.column += column
      return cell
    }
    var rows =
      table.children
      + (grid.rows..<height).map { _ in JSONValue.object(["type": .string("tableRow")]) }
    // In a leading table, ProseMirror inserts a continuation at the row
    // boundary when the first column spans the lower edge. fixTables fills
    // missing cells at the end of that row and the start of the following row.
    // For later tables the old position can fall inside unrelated text.
    if atDocumentStart, bottom < grid.rows,
      let owner = grid.cell(row: bottom, column: 0), owner.row < bottom,
      owner.columnSpan > column, owner.row + owner.rowSpan == bottom + 1,
      !grid.cells.contains(where: { $0.column > 0 && $0.row < bottom && $0.row + $0.rowSpan > bottom })
    {
      guard height < 10000, (height + 1) * width <= 1_000_000 else {
        throw BundleFailure("粘贴表格尺寸过大。")
      }
      let split = owner.columnSpan
      let nextType = cells.first(where: { $0.row == bottom && $0.column == split })?.node.type ?? "tableCell"
      for i in cells.indices where cells[i].row > bottom || (cells[i].row == bottom && cells[i].column > 0) {
        cells[i].row += 1
      }
      rows.insert(.object(["type": .string("tableRow")]), at: bottom)
      for c in split..<width { cells.append(empty(owner.node.type, bottom, c)) }
      for c in 0..<split { cells.append(empty(nextType, bottom + 1, c)) }
    }
    return try normalizeWidths(rebuild(table, rows: rows, cells: cells))
  }
  public static func transformCells(
    _ table: JSONValue, rows: ClosedRange<Int>, columns: ClosedRange<Int>,
    transform: (JSONValue) throws -> JSONValue
  ) throws -> JSONValue {
    let grid = try TableGrid(table)
    guard rows.lowerBound >= 0, columns.lowerBound >= 0, rows.upperBound < grid.rows,
      columns.upperBound < grid.columns
    else { throw BundleFailure("表格选区无效。") }
    var result = table
    for cell in grid.cells
    where cell.row <= rows.upperBound && cell.row + cell.rowSpan > rows.lowerBound
      && cell.column <= columns.upperBound && cell.column + cell.columnSpan > columns.lowerBound
    {
      result.replace(at: [cell.row, cell.childIndex], with: try transform(cell.node))
    }
    return result
  }
  public static func plainText(_ table: JSONValue) throws -> String {
    let grid = try TableGrid(table)
    return (0..<grid.rows).map { r in
      (0..<grid.columns).map { c in
        let cell = grid.cell(row: r, column: c)!
        guard cell.row == r && cell.column == c else { return "" }
        let value = DocumentModel.plainText(cell.node.children)
        return value.contains(where: { ["\t", "\r", "\n", "\""].contains(String($0)) })
          ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
      }.joined(separator: "\t")
    }.joined(separator: "\n")
  }
}

extension TableClipboard {
  public static func fromTSV(_ text: String) throws -> JSONValue {
    let characters = Array(
      text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var index = 0
    while index < characters.count {
      let ch = characters[index]
      if quoted {
        if ch == "\"" {
          if index + 1 < characters.count && characters[index + 1] == "\"" {
            field.append("\"")
            index += 1
          } else {
            quoted = false
          }
        } else {
          field.append(ch)
        }
      } else if ch == "\"", field.isEmpty {
        quoted = true
      } else if ch == "\t" {
        row.append(field)
        field = ""
      } else if ch == "\n" {
        row.append(field)
        rows.append(row)
        row = []
        field = ""
      } else {
        field.append(ch)
      }
      index += 1
    }
    if !field.isEmpty || !row.isEmpty || rows.isEmpty || characters.last != "\n" {
      row.append(field)
      rows.append(row)
    }
    let columns = rows.map(\.count).max() ?? 1
    guard rows.count <= 10_000, columns <= 10_000, rows.count * columns <= 1_000_000 else {
      throw BundleFailure("粘贴表格尺寸过大。")
    }
    return .object([
      "type": .string("table"),
      "content": .array(
        rows.map { row in
          .object([
            "type": .string("tableRow"),
            "content": .array(
              (0..<columns).map { c in
                .object([
                  "type": .string("tableCell"),
                  "attrs": .object([
                    "colspan": .number(1), "rowspan": .number(1), "colwidth": .null,
                  ]),
                  "content": .array(
                    (row.indices.contains(c) ? row[c] : "").components(separatedBy: "\n").map {
                      .paragraph($0)
                    }),
                ])
              }),
          ])
        }),
    ])
  }
}

extension TableClipboard {
  static func normalizeWidths(_ table: JSONValue) throws -> JSONValue {
    let grid = try TableGrid(table)
    var widths = [Int](repeating: 0, count: grid.columns)
    var counts = widths
    for cell in grid.cells {
      for _ in 0..<cell.rowSpan {
        for (offset, value) in cell.node["attrs"]["colwidth"].array.prefix(cell.columnSpan)
          .enumerated() where value.int > 0
        {
          let column = cell.column + offset
          if widths[column] == 0 || (widths[column] != value.int && counts[column] == 1) {
            widths[column] = value.int
            counts[column] = 1
          } else if widths[column] == value.int {
            counts[column] += 1
          }
        }
      }
    }
    var result = table
    for cell in grid.cells {
      var node = cell.node
      var values = (0..<cell.columnSpan).map { offset in
        let prior = cell.node["attrs"]["colwidth"].array
        return prior.indices.contains(offset) ? prior[offset] : .number(0)
      }
      var changed = false
      for offset in 0..<cell.columnSpan
      where widths[cell.column + offset] > 0 && values[offset].int != widths[cell.column + offset] {
        values[offset] = .number(Decimal(widths[cell.column + offset]))
        changed = true
      }
      if changed {
        node["attrs"]["colwidth"] = .array(values)
        result.replace(at: [cell.row, cell.childIndex], with: node)
      }
    }
    return result
  }
}
