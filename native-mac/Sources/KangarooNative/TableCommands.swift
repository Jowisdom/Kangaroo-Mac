import AppKit
import KangarooCore

struct TableContext {
  let path: [Int]
  let grid: TableGrid
  let cell: TableGrid.Cell
}

extension NativeApp {
  func tableContext(_ text: BlockTextView? = nil) -> TableContext? {
    guard let nodePath = text?.nodePath ?? selectedMediaPath ?? focused?.nodePath,
      let session = current
    else { return nil }
    for depth in (1..<nodePath.count).reversed() {
      let path = Array(nodePath.prefix(depth))
      guard session.document.node(at: path).type == "table", nodePath.count >= depth + 3,
        let grid = try? TableGrid(session.document.node(at: path))
      else { continue }
      let row = nodePath[depth]
      let childIndex = nodePath[depth + 1]
      if let cell = grid.cells.first(where: { $0.row == row && $0.childIndex == childIndex }) {
        return TableContext(path: path, grid: grid, cell: cell)
      }
    }
    return nil
  }

  func tableMenuItem() -> NSMenuItem {
    let item = NSMenuItem(title: "表格", action: nil, keyEquivalent: "")
    let menu = NSMenu(title: "表格")
    item.submenu = menu
    for (title, command) in [
      ("插入 3 × 3 表格", "insert"), ("在上方插入行", "rowBefore"), ("在下方插入行", "rowAfter"),
      ("在左侧插入列", "columnBefore"), ("在右侧插入列", "columnAfter"),
      ("删除当前行", "deleteRow"), ("删除当前列", "deleteColumn"),
      ("合并选中单元格", "mergeSelection"), ("向右合并单元格", "mergeRight"), ("向下合并单元格", "mergeDown"),
      ("拆分单元格", "split"),
      ("切换表头行", "headerRow"), ("切换表头列", "headerColumn"), ("删除表格", "delete"),
    ] {
      let entry = menu.addItem(
        withTitle: title, action: #selector(tableCommand(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = command
    }
    return item
  }

  @objc func insertTable() { _ = insertNativeTable(rows: 3, columns: 3) }
  @objc func tableCommand(_ sender: NSMenuItem) {
    guard calendarWorkspace == nil else { return }
    if let command = sender.representedObject as? String { performTableCommand(command) }
  }

  func performTableCommand(_ command: String) {
    if focused?.hasMarkedText() == true { focused?.unmarkText() }
    guard let session = current, session.store.warning == nil else { return }
    if command == "insert" {
      _ = insertNativeTable(rows: 3, columns: 3)
      return
    }
    if tableStructureActions.contains(command) {
      _ = performTableStructureCommand(command)
      return
    }
    guard let context = selectedTableContext() ?? tableContext() else { return }
    let table = context.grid.table
    let cell = context.cell
    let row = cell.row
    let column = cell.column
    do {
      let edited: JSONValue?
      switch command {
      case "split": edited = try TableEditing.split(table, row: row, column: column)
      case "mergeSelection":
        guard let selection = selectedTableCells, selection.path == context.path else { return }
        edited = try TableEditing.merge(table, rows: selection.rows, columns: selection.columns)
      case "mergeRight":
        guard let neighbor = context.grid.cell(row: row, column: column + cell.columnSpan) else {
          return
        }
        edited = try TableEditing.merge(
          table, rows: row...(row + cell.rowSpan - 1),
          columns: column...(neighbor.column + neighbor.columnSpan - 1))
      case "mergeDown":
        guard let neighbor = context.grid.cell(row: row + cell.rowSpan, column: column) else {
          return
        }
        edited = try TableEditing.merge(
          table, rows: row...(neighbor.row + neighbor.rowSpan - 1),
          columns: column...(column + cell.columnSpan - 1))
      case "headerRow", "headerColumn":
        let changed = try TableEditing.toggleHeader(table, row: command == "headerRow")
        guard changed != table, let session = current else { return }
        var document = session.document
        document.replace(at: context.path, with: changed)
        change(document, session: session, rerender: true, afterSelection: selection())
        return
      default: return
      }
      applyTable(edited, context: context, row: row, column: column)
    } catch { show(error) }
  }

  func applyTable(_ table: JSONValue?, context: TableContext, row: Int, column: Int) {
    guard let session = current else { return }
    var document = session.document
    let focusPath: [Int]
    if let table {
      guard let grid = try? TableGrid(table),
        let cell = grid.cell(row: min(row, grid.rows - 1), column: min(column, grid.columns - 1))
      else { return }
      document.replace(at: context.path, with: table)
      focusPath = context.path + [cell.row, cell.childIndex, 0]
    } else {
      document.replace(at: context.path, with: .paragraph())
      focusPath = context.path
    }
    change(
      document, session: session, rerender: true,
      afterSelection: EditorSelection(path: focusPath, range: NSRange(location: 0, length: 0)))
  }

  func handleTab(_ text: BlockTextView, backward: Bool) -> Bool {
    guard !text.hasMarkedText() else { return false }
    if tableContext(text) != nil { return performTableTab(backward: backward) }
    if indentList(text, outdent: backward) { return true }
    advanceFocusPastEditor(backward: backward)
    return true
  }
}
