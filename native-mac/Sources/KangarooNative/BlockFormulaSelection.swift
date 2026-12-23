import AppKit
import KangarooCore

struct FormulaGap: Equatable {
  let path: [Int]
  let after: Bool
  var container: [Int]? = nil
  var edgePath: [Int] { container ?? path }
}

private let formulaGapBoundaries: Set<String> = ["table", "tableCell", "tableHeader"]
private let formulaGapParents: Set<String> = ["doc", "blockquote", "tableCell", "tableHeader", "listItem", "taskItem"]

final class FormulaGapMarker: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NativeTheme.color("accent").setFill()
    NSBezierPath(rect: bounds).fill()
  }
}

func withTrailingEditorParagraph(_ document: JSONValue) -> JSONValue {
  guard let last = document.children.last, last.type != "paragraph" else { return document }
  func containsFormula(_ node: JSONValue) -> Bool {
    node.type == "kangarooBlockMath" || node.children.contains(where: containsFormula)
  }
  guard last.type == "heading" || MediaEditing.types.contains(last.type) || containsFormula(last) else { return document }
  var result = document
  result["content"] = .array(document.children + [.paragraph()])
  return result
}

extension NativeApp {
  func removeBlockFormula(at path: [Int], preserving caret: EditorSelection? = nil) {
    guard let session = current, session.store.warning == nil,
      session.document.node(at: path).type == "kangarooBlockMath", let range = mediaRange(path) else { return }
    do {
      let parent = session.document.node(at: Array(path.dropLast()))
      let needsParagraph = ["tableCell", "tableHeader"].contains(parent.type) && parent.children.count == 1
      let edit = try DocumentModel.replaceFitted(session.document, from: range.from, to: range.to,
        with: DocumentSlice(content: needsParagraph ? [.paragraph()] : []))
      change(edit.document, session: session, rerender: true, afterSelection: caret)
      if caret == nil { _ = selectNearDocumentPosition(range.from, forward: true) }
    } catch { show(error) }
  }

  func formulaGapNextTo(_ path: [Int], after: Bool) -> FormulaGap? {
    guard let document = current?.document, MediaEditing.selectableTypes.contains(document.node(at: path).type),
      formulaGapSideIsClosed(in: document, path: path, after: after) else { return nil }
    return FormulaGap(path: path, after: after)
  }

  func formulaGapPosition(_ gap: FormulaGap, in document: JSONValue) -> Int? {
    if let container = gap.container {
      let offset = gap.after ? DocumentModel.contentSize(document.node(at: container)) : 0
      return (try? DocumentModel.position(in: document, path: container, offset: offset)).map { $0 + (gap.after ? 1 : -1) }
    }
    return mediaRange(gap.path).map { gap.after ? $0.to : $0.from }
  }

  // Follow the same block boundaries as ProseMirror's GapCursor (MIT, see ThirdParty/ProseMirror-LICENSE).
  private func formulaGapSideIsClosed(in document: JSONValue, path: [Int], after: Bool) -> Bool {
    for depth in path.indices.reversed() {
      let parent = document.node(at: Array(path.prefix(depth)))
      let index = path[depth] + (after ? 1 : -1)
      if parent.children.indices.contains(index) {
        var neighbor = parent.children[index]
        while true {
          if MediaEditing.selectableTypes.contains(neighbor.type) || formulaGapBoundaries.contains(neighbor.type) { return true }
          if DocumentModel.isTextBlock(neighbor) { return false }
          guard let child = after ? neighbor.children.first : neighbor.children.last else { return true }
          neighbor = child
        }
      }
      if formulaGapBoundaries.contains(parent.type) { return true }
    }
    return true
  }

  func selectFormulaGap(_ gap: FormulaGap) {
    guard let card = mediaViews.first(where: { $0.path == gap.path }) else { return }
    defer { refreshFormatTools() }
    focused?.unmarkText()
    clearDocumentSelection()
    clearTableSelection()
    clearMediaSelection()
    focused = nil
    formulaGap = gap
    syncAttachmentSidebarSelection()
    window.makeFirstResponder(card)
    if let path = gap.container, let view = tableViews[path] ?? formulaGapContainers[path] {
      window.contentView?.layoutSubtreeIfNeeded()
      let nearBottom = gap.after == view.isFlipped
      let y = nearBottom ? view.bounds.maxY - 3 : view.bounds.minY + 1
      formulaContainerGapMarker.frame = NSRect(x: 8, y: y, width: 18, height: 2)
      formulaContainerGapMarker.autoresizingMask = nearBottom ? [.minYMargin] : [.maxYMargin]
      view.addSubview(formulaContainerGapMarker, positioned: .above, relativeTo: nil)
      formulaContainerGapMarker.needsDisplay = true
      view.scrollToVisible(formulaContainerGapMarker.frame)
      return
    }
    card.gapAfter = gap.after
    let edge = gap.after ? card.bounds.maxY - 4 : card.bounds.minY
    card.scrollToVisible(NSRect(x: 0, y: edge, width: 28, height: 4))
  }

