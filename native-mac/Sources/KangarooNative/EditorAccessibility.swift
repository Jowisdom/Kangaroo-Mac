import AppKit
import KangarooCore

extension NativeApp {
  /// Title and contents stay in the standard NSTextView value. Give the
  /// accessibility label only the structural context that cannot be heard.
  func describeTextBlock(_ text: BlockTextView, node: JSONValue, parent: JSONValue) {
    let en = NativeLanguage.current == "en"
    let role: String
    if parent.type == "taskItem" {
      let checked = parent["attrs"]["checked"] == .bool(true)
      role = checked ? (en ? "Completed task" : "已完成待办") : (en ? "Task" : "待办")
    } else if node.type == "heading" {
      let level = max(1, min(6, node["attrs"]["level"].int))
      role = en ? "Heading level \(level)" : "\(level) 级标题"
    } else if node.type == "codeBlock" {
      role = en ? "Code block" : "代码块"
    } else if parent.type == "listItem" {
      role = en ? "List item" : "列表项"
    } else if parent.type == "blockquote" {
      role = en ? "Quote" : "引用"
    } else if ["tableCell", "tableHeader"].contains(parent.type), text.nodePath.count >= 3 {
      let path = text.nodePath
      let row = path[path.count - 3] + 1, column = path[path.count - 2] + 1
      let header = parent.type == "tableHeader"
      role = en ? "\(header ? "Header" : "Cell"), row \(row), item \(column)"
        : "\(header ? "表头" : "单元格")，第 \(row) 行第 \(column) 项"
    } else {
      role = en ? "Paragraph" : "正文段落"
    }
    text.setAccessibilityLabel(role)
    text.setAccessibilityHelp(en ? "F6 moves between panes. Shift-F6 goes back." : "按 F6 在各区域间移动，按 ⇧F6 返回上一区域。")
  }

  /// F6 is independent of macOS's Tab-to-all-controls setting. Navigation
  /// never consumes candidate keys or tries to focus a collapsed pane.
  @discardableResult func cycleEditorRegion(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.keyCode == 97,
      event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
      !rendererClosed, window.attachedSheet == nil, NSApp.modalWindow == nil, calendarWorkspace == nil,
      pendingComposition == nil, workspaceInlineRename == nil, attachmentNameEditor == nil,
      (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
    let currentView = (window.firstResponder as? NSTextView).flatMap {
      $0.isFieldEditor ? $0.delegate as? NSView : nil
    } ?? window.firstResponder as? NSView
    var stops: [(root: NSView, target: NSView)] = []
    func add(_ root: NSView?, _ view: NSView?) {
      guard let target = view, target.window === window, !target.isHiddenOrHasHiddenAncestor,
        (target as? NSControl)?.isEnabled != false else { return }
      stops.append((root ?? target, target))
    }
    add(editorTopBar, (currentTabButton as NSView?) ?? newTabButton)
    add(navigationChrome, navigationStops.first(where: { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }))
    if searchSidebar.input.window === window && !searchSidebar.input.isHiddenOrHasHiddenAncestor {
      add(workspacePane, searchSidebar.input)
    } else {
      add(workspacePane, workspaceOpenButton ?? workspaceHeaderButtons.first(where: { $0.isEnabled }))
    }
    add(documentFind, documentFind.query)
    add(editorScroll, editorInputTarget)
    add(formatScroll, enabledFormatButtons.first)
    if let detail = firstDetailFocusStop {
      add(detail.isDescendant(of: attachmentPane) ? attachmentPane : rightRail, detail)
    }
    add(status.superview, reviewConflictButton)
    guard stops.count > 1 else { return false }
    let backwards = event.modifierFlags.contains(.shift)
    let index = stops.firstIndex {
      currentView === $0.target || currentView === $0.root || currentView?.isDescendant(of: $0.root) == true
    } ?? (backwards ? 0 : -1)
    for step in 1...stops.count {
      let position = (index + (backwards ? -step : step) + stops.count) % stops.count
      let target = stops[position].target
      if target !== currentView, window.makeFirstResponder(target) {
        if let button = target as? ThemedButton { button.keyboardFocus = true }
        if let text = target as? BlockTextView { text.scrollRangeToVisible(text.selectedRange()) }
        else { target.scrollToVisible(target.bounds) }
        return true
      }
    }
    return false
  }
}
