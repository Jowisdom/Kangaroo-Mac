import AppKit
import KangarooCore

extension NativeApp {
  func backspaceAtListStart(_ text: BlockTextView, session: Session) -> Bool {
    let path = text.nodePath
    guard path.last == 0, path.count >= 3 else { return false }
    let itemPath = Array(path.dropLast())
    let listPath = Array(itemPath.dropLast())
    let index = itemPath.last!
    let item = session.document.node(at: itemPath)
    guard ["listItem", "taskItem"].contains(item.type), let paragraph = item.children.first
    else { return false }
    let emptyItem = item.children.count == 1 && paragraph.children.isEmpty
    let hasSchedule = item.type == "taskItem" && item["attrs"]["calendar"] != .null
    if index == 0 {
      // Scheduled tasks keep their identity when navigating past the marker.
      guard item.type == "listItem" || (emptyItem && !hasSchedule),
        let edit = ListEditing.lift(session.document, itemPath: itemPath) else { return false }
      change(edit.document, session: session, rerender: true,
        afterSelection: EditorSelection(path: edit.focusPath, range: NSRange(location: 0, length: 0)))
      return true
    }

    let previousPath = listPath + [index - 1]
    var list = session.document.node(at: listPath)
    var items = list.children
    var previous = items[index - 1]
    guard let last = lastListBoundary(in: previous, path: previousPath) else { return false }
    let destination = selectionAtListBoundary(last.node, path: last.path)
    if !emptyItem || hasSchedule {
      guard item.type == "listItem", last.path.count == previousPath.count + 1,
        ["paragraph", "heading"].contains(last.node.type),
        item.object.keys.allSatisfy({ ["type", "content"].contains($0) }),
        paragraph.object.keys.allSatisfy({ ["type", "content"].contains($0) }) else {
        restoreSelection(destination)
        return true
      }
      var joined = last.node
      joined["content"] = .array(joined.children + paragraph.children)
      previous["content"] = .array(Array(previous.children.dropLast()) + [joined] + item.children.dropFirst())
      items[index - 1] = previous
    }
    items.remove(at: index)
    list["content"] = .array(items)
    var result = session.document
    result.replace(at: listPath, with: list)
    change(result, session: session, rerender: true, afterSelection: destination)
    return true
  }

  func backspaceAfterListOrPDF(parent: JSONValue, path: [Int], index: Int, session: Session) -> Bool {
    var children = parent.children
    guard index > 0, children.indices.contains(index), children[index].type == "paragraph",
      children[index].children.isEmpty else { return false }
    let preceding = children[index - 1]
    let precedingPath = path + [index - 1]
    let destination: EditorSelection
    if preceding.type == "kangarooPdf" {
      destination = selectionAtListBoundary(preceding, path: precedingPath)
    } else {
      guard ["bulletList", "orderedList", "taskList"].contains(preceding.type),
        let last = lastListBoundary(in: preceding, path: precedingPath) else { return false }
      destination = selectionAtListBoundary(last.node, path: last.path)
    }
    let terminal = path.isEmpty && index == children.count - 1
    var document = session.document
    if !terminal {
      children.remove(at: index)
      var updatedParent = parent
      updatedParent["content"] = .array(children)
      document.replace(at: path, with: updatedParent)
    }
    // The v3 trailing-node transaction puts back the document's last blank paragraph.
    // Keep this selection-only step so Undo also remembers the caret before Backspace.
    change(document, session: session, rerender: !terminal, afterSelection: destination,
      preserveHistoryStep: terminal, historyTextPath: terminal && destination.mediaPath == nil ? destination.path : nil)
    if terminal { restoreSelection(destination) }
    if !terminal || destination.mediaPath == nil {
      lastTypingStep = TypingHistoryStep(session: ObjectIdentifier(session), path: destination.path,
        range: destination.range, time: ProcessInfo.processInfo.systemUptime, document: session.document)
    }
    return true
  }

  private func selectionAtListBoundary(_ node: JSONValue, path: [Int]) -> EditorSelection {
    if MediaEditing.selectableTypes.contains(node.type) {
      return EditorSelection(path: path, range: NSRange(location: 0, length: 0), mediaPath: path)
    }
    return EditorSelection(path: path, range: NSRange(location: DocumentModel.contentSize(node), length: 0))
  }

  private func lastListBoundary(in node: JSONValue, path: [Int]) -> (node: JSONValue, path: [Int])? {
    if DocumentModel.isTextBlock(node) || MediaEditing.selectableTypes.contains(node.type) {
      return (node, path)
    }
    for index in node.children.indices.reversed() {
      if let boundary = lastListBoundary(in: node.children[index], path: path + [index]) { return boundary }
    }
    return nil
  }
}