  func extendVerticallyFromFormula(at path: [Int], forward: Bool) {
    guard let session = current, let range = mediaRange(path) else { return }
    let entries = DocumentModel.textBlocks(in: session.document)
    let previous = entries.last { $0.start + $0.length <= range.from }
    if !forward {
      guard let previous else { return }
      let end = previous.start + previous.length
      let nextIsFormula = mediaViews.contains { card in
        card.kind == "math" && mediaRange(card.path)?.from == range.to
      }
      let line = textViews.first { $0.nodePath == previous.path }?.visualLines().last
      let destination = nextIsFormula ? previous.start + (line?.range.location ?? previous.length) : end
      applyDocumentSelection(DocumentSelection(anchor: end, head: destination))
    } else {
      guard let next = entries.first(where: { $0.start >= range.to }),
        previous != nil || next.start == range.to + 1,
        let text = textViews.first(where: { $0.nodePath == next.path }), let line = text.visualLines().first else { return }
      let anchor = previous.map { $0.start + $0.length } ?? next.start
      applyDocumentSelection(DocumentSelection(anchor: anchor, head: next.start + line.end))
      if focused === text {
        updatingDocumentSelection = true
        text.setSelectedRange(text.selectedRange(), affinity: .upstream, stillSelecting: false)
        updatingDocumentSelection = false
        text.scrollRangeToVisible(text.selectedRange())
      }
    }
  }

  func handleFormulaGapKey(_ event: NSEvent) -> Bool {
    guard let gap = formulaGap, let session = current,
      event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
    switch event.keyCode {
    case 51, 117, 123, 124, 125, 126:
      let forward = event.keyCode == 124 || event.keyCode == 125 || event.keyCode == 117
      let deleting = event.keyCode == 51 || event.keyCode == 117
      moveFromFormulaGap(gap, in: session.document, forward: forward, deleting: deleting)
      return true
    case 36, 76:
      if session.store.warning == nil, let text = beginMediaTyping() { finishComposition(text) }
      return true
    default:
      if session.store.warning == nil, let scalar = event.characters?.unicodeScalars.first,
        scalar.value >= 32, !(0xF700...0xF8FF).contains(scalar.value) {
        beginMediaTyping()?.keyDown(with: event)
        return true
      }
      return false
    }
  }

  private func moveFromFormulaGap(_ gap: FormulaGap, in document: JSONValue, forward: Bool, deleting: Bool) {
    if gap.after != forward {
      guard let container = gap.container else { selectMedia(gap.path); return }
      if deleting {
        selectFormulaGapContainer(container, in: document, forward: forward)
      } else if let inner = formulaGapInside(container, in: document, forward: forward) {
        selectFormulaGap(inner)
      }
      return
    }

    var edge = gap.edgePath
    while let index = edge.last {
      let parentPath = Array(edge.dropLast())
      let parent = document.node(at: parentPath)
      let nextIndex = index + (forward ? 1 : -1)
      if parent.children.indices.contains(nextIndex) {
        let neighbor = parentPath + [nextIndex]
        if !deleting, let inner = formulaGapInside(neighbor, in: document, forward: forward) {
          selectFormulaGap(inner)
          return
        }
        if deleting && (formulaGapContainers[neighbor] != nil || tableViews[neighbor] != nil) {
          selectFormulaGapContainer(neighbor, in: document, forward: forward)
          return
        }
        break
      }
      if deleting { return }
      edge.removeLast()
      guard !edge.isEmpty else { return }
      let outer = document.node(at: Array(edge.dropLast()))
      if formulaGapParents.contains(outer.type), formulaGapSideIsClosed(in: document, path: edge, after: forward) {
        selectFormulaGap(FormulaGap(path: gap.path, after: forward, container: edge))
        return
      }
    }
    if let position = formulaGapPosition(gap, in: document) {
      _ = selectNearDocumentPosition(position, forward: forward)
    }
  }

  private func formulaGapInside(_ container: [Int], in document: JSONValue, forward: Bool) -> FormulaGap? {
    var path = container
    var node = document.node(at: path)
    var firstBoundary: [Int]?
    while let child = forward ? node.children.first : node.children.last {
      path.append(forward ? 0 : node.children.count - 1)
      if firstBoundary == nil, formulaGapParents.contains(node.type) { firstBoundary = path }
      if let firstBoundary, MediaEditing.selectableTypes.contains(child.type) {
        return FormulaGap(path: path, after: !forward, container: firstBoundary == path ? nil : firstBoundary)
      }
      if DocumentModel.isTextBlock(child) { return nil }
      node = child
    }
    return nil
  }

  private func selectFormulaGapContainer(_ path: [Int], in document: JSONValue, forward: Bool) {
    let node = document.node(at: path)
    if let model = try? TableGrid(node) {
      let row = forward ? 0 : model.rows - 1
      if let first = model.cell(row: row, column: 0), let last = model.cell(row: row, column: model.columns - 1) {
        selectTableCells(path: path, model: model, anchor: first, head: last)
      }
    } else if let start = try? DocumentModel.position(in: document, path: path, offset: 0) {
      applyDocumentSelection(DocumentSelection(anchor: start - 1, head: start - 1 + DocumentModel.nodeSize(node)))
    }
  }
}
