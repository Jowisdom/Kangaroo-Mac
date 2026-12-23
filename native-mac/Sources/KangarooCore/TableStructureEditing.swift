// Table structure and selection mapping follow prosemirror-tables (MIT).
// See ThirdParty/ProseMirror-Tables-LICENSE; no JavaScript is used at runtime.
import Foundation

public enum TableStructureEditing {
  public struct Edit {
    public let document: JSONValue
    public let selection: JSONValue
    public let accepted: Bool
  }
  public static func selectedCells(_ document: JSONValue, selection: JSONValue) throws
    -> (path: [Int], grid: TableGrid, anchor: TableGrid.Cell, head: TableGrid.Cell)?
  {
    guard selection["type"].string == "cell",
      let value = try context(document, Selection(selection))
    else { return nil }
    return (value.path, value.grid, value.anchor, value.head)
  }
  public static func selectedNodePath(_ document: JSONValue, at position: Int) throws -> [Int] {
    try DocumentModel.resolve(document, position).frames.map(\.index)
  }
  struct Selection {
    var type: String
    var anchor: Int
    var head: Int
    init(_ json: JSONValue) {
      type = json["type"].string
      anchor = json["anchor"].int
      head = json["head"] == .null ? anchor : json["head"].int
    }
    init(_ type: String = "text", _ anchor: Int, _ head: Int? = nil) {
      self.type = type
      self.anchor = anchor
      self.head = head ?? anchor
    }
    var json: JSONValue {
      var value: JSONValue = .object(["type": .string(type)])
      if type != "all" { value["anchor"] = .number(Decimal(anchor)) }
      if ["text", "cell"].contains(type) { value["head"] = .number(Decimal(head)) }
      return value
    }
  }
  struct Context {
    let path: [Int]
    let start: Int
    let grid: TableGrid
    let anchor: TableGrid.Cell
    let head: TableGrid.Cell
    var top: Int { min(anchor.row, head.row) }
    var bottom: Int { max(anchor.row + anchor.rowSpan, head.row + head.rowSpan) }
    var left: Int { min(anchor.column, head.column) }
    var right: Int { max(anchor.column + anchor.columnSpan, head.column + head.columnSpan) }
  }
  static func context(_ document: JSONValue, _ selection: Selection) throws -> Context? {
    let position = try DocumentModel.resolve(document, selection.head)
    guard let depth = position.frames.indices.last(where: { position.node($0).type == "table" }),
      position.frames.count > depth + 1
    else { return nil }
    let path = position.frames.prefix(depth).map(\.index)
    let table = document.node(at: path)
    let grid = try TableGrid(table)
    let row = position.index(depth)
    let child = position.index(depth + 1)
    guard let head = grid.cells.first(where: { $0.row == row && $0.childIndex == child }) else {
      return nil
    }
    var anchor = head
    if selection.type == "cell" {
      guard let found = try cellAt(document, selection.anchor), found.path == path else {
        return nil
      }
      anchor = found.cell
    }
    return Context(path: path, start: position.start(depth), grid: grid, anchor: anchor, head: head)
  }
  static func cellAt(_ document: JSONValue, _ point: Int) throws -> (
    path: [Int], cell: TableGrid.Cell
  )? {
    let position = try DocumentModel.resolve(document, point)
    guard position.node(position.depth).type == "tableRow", position.depth > 0,
      position.node(position.depth - 1).type == "table"
    else { return nil }
    let grid = try TableGrid(position.node(position.depth - 1))
    let row = position.index(position.depth - 1)
    let child = position.index(position.depth)
    guard let cell = grid.cells.first(where: { $0.row == row && $0.childIndex == child }) else {
      return nil
    }
    return (position.frames.prefix(position.depth - 1).map(\.index), cell)
  }
  static func cellPosition(_ context: Context, _ cell: TableGrid.Cell) -> Int {
    context.start + DocumentModel.size(Array(context.grid.table.children.prefix(cell.row))) + 1
      + DocumentModel.size(
        Array(context.grid.table.children[cell.row].children.prefix(cell.childIndex)))
  }
  static func positionAt(_ context: Context, row: Int, column: Int) -> Int {
    if let cell = context.grid.cells.first(where: {
      $0.row == row && $0.column + $0.columnSpan > column
    }) {
      return cellPosition(context, cell)
    }
    return context.start + DocumentModel.size(Array(context.grid.table.children.prefix(row + 1)))
      - 1
  }
  static func emptyCell(_ type: String) -> JSONValue {
    .object([
      "type": .string(type),
      "attrs": .object([
        "colspan": .number(1), "rowspan": .number(1), "colwidth": .null, "align": .null,
      ]),
      "content": .array([.paragraph()]),
    ])
  }
  struct Step {
    let start: Int, old: Int, new: Int
    func map(_ point: Int) -> Int {
      if point < start { return point }
      if point > start + old { return point + new - old }
      return start + (old > 0 && point == start ? 0 : new)
    }
  }
  struct Transaction {
    var document: JSONValue
    var steps: [Step] = []
    var filledRow: (path: [Int], firstCell: Int)?
    func map(_ point: Int, from: Int = 0) -> Int {
      steps.dropFirst(from).reduce(point) { $1.map($0) }
    }
    mutating func update(_ point: Int, _ node: JSONValue) throws {
      let resolved = try DocumentModel.resolve(document, point)
      document.replace(at: resolved.frames.map(\.index), with: node)
    }
    mutating func splice(_ point: Int, count: Int, nodes: [JSONValue]) throws {
      let resolved = try DocumentModel.resolve(document, point)
      let path = resolved.frames.dropLast().map(\.index)
      var parent = document.node(at: path)
      var children = parent.children
      let index = resolved.index(resolved.depth)
      guard index + count <= children.count else { throw BundleFailure("表格编辑位置已失效。") }
      let old = DocumentModel.size(Array(children[index..<index + count]))
      children.replaceSubrange(index..<index + count, with: nodes)
      parent["content"] = .array(children)
      document.replace(at: path, with: parent)
      steps.append(Step(start: point, old: old, new: DocumentModel.size(nodes)))
    }
  }
  public static func canApply(_ document: JSONValue, selection: JSONValue, action: String) -> Bool {
    guard let context = try? context(document, Selection(selection)) else { return false }
    switch action {
    case "rowBefore", "rowAfter": return context.grid.rows < 100
    case "columnBefore", "columnAfter": return context.grid.columns < 30
    case "deleteRow": return context.bottom - context.top < context.grid.rows
    case "deleteColumn": return context.right - context.left < context.grid.columns
    case "delete": return true
    default: return false
    }
  }
  public static func apply(_ document: JSONValue, selection: JSONValue, action: String) throws
    -> Edit
  {
    let originalSelection = Selection(selection)
    guard canApply(document, selection: selection, action: action),
      let context = try context(document, originalSelection)
    else { return Edit(document: document, selection: selection, accepted: false) }
    var tr = Transaction(document: document)
    var accepted = true
    switch action {
    case "rowBefore", "rowAfter":
      try addRow(&tr, context, action == "rowBefore" ? context.top : context.bottom)
    case "columnBefore", "columnAfter":
      try addColumn(&tr, context, action == "columnBefore" ? context.left : context.right)
    case "deleteRow", "deleteColumn":
      let range =
        action == "deleteRow" ? context.top..<context.bottom : context.left..<context.right
      for index in range.reversed() {
        let grid = try TableGrid(tr.document.node(at: context.path))
        let current = Context(
          path: context.path, start: context.start, grid: grid, anchor: context.anchor,
          head: context.head)
        if action == "deleteRow" {
          try removeRow(&tr, current, index)
        } else {
          try removeColumn(&tr, current, index)
        }
      }
    case "delete":
      // deleteTable uses $anchor, whereas selectedRect and the toolbar use $head.
      // A failed chain command still runs the subsequent table normalization.
      guard let target = try self.context(document, Selection("text", originalSelection.anchor))
      else { accepted = false; break }
      let from = target.start - 1
      let size = DocumentModel.nodeSize(target.grid.table)
      let result = try DocumentModel.replaceFitted(
        document, from: from, to: from + size, with: DocumentSlice(content: []))
      tr.document = result.document
      tr.steps.append(
        Step(
          start: from, old: size,
          new: DocumentModel.contentSize(result.document) - DocumentModel.contentSize(document)
            + size))
    default: break
    }
    var mapped = try mapSelection(originalSelection, original: document, context: context, tr: tr)
    // The original command normalizes the table containing the mapped selection. Deleting
    // the last row can move the caret outside it, so do not normalize the old table blindly.
    if let target = try self.context(tr.document, mapped) {
      let before = tr.document
      tr.document.replace(at: target.path, with: try normalize(target.grid.table))
      // Even size-preserving markup steps remap a whole-row/whole-column selection.
      // A surviving spanning cell can turn a column selection into a whole-row one.
      if mapped.type == "cell" {
        mapped = try mapSelection(
          mapped, original: before, context: target,
          tr: Transaction(document: tr.document))
      }
    }
    // The original table plugin fills cells omitted by addRow's span traversal after
    // normalization. Preserve those final default attributes without constructing a
    // temporarily invalid table in the native document.
    if let fill = tr.filledRow {
      var row = tr.document.node(at: fill.path)
      let type = fill.firstCell > 0 ? row.children[0].type : "tableCell"
      for index in fill.firstCell..<row.children.count {
        row.replace(at: [index], with: emptyCell(type))
      }
      tr.document.replace(at: fill.path, with: row)
    }
    if mapped.type == "text" {
      let fixed = try DocumentModel.normalizeTableTextSelection(
        tr.document, anchor: mapped.anchor, head: mapped.head)
      mapped = Selection("text", fixed.anchor, fixed.head)
    }
    return Edit(document: tr.document, selection: mapped.json, accepted: accepted)
  }
  static func addRow(_ tr: inout Transaction, _ context: Context, _ row: Int) throws {
    let grid = context.grid
    var reference: Int? = row > 0 ? row - 1 : row
    if (0..<grid.columns).allSatisfy({
      grid.cell(row: reference!, column: $0)!.node.type == "tableHeader"
    }) {
      reference = row == 0 || row == grid.rows ? nil : row
    }
    var cells: [JSONValue] = []
    var column = 0
    while column < grid.columns {
      let before = row > 0 ? grid.cell(row: row - 1, column: column) : nil
      let after = row < grid.rows ? grid.cell(row: row, column: column) : nil
      if let before, let after, before.row == after.row && before.column == after.column {
        var cell = before.node
        cell["attrs"]["rowspan"] = .number(Decimal(before.rowSpan + 1))
        try tr.update(cellPosition(context, before), cell)
        column += before.columnSpan
      } else {
        cells.append(
          emptyCell(reference.map { grid.cell(row: $0, column: column)!.node.type } ?? "tableCell"))
        column += 1
      }
    }
    let point = context.start + DocumentModel.size(Array(grid.table.children.prefix(row)))
    var originalColumn = 0
    var originalIndex = 0
    var originalCount = 0
    while originalColumn < grid.columns {
      if row > 0 && row < grid.rows,
        let a = grid.cell(row: row - 1, column: originalIndex),
        let b = grid.cell(row: row, column: originalIndex), a.row == b.row && a.column == b.column
      {
        originalColumn += a.columnSpan
      } else {
        originalCount += 1
        originalColumn += 1
      }
      originalIndex += 1
    }
    if originalCount < cells.count { tr.filledRow = (context.path + [row], originalCount) }
    try tr.splice(
      point, count: 0, nodes: [.object(["type": .string("tableRow"), "content": .array(cells)])])
  }
  static func addColumn(_ tr: inout Transaction, _ context: Context, _ column: Int) throws {
    let grid = context.grid
    var reference: Int? = column > 0 ? column - 1 : column
    if (0..<grid.rows).allSatisfy({
      grid.cell(row: $0, column: reference!)!.node.type == "tableHeader"
    }) {
      reference = column == 0 || column == grid.columns ? nil : column
    }
    var row = 0
    while row < grid.rows {
      let before = column > 0 ? grid.cell(row: row, column: column - 1) : nil
      let after = column < grid.columns ? grid.cell(row: row, column: column) : nil
      if let before, let after, before.row == after.row && before.column == after.column {
        var node = before.node
        node["attrs"]["colspan"] = .number(Decimal(before.columnSpan + 1))
        if node["attrs"]["colwidth"] != .null {
          var widths = node["attrs"]["colwidth"].array
          widths.insert(.number(0), at: min(widths.count, column - before.column))
          node["attrs"]["colwidth"] = .array(widths)
        }
        try tr.update(tr.map(cellPosition(context, before)), node)
        row += before.rowSpan
      } else {
        let type = reference.map { grid.cell(row: row, column: $0)!.node.type } ?? "tableCell"
        try tr.splice(
          tr.map(positionAt(context, row: row, column: column)), count: 0, nodes: [emptyCell(type)])
        row += 1
      }
    }
  }
  static func removeRow(_ tr: inout Transaction, _ context: Context, _ row: Int) throws {
    let grid = context.grid
    let mapFrom = tr.steps.count
    let point = context.start + DocumentModel.size(Array(grid.table.children.prefix(row)))
    try tr.splice(point, count: 1, nodes: [])
    var seen = Set<Int>()
    for column in 0..<grid.columns {
      let cell = grid.cell(row: row, column: column)!
      let position = cellPosition(context, cell)
      guard seen.insert(position).inserted else { continue }
      if cell.row < row {
        var node = cell.node
        node["attrs"]["rowspan"] = .number(Decimal(cell.rowSpan - 1))
        try tr.update(tr.map(position, from: mapFrom), node)
      } else if cell.rowSpan > 1 {
        var node = cell.node
        node["attrs"]["rowspan"] = .number(Decimal(cell.rowSpan - 1))
        try tr.splice(
          tr.map(positionAt(context, row: row + 1, column: column), from: mapFrom), count: 0,
          nodes: [node])
      }
    }
  }
  static func removeColumn(_ tr: inout Transaction, _ context: Context, _ column: Int) throws {
    let grid = context.grid
    let mapFrom = tr.steps.count
    var row = 0
    while row < grid.rows {
      let cell = grid.cell(row: row, column: column)!
      let point = tr.map(cellPosition(context, cell), from: mapFrom)
      if cell.columnSpan > 1 {
        var node = cell.node
        node["attrs"]["colspan"] = .number(Decimal(cell.columnSpan - 1))
        if node["attrs"]["colwidth"] != .null {
          var widths = node["attrs"]["colwidth"].array
          if widths.indices.contains(column - cell.column) {
            widths.remove(at: column - cell.column)
          }
          node["attrs"]["colwidth"] =
            widths.contains(where: { $0.int > 0 }) ? .array(widths) : .null
        }
        try tr.update(point, node)
      } else {
        try tr.splice(point, count: 1, nodes: [])
      }
      row += cell.rowSpan
    }
  }
  static func normalize(_ table: JSONValue) throws -> JSONValue {
    var alignments: [Int: JSONValue] = [:]
    for row in table.children {
      for (column, cell) in row.children.enumerated()
      where alignments[column] == nil && !cell["attrs"]["align"].string.isEmpty {
        alignments[column] = cell["attrs"]["align"]
      }
    }
    var result = table
    for (row, value) in table.children.enumerated() {
      for (column, original) in value.children.enumerated() {
        var cell = original
        cell["type"] = .string(row == 0 ? "tableHeader" : "tableCell")
        cell["attrs"]["align"] = alignments[column] ?? .null
        if cell["attrs"]["textAlign"] != .null {
          cell["attrs"]["textAlign"] = cell["attrs"]["align"]
        }
        result.replace(at: [row, column], with: cell)
      }
    }
    return try TableLayout.applying(
      TableLayout.storedWidths(table), to: result,
      fixed: table["attrs"]["layoutMode"].string == "fixed")
  }
  static func find(_ document: JSONValue, _ point: Int, _ direction: Int, textOnly: Bool = false)
    -> Selection?
  {
    var candidates: [(Int, Selection)] = []
    func walk(_ node: JSONValue, _ start: Int) {
      if DocumentModel.isTextBlock(node) {
        let end = start + DocumentModel.contentSize(node)
        if direction > 0 ? end >= point : start <= point {
          let target = min(end, max(start, point))
          candidates.append((target, Selection("text", target)))
        }
        return
      }
      if DocumentModel.isLeaf(node) {
        if !textOnly && !DocumentModel.isInline(node) {
          let before = start - 1
          let after = before + DocumentModel.nodeSize(node)
          if direction > 0 ? before >= point : after <= point {
            candidates.append((direction > 0 ? before : after, Selection("node", before)))
          }
        }
        return
      }
      var position = start
      for child in node.children {
        walk(child, position + 1)
        position += DocumentModel.nodeSize(child)
      }
    }
    walk(document, 0)
    return candidates.sorted { direction > 0 ? $0.0 < $1.0 : $0.0 > $1.0 }.first?.1
  }
  static func near(_ document: JSONValue, _ point: Int, _ direction: Int = 1) -> Selection {
    find(document, point, direction) ?? find(document, point, -direction) ?? Selection("all", 0)
  }
  static func textPosition(_ document: JSONValue, _ point: Int) -> Bool {
    DocumentModel.textBlocks(in: document).contains {
      $0.start <= point && point <= $0.start + $0.length
    }
  }
  static func between(_ document: JSONValue, _ anchor: Int, _ head: Int) -> Selection {
    let distance = anchor - head
    let bias = distance >= 0 ? 1 : -1
    var a = anchor
    var h = head
    if !textPosition(document, h) {
      guard
        let found = find(document, h, bias, textOnly: true)
          ?? find(document, h, -bias, textOnly: true)
      else { return near(document, h, bias) }
      h = found.head
    }
    if !textPosition(document, a) {
      if distance == 0 {
        a = h
      } else {
        a =
          (find(document, a, -bias, textOnly: true) ?? find(document, a, bias, textOnly: true))?
          .anchor ?? h
        if (a < h) != (distance < 0) { a = h }
      }
    }
    return Selection("text", a, h)
  }
  static func mapSelection(
    _ selection: Selection, original: JSONValue, context: Context, tr: Transaction
  ) throws -> Selection {
    let document = tr.document
    let anchor = tr.map(selection.anchor)
    let head = tr.map(selection.head)
    if selection.type == "text" {
      guard textPosition(document, head) else { return near(document, head) }
      return Selection("text", textPosition(document, anchor) ? anchor : head, head)
    }
    if selection.type == "cell" {
      guard let a = try cellAt(document, anchor), let h = try cellAt(document, head),
        a.path == h.path
      else { return between(document, anchor, head) }
      let grid = try TableGrid(document.node(at: a.path))
      var ac = a.cell
      var hc = h.cell
      if context.left == 0 && context.right == context.grid.columns {
        if ac.column <= hc.column {
          if ac.column > 0 { ac = grid.cell(row: ac.row, column: 0)! }
          if hc.column + hc.columnSpan < grid.columns {
            hc = grid.cell(row: hc.row, column: grid.columns - 1)!
          }
        } else {
          if hc.column > 0 { hc = grid.cell(row: hc.row, column: 0)! }
          if ac.column + ac.columnSpan < grid.columns {
            ac = grid.cell(row: ac.row, column: grid.columns - 1)!
          }
        }
      } else if context.top == 0 && context.bottom == context.grid.rows {
        if ac.row <= hc.row {
          if ac.row > 0 { ac = grid.cell(row: 0, column: ac.column)! }
          if hc.row + hc.rowSpan < grid.rows {
            hc = grid.cell(row: grid.rows - 1, column: hc.column + hc.columnSpan - 1)!
          }
        } else {
          if hc.row > 0 { hc = grid.cell(row: 0, column: hc.column)! }
          if ac.row + ac.rowSpan < grid.rows {
            ac = grid.cell(row: grid.rows - 1, column: ac.column + ac.columnSpan - 1)!
          }
        }
      }
      let start = try DocumentModel.position(in: document, path: a.path, offset: 0)
      let current = Context(path: a.path, start: start, grid: grid, anchor: ac, head: hc)
      return Selection("cell", cellPosition(current, ac), cellPosition(current, hc))
    }
    if selection.type == "node" {
      var point = selection.anchor
      var deleted = false
      for step in tr.steps {
        deleted = deleted || (step.old > 0 && point >= step.start && point < step.start + step.old)
        point = step.map(point)
      }
      return deleted ? near(document, point) : Selection("node", point)
    }
    return Selection("all", 0)
  }
}
