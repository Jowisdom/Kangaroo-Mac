import AppKit
import KangarooCore

struct TableCellSelection: Equatable {
  let path: [Int]
  let rows: ClosedRange<Int>
  let columns: ClosedRange<Int>
  var anchor: TableSelectionPoint? = nil
  var head: TableSelectionPoint? = nil
}

extension NativeApp: NSMenuItemValidation {
  func clearTableSelection() {
    selectedTableView?.selectCells(rows: nil, columns: nil)
    selectedTableCells = nil
    selectedTableView = nil
  }
  func selectedTableContext() -> TableContext? {
    guard let selection = selectedTableCells, let session = current,
      let grid = try? TableGrid(session.document.node(at: selection.path)),
      let cell = grid.cell(row: selection.rows.lowerBound, column: selection.columns.lowerBound)
    else { return nil }
    return TableContext(path: selection.path, grid: grid, cell: cell)
  }
  func selectedHeadCellContent() -> DocumentSelection? {
    guard let selection = selectedTableCells, let context = selectedTableContext(), let document = current?.document,
      let head = selection.head.flatMap({ context.grid.cell(row: $0.row, column: $0.column) })
        ?? context.grid.cell(row: selection.rows.upperBound, column: selection.columns.upperBound),
      let start = try? DocumentModel.position(in: document, path: selection.path + [head.row, head.childIndex], offset: 0)
    else { return nil }
    return DocumentSelection(anchor: start, head: start + DocumentModel.contentSize(head.node))
  }
  var helpIsKeyWindow: Bool {
    guard let panel = helpPanel?.window else { return false }
    return NSApp.keyWindow === panel
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    // The Help text is selectable but read-only, so activeFieldEditor is nil.
    // Commands targeting the app directly must not edit the note behind it.
    // Copy and Select All use AppKit's responder chain in the Help panel.
    if helpIsKeyWindow {
      switch menuItem.action {
      case #selector(closeCurrentTab):
        menuItem.title = NativeLanguage.current == "en" ? "Close Help" : "关闭帮助"
        return true
      case #selector(showNativeHelp), #selector(showRecoveryHelp), #selector(showSupportHelp), #selector(showSettings):
        return true
      default: return false
      }
    }
    let field = activeFieldEditor
    if let field {
      if menuItem.action == #selector(undoEdit) { return field.allowsUndo && field.undoManager?.canUndo == true }
      if menuItem.action == #selector(redoEdit) { return field.allowsUndo && field.undoManager?.canRedo == true }
    }
    if quickOpenPanel != nil || window?.attachedSheet is SaveConflictPanel { return false }
    switch menuItem.action {
    case #selector(reviewSaveConflict): return canReviewSaveConflict
    default: break
    }
    let editable = calendarWorkspace == nil && field == nil && current != nil && current?.store.warning == nil
    switch menuItem.action {
    case #selector(showDocumentReplace), #selector(findNextInDocument), #selector(findPreviousInDocument):
      return canFindInDocument
    case #selector(showQuickOpen):
      return !terminationRequestPending && !windowCloseRequestPending && window?.attachedSheet == nil &&
        pendingComposition == nil && (window?.firstResponder as? NSTextView)?.hasMarkedText() != true
    case #selector(toggleWritingFocus):
      let en = NativeLanguage.current == "en"
      menuItem.title = writingFocus == nil ? (en ? "Writing Focus" : "专注写作") : (en ? "Exit Writing Focus" : "退出专注写作")
      return writingFocus != nil || canToggleWritingFocus
    case #selector(importLegacySettings): return !NativeRuntime.safeMode
    case #selector(reopenClosedTab):
      menuItem.title = NativeLanguage.current == "en" ? "Reopen Closed Tab" : "重新打开关闭的标签页"
      return canReopenClosedTab
    case #selector(headingShortcut(_:)), #selector(toggleTodoShortcut): return canUseBlockShortcut
    case #selector(closeWorkspace): return canCloseWorkspace
    case #selector(importAttachments): return editable
    case #selector(createEditorAttachment(_:)):
      return editable && current?.store.isMarkdownFile == false && attachmentNameEditor == nil
    case #selector(showTrash): return workspace != nil || current?.isUntitled == false
    case #selector(pasteIntoDocument(_:)):
      return editable && (selectedTableCells != nil || activeDocumentRange() != nil) && Self.canPasteDocument()
    case #selector(pasteAttachmentCopy(_:)):
      return editable && (selectedTableCells != nil || activeDocumentRange() != nil) && canPasteAttachmentCopy()
    case #selector(editSelectedAttachmentLink(_:)):
      guard editable, let path = selectedMediaPath else { return false }
      return mediaViews.first(where: { $0.path == path })?.onEditAttachmentLink != nil
    case #selector(bold), #selector(italic), #selector(underline), #selector(strike):
      // All four marks share the same selection rules. Italic has no toolbar button.
      return editable && formatButtons["bold"]?.isEnabled == true
    case #selector(showToolbarLink(_:)):
      return editable && formatButtons["link"]?.isEnabled == true &&
        (selectedTableCells != nil || activeDocumentRange() != nil)
    case #selector(insertInlineMath): return editable && formatButtons["inline-math"]?.isEnabled == true
    case #selector(insertBlockMath): return editable && formatButtons["block-math"]?.isEnabled == true
    case #selector(toggleWorkspacePane): menuItem.state = workspacePane.superview != nil ? .on : .off
    case #selector(toggleFormatPane): menuItem.state = formatScroll?.isHidden == false ? .on : .off
    case #selector(toggleAttachmentPane): menuItem.state = attachmentPane.superview != nil ? .on : .off
    default: break
    }
    if menuItem.action == #selector(closeCurrentTab) {
      if let key = NSApp.keyWindow, key !== window { return key.styleMask.contains(.closable) }
      menuItem.title = NativeLanguage.text(calendarWorkspace == nil ? "关闭标签页" : "返回编辑器")
      return calendarWorkspace != nil || current != nil
    }
    if menuItem.action == #selector(nextTab) || menuItem.action == #selector(previousTab) {
      return sessions.count > 1
    }
    if menuItem.action == #selector(selectTheme(_:)) {
      menuItem.state = menuItem.representedObject as? String == NativeTheme.current.id ? .on : .off
      return true
    }
    if menuItem.action == #selector(exportHTML) || menuItem.action == #selector(exportPDF)
      || menuItem.action == #selector(exportMarkdown) { return current != nil && calendarWorkspace == nil }
    if menuItem.action == #selector(saveDocumentAs) || menuItem.action == #selector(saveDocument) {
      return current != nil && current?.store.warning == nil
    }
    if let type = typeForBlockAction(menuItem.action) {
      guard editable else { menuItem.state = .off; return false }
      menuItem.state = blockFormatState(type)
      return canFormatBlocks
    }
    if menuItem.action == #selector(tableCommand(_:)),
      let command = menuItem.representedObject as? String
    {
      guard editable else { return false }
      if command == "insert" { return canInsertNativeTable }
      if tableStructureActions.contains(command) { return canPerformTableStructureCommand(command) }
      guard let context = selectedTableContext() ?? tableContext() else { return false }
      switch command {
      case "mergeSelection":
        return selectedTableCells.map { $0.rows.count * $0.columns.count > 1 } ?? false
      case "mergeRight": return context.cell.column + context.cell.columnSpan < context.grid.columns
      case "mergeDown": return context.cell.row + context.cell.rowSpan < context.grid.rows
      case "split": return context.cell.columnSpan > 1 || context.cell.rowSpan > 1
      default: return true
      }
    }
    if menuItem.action == #selector(undoEdit) { return calendarWorkspace != nil ? calendarUndo != nil : current?.undo.canUndo ?? false }
    if menuItem.action == #selector(redoEdit) { return calendarWorkspace == nil && current?.undo.canRedo == true }
    return true
  }
}
