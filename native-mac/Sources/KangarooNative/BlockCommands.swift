import AppKit
import KangarooCore

extension NativeApp {
  @objc func toggleBulletList() { applyBlockFormat("bulletList") }
  @objc func toggleOrderedList() { applyBlockFormat("orderedList") }
  var canUseBlockShortcut: Bool {
    guard calendarWorkspace == nil, activeFieldEditor == nil, NSApp.keyWindow == nil || NSApp.keyWindow === window,
      window.firstResponder is BlockTextView || selectedTableCells != nil else { return false }
    return canFormatBlocks
  }
  @objc func headingShortcut(_ sender: NSMenuItem) {
    guard canUseBlockShortcut else { return }
    setHeadingLevel(selectedHeadingLevel() == sender.tag ? 0 : sender.tag)
  }
  @objc func toggleTodoShortcut() {
    guard canUseBlockShortcut else { return }
    applyBlockFormat("taskList")
  }
  @objc func toggleTaskList() { applyBlockFormat("taskList") }
  @objc func toggleBlockquote() { applyBlockFormat("blockquote") }
  @objc func toggleCodeBlock() { applyBlockFormat("codeBlock") }

  var canFormatBlocks: Bool {
    guard let session = current, session.store.warning == nil else { return false }
    return selectedTableCells != nil ? selectedTableContext() != nil : activeDocumentRange() != nil
  }

  func selectedCellPaths() -> [[Int]] {
    guard let selection = selectedTableCells, let context = selectedTableContext() else { return [] }
    return context.grid.cells.compactMap { cell in
      guard selection.rows.overlaps(cell.row...(cell.row + cell.rowSpan - 1)),
        selection.columns.overlaps(cell.column...(cell.column + cell.columnSpan - 1)) else { return nil }
      return selection.path + [cell.row, cell.childIndex]
    }
  }

  private func formatSelectedCells(_ type: String, session: Session) throws {
    let before = selection()
    var document = session.document
    let remove = blockFormatState(type) == .on
    // Run the existing editor commands in isolated cell documents so no
    // transform can unwrap the table, change a span or cross a column boundary.
    for path in selectedCellPaths() {
      var cell = document.node(at: path)
      let contents: JSONValue = .object(["type": .string("doc"), "content": .array(cell.children)])
      let blocks = DocumentModel.textBlocks(in: contents)
      guard let first = blocks.first, let last = blocks.last else { continue }
      if !remove && cell.children.allSatisfy({ $0.type == type }) { continue }
      let anchor = first.start, head = last.start + last.length
      let edit = try type == "taskList"
        ? BlockEditing.toggleTodo(contents, anchor: anchor, head: head)
        : BlockEditing.toggle(contents, anchor: anchor, head: head, type: type)
      guard !edit.document.children.isEmpty else { throw BundleFailure("单元格不能为空。") }
      cell["content"] = .array(edit.document.children)
      document.replace(at: path, with: cell)
    }
    if document != session.document {
      change(document, session: session, rerender: true, afterSelection: before, undoSelection: before)
    }
  }

  func applyBlockFormat(_ type: String) {
    guard calendarWorkspace == nil else { return }
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil else { return }
    do {
      if selectedTableCells != nil { try formatSelectedCells(type, session: session); return }
      guard let range = activeDocumentRange() else { return }
      let edit =
        try type == "taskList"
        ? BlockEditing.toggleTodo(session.document, anchor: range.anchor, head: range.head)
        : BlockEditing.toggle(session.document, anchor: range.anchor, head: range.head, type: type)
      guard edit.document != session.document else { return }
      let after = EditorSelection(
        path: [], range: NSRange(location: 0, length: 0),
        documentRange: DocumentSelection(anchor: edit.anchor, head: edit.head))
      change(edit.document, session: session, rerender: true, afterSelection: after)
    } catch { show(error) }
  }
  func blockFormatState(_ type: String) -> NSControl.StateValue {
    if let session = current, selectedTableCells != nil {
      let blocks = selectedCellPaths().flatMap { session.document.node(at: $0).children }
      let count = blocks.filter { $0.type == type }.count
      return count == 0 ? .off : (count == blocks.count ? .on : .mixed)
    }
    guard let session = current, let range = activeDocumentRange() else {
      return .off
    }
    let entries = session.textBlocks.filter { entry in
      range.from == range.to
        ? entry.start <= range.from && range.to <= entry.start + entry.length
        : entry.start < range.to && entry.start + entry.length >= range.from
    }
    let matching = entries.filter { entry in
      for depth in stride(from: entry.path.count, through: 1, by: -1) {
        let node = session.document.node(at: Array(entry.path.prefix(depth)))
        if node.type == type { return true }
      }
      return false
    }.count
    return matching == 0 ? .off : matching == entries.count ? .on : .mixed
  }
  func blockFormatMenu() -> NSMenuItem {
    let root = NSMenuItem(title: "块格式", action: nil, keyEquivalent: "")
    let menu = NSMenu(title: root.title)
    let headings = NSMenu(title: "段落与标题")
    for (level, title) in FormatChoiceMenu.headingTitles.enumerated() {
      let item = headings.addItem(withTitle: title, action: #selector(headingShortcut(_:)), keyEquivalent: String(level))
      item.target = self
      item.tag = level
    }
    menu.addItem(withTitle: headings.title, action: nil, keyEquivalent: "").submenu = headings
    menu.addItem(.separator())
    for (title, selector, key, modifiers) in [
      ("项目列表", #selector(toggleBulletList), "8", NSEvent.ModifierFlags([.command, .shift])),
      ("编号列表", #selector(toggleOrderedList), "7", [.command, .shift]),
      ("切换待办", #selector(toggleTodoShortcut), "t", [.command]),
      ("待办列表", #selector(toggleTaskList), "9", [.command, .shift]),
      ("引用", #selector(toggleBlockquote), "B", [.command, .shift]),
      ("代码块", #selector(toggleCodeBlock), "c", [.command, .option]),
    ] {
      let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = self
      // AppKit keeps Shift in charactersIgnoringModifiers. Accept the shifted
      // symbols too without duplicating the visible list commands.
      if let symbol = ["7": "&", "8": "*", "9": "("][key] {
        let alternate = menu.addItem(withTitle: title, action: selector, keyEquivalent: symbol)
        alternate.keyEquivalentModifierMask = modifiers
        alternate.target = self
        alternate.isHidden = true
        alternate.allowsKeyEquivalentWhenHidden = true
      }
    }
    root.submenu = menu
    return root
  }
  func typeForBlockAction(_ action: Selector?) -> String? {
    switch action {
    case #selector(toggleBulletList): return "bulletList"
    case #selector(toggleOrderedList): return "orderedList"
    case #selector(toggleTaskList): return "taskList"
    case #selector(toggleBlockquote): return "blockquote"
    case #selector(toggleCodeBlock): return "codeBlock"
    default: return nil
    }
  }
}
