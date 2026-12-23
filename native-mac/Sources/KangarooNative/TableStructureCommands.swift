import AppKit
import KangarooCore

extension NativeApp {
  var tableStructureActions: Set<String> {
    ["rowBefore", "rowAfter", "columnBefore", "columnAfter", "deleteRow", "deleteColumn", "delete"]
  }
  func modelSelection() -> JSONValue? {
    guard let session = current else { return nil }
    if let selection = selectedTableCells,
      let grid = try? TableGrid(session.document.node(at: selection.path)),
      let anchor = selection.anchor.flatMap({ grid.cell(row: $0.row, column: $0.column) })
        ?? grid.cell(row: selection.rows.lowerBound, column: selection.columns.lowerBound),
      let head = selection.head.flatMap({ grid.cell(row: $0.row, column: $0.column) })
        ?? grid.cell(row: selection.rows.upperBound, column: selection.columns.upperBound),
      let a = try? DocumentModel.position(
        in: session.document, path: selection.path + [anchor.row, anchor.childIndex], offset: 0),
      let h = try? DocumentModel.position(
        in: session.document, path: selection.path + [head.row, head.childIndex], offset: 0)
    {
      return .object([
        "type": .string("cell"), "anchor": .number(Decimal(a - 1)), "head": .number(Decimal(h - 1)),
      ])
    }
    if let path = selectedMediaPath,
      let position = try? DocumentModel.position(in: session.document, path: path, offset: 0)
    {
      return .object(["type": .string("node"), "anchor": .number(Decimal(position - 1))])
    }
    guard let range = activeDocumentRange() else { return nil }
    return .object([
      "type": .string("text"), "anchor": .number(Decimal(range.anchor)),
      "head": .number(Decimal(range.head)),
    ])
  }
  func editorSelection(_ model: JSONValue, in document: JSONValue) throws -> EditorSelection {
    let empty = NSRange(location: 0, length: 0)
    if let cells = try TableStructureEditing.selectedCells(document, selection: model) {
      let anchor = cells.anchor
      let head = cells.head
      let selection = TableCellSelection(
        path: cells.path,
        rows: min(
          anchor.row, head.row)...max(anchor.row + anchor.rowSpan - 1, head.row + head.rowSpan - 1),
        columns: min(
          anchor.column, head.column)...max(
            anchor.column + anchor.columnSpan - 1, head.column + head.columnSpan - 1),
        anchor: TableSelectionPoint(anchor), head: TableSelectionPoint(head))
      return EditorSelection(path: cells.path, range: empty, tableCells: selection)
    }
    if model["type"].string == "node" {
      let path = try TableStructureEditing.selectedNodePath(document, at: model["anchor"].int)
      return EditorSelection(path: path, range: empty, mediaPath: path)
    }
    if model["type"].string == "all" {
      return EditorSelection(
        path: [], range: empty,
        documentRange: DocumentSelection(anchor: 0, head: DocumentModel.contentSize(document)))
    }
    return EditorSelection(
      path: [], range: empty,
      documentRange: DocumentSelection(anchor: model["anchor"].int, head: model["head"].int))
  }
  func canPerformTableStructureCommand(_ action: String) -> Bool {
    guard let session = current, session.store.warning == nil, let selection = modelSelection()
    else { return false }
    return TableStructureEditing.canApply(session.document, selection: selection, action: action)
  }
  @discardableResult func performTableStructureCommand(_ action: String) -> Bool {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil, let model = modelSelection() else {
      return false
    }
    do {
      let before = selection()
      let edited = try TableStructureEditing.apply(
        session.document, selection: model, action: action)
      guard edited.document != session.document || edited.selection != model else { return edited.accepted }
      let after = try editorSelection(edited.selection, in: edited.document)
      change(
        edited.document, session: session, rerender: true, afterSelection: after,
        undoSelection: before)
      return edited.accepted
    } catch {
      show(error)
      return false
    }
  }
}
