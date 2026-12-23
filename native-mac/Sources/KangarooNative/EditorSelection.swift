import AppKit
import KangarooCore

struct EditorSelection: Equatable {
  var path: [Int]
  var range: NSRange
  var tableCells: TableCellSelection? = nil
  var documentRange: DocumentSelection? = nil
  var mediaPath: [Int]? = nil
  var headAtStart = false
  var inlineMathNode = false
  var formulaGap: FormulaGap? = nil
}

extension EditorSelection {
  static func initial(in document: JSONValue) -> EditorSelection? {
    var path: [Int] = []
    var node = document
    while let first = node.children.first {
      path.append(0)
      let range = NSRange(location: 0, length: 0)
      if DocumentModel.isTextBlock(first) { return EditorSelection(path: path, range: range) }
      if MediaEditing.selectableTypes.contains(first.type) { return EditorSelection(path: path, range: range, mediaPath: path) }
      node = first
    }
    return nil
  }
}

extension NativeApp {
  func selection() -> EditorSelection? {
    if let formulaGap { return EditorSelection(path: formulaGap.path, range: .init(location: 0, length: 0), formulaGap: formulaGap) }
    if let path = selectedMediaPath {
      return EditorSelection(path: path, range: NSRange(location: 0, length: 0), mediaPath: path)
    }
    if let range = documentSelection {
      return EditorSelection(path: [], range: NSRange(location: 0, length: 0), documentRange: range)
    }
    if let cells = selectedTableCells {
      return EditorSelection(
        path: cells.path, range: NSRange(location: 0, length: 0), tableCells: cells)
    }
    guard let text = focused else { return nil }
    return EditorSelection(
      path: text.nodePath, range: text.selectedRange(),
      headAtStart: text.selectedRange().length > 0
        && text.selectionAnchorOffset == NSMaxRange(text.selectedRange()), inlineMathNode: inlineMathSelected)
  }

  func restoreSelection(_ selection: EditorSelection?, reveal: Bool = true) {
    defer {
      refreshFormatTools()
      if let calendarWorkspace, let responder = window.firstResponder as? NSView,
        responder.isDescendant(of: editorScroll) { window.makeFirstResponder(calendarWorkspace) }
    }
    if let gap = selection?.formulaGap {
      selectFormulaGap(gap)
      return
    }
    if let path = selection?.mediaPath {
      selectMedia(path)
      return
    }
    if let range = selection?.documentRange {
      applyDocumentSelection(range)
      return
    }
    if let cells = selection?.tableCells,
      let grid = tableViews[cells.path]
    {
      clearDocumentSelection()
      clearMediaSelection()
      clearTableSelection()
      focused = nil
      window.makeFirstResponder(grid)
      selectedTableCells = cells
      selectedTableView = grid
      grid.selectCells(rows: cells.rows, columns: cells.columns)
      return
    }
    if let selection { ensureParagraph(at: selection.path) }
    guard let selection, let text = textViews.first(where: { $0.nodePath == selection.path }) else {
      return
    }
    clearDocumentSelection()
    clearMediaSelection()
    let length = (text.string as NSString).length
    let location = min(selection.range.location, length)
    window.makeFirstResponder(text)
    text.setSelectedRange(
      NSRange(location: location, length: min(selection.range.length, length - location)))
    text.selectionAnchorOffset =
      selection.headAtStart ? NSMaxRange(text.selectedRange()) : text.selectedRange().location
    inlineMathSelected = selection.inlineMathNode
    if reveal { text.scrollRangeToVisible(text.selectedRange()) }
  }

  func indentList(_ text: BlockTextView, outdent: Bool) -> Bool {
    guard let session = current, text.isEditable, !text.hasMarkedText() else { return false }
    let itemPath = Array(text.nodePath.dropLast())
    let edit =
      outdent
      ? ListEditing.lift(session.document, itemPath: itemPath)
      : ListEditing.indent(session.document, itemPath: itemPath)
    guard let edit else { return false }
    change(
      edit.document, session: session, rerender: true,
      afterSelection: EditorSelection(path: edit.focusPath, range: text.selectedRange()))
    return true
  }

  /// Joining is limited to adjacent text blocks in the same container. In particular,
  /// Delete at the edge of a table cell must never merge text across cell boundaries.
  func joinBlock(_ text: BlockTextView, backward: Bool) -> Bool {
    guard let session = current, text.isEditable, !text.hasMarkedText(),
      let index = text.nodePath.last
    else { return false }
    let parentPath = Array(text.nodePath.dropLast())
    var parent = session.document.node(at: parentPath)
    var children = parent.children
    if backward, index == 0, backspaceAtListStart(text, session: session) { return true }
    if backward, backspaceAfterListOrPDF(parent: parent, path: parentPath, index: index, session: session) { return true }
    let leftIndex = backward ? index - 1 : index
    let rightIndex = leftIndex + 1
    let adjacent = backward ? leftIndex : rightIndex
    if children.indices.contains(adjacent), children[adjacent].type == "kangarooBlockMath" {
      let nextCaret = EditorSelection(path: parentPath + [backward ? index - 1 : index], range: text.selectedRange())
      removeBlockFormula(at: parentPath + [adjacent], preserving: nextCaret)
      return true
    }
    if children.indices.contains(adjacent), MediaEditing.types.contains(children[adjacent].type) {
      selectMedia(parentPath + [adjacent])
      return true
    }
    guard children.indices.contains(leftIndex), children.indices.contains(rightIndex),
      ["paragraph", "heading"].contains(children[leftIndex].type),
      ["paragraph", "heading"].contains(children[rightIndex].type)
    else { return false }
    let joined = NSMutableAttributedString(attributedString: RichText.decode(children[leftIndex]))
    let offset = joined.length
    joined.append(RichText.decode(children[rightIndex]))
    var left = children[leftIndex]
    left["content"] = .array(RichText.encode(joined, blockType: left.type))
    children[leftIndex] = left
    children.remove(at: rightIndex)
    parent["content"] = .array(children)
    var document = session.document
    document.replace(at: parentPath, with: parent)
    change(
      document, session: session, rerender: true,
      afterSelection: EditorSelection(
        path: parentPath + [leftIndex], range: NSRange(location: offset, length: 0)))
    return true
  }
}
