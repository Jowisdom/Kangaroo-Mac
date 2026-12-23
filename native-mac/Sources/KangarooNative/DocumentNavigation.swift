// Page distance and macOS boundary extension follow Chromium/Blink.
// Copyright 2020 The Chromium Authors; Copyright (C) 2004-2010 Apple Inc.
// See ThirdParty/Chromium-LICENSE. Layout and event handling use AppKit.
import AppKit
import KangarooCore

enum DocumentNavigation {
  case boundary(forward: Bool, extending: Bool)
  case page(forward: Bool, extending: Bool)
  case scrollPage(forward: Bool)
  case scrollBoundary(forward: Bool)

  // Non-text responders do not interpret NSTextView's standard key bindings.
  // These are the matching macOS bindings, not the Windows Home/End behavior.
  static func key(_ event: NSEvent) -> DocumentNavigation? {
    let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
    let shift = flags.contains(.shift)
    switch event.keyCode {
    case 125, 126:
      guard flags.contains(.command), flags.subtracting([.command, .shift]).isEmpty else {
        return nil
      }
      return .boundary(forward: event.keyCode == 125, extending: shift)
    case 115, 119:
      guard flags.subtracting(.shift).isEmpty else { return nil }
      return shift
        ? .boundary(forward: event.keyCode == 119, extending: true)
        : .scrollBoundary(forward: event.keyCode == 119)
    case 116, 121:
      guard flags.subtracting([.shift, .option]).isEmpty else { return nil }
      return flags.isEmpty
        ? .scrollPage(forward: event.keyCode == 121)
        : .page(forward: event.keyCode == 121, extending: shift)
    default: return nil
    }
  }
}

extension NativeApp {
  @discardableResult func navigateDocument(_ action: DocumentNavigation) -> Bool {
    guard current != nil, focused?.hasMarkedText() != true else { return false }
    window.contentView?.layoutSubtreeIfNeeded()
    switch action {
    case .boundary(let forward, let extending):
      return moveToDocumentBoundary(forward: forward, extending: extending)
    case .page(let forward, let extending):
      return moveDocumentPage(forward: forward, extending: extending)
    case .scrollPage(let forward):
      scrollDocument(
        to: editorScroll.contentView.bounds.minY
          + (forward ? 1 : -1) * pageDistance(editorScroll.contentView.bounds.height))
    case .scrollBoundary(let forward):
      scrollDocument(to: forward ? .greatestFiniteMagnitude : 0)
    }
    return true
  }

  func scrollDocument(to y: CGFloat) {
    viewportRevision &+= 1
    guard let canvas = editorScroll.documentView else { return }
    let clip = editorScroll.contentView
    let maximum = max(0, canvas.bounds.height - clip.bounds.height)
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(maximum, max(0, y))))
    editorScroll.reflectScrolledClipView(clip)
  }

  // The 40-pixel overlap is measured in backing pixels. AppKit and TextKit
  // work in points. Keep the proportional cap for short viewports.
  func pageDistance(_ height: CGFloat) -> CGFloat {
    let length = Int(max(0, height))
    let overlap = Int((40 / max(1, window.backingScaleFactor)).rounded())
    return CGFloat(max(1, max(Int(Double(length) * 0.875), length - overlap)))
  }

  func documentNavigationRange() -> DocumentSelection? {
    if let range = activeDocumentRange() { return range }
    guard let session = current, let cells = selectedTableCells,
      let context = selectedTableContext(),
      let head = cells.head.flatMap({ context.grid.cell(row: $0.row, column: $0.column) })
        ?? context.grid.cell(row: cells.rows.upperBound, column: cells.columns.upperBound),
      let block = session.textBlocks.first(where: {
        $0.path.starts(with: cells.path + [head.row, head.childIndex])
      })
    else { return nil }
    return DocumentSelection(anchor: block.start, head: block.start)
  }

  func moveToDocumentBoundary(forward: Bool, extending: Bool) -> Bool {
    guard let session = current, let selection = documentNavigationRange() else { return false }
    let edge = forward ? DocumentModel.contentSize(session.document) : 0
    let entries = session.textBlocks
    let text = forward ? entries.last : entries.first
    if !extending || (text == nil && selection.anchor == edge) {
      if let text {
        restoreSelection(
          EditorSelection(
            path: text.path, range: NSRange(location: forward ? text.length : 0, length: 0)))
        return true
      }
      return selectNearDocumentPosition(edge, forward: !forward)
    }
    // A media-only document still needs a meaningful directed range.
    let position = text.map { $0.start + (forward ? $0.length : 0) } ?? edge
    var result = DocumentSelection(anchor: selection.anchor, head: position)
    if selection.from != selection.to {
      // macOS extends the appropriate edge to a boundary without shrinking a range.
      if forward == (selection.anchor < selection.head) {
        result.head = position
      } else {
        result = DocumentSelection(anchor: position, head: selection.head)
      }
    }
    applyDocumentSelection(result)
    if let focused {
      focused.scrollRangeToVisible(focused.selectedRange())
    } else {
      scrollDocument(to: forward ? .greatestFiniteMagnitude : 0)
    }
    return true
  }

  func moveDocumentPage(forward: Bool, extending: Bool) -> Bool {
    guard let session = current, let range = documentNavigationRange(),
      let canvas = editorScroll.documentView
    else { return false }
    let start =
      !extending && range.from != range.to
      ? (forward ? range.to : range.from) : range.head
    refreshViewport()
    guard let source = point(for: start),
      let origin = textViews.first(where: { $0.nodePath == source.path })
    else { return moveToDocumentBoundary(forward: forward, extending: extending) }
    guard let localCaret = origin.insertionRect(at: source.range.location) else { return false }
    let caret = canvas.convert(localCaret, from: origin)
    let x = verticalPreferredX ?? caret.minX
    if session.document.node(at: origin.nodePath).type == "codeBlock",
      verticalCodeColumn?.path != origin.nodePath
    {
      verticalCodeColumn = (origin.nodePath, localCaret.minX)
    }
    let originLines = origin.visualLines()
    guard !originLines.isEmpty else { return false }
    let originLine = originLines[origin.visualLineIndex(at: source.range.location, in: originLines)]
    let startRect = canvas.convert(originLine.rect, from: origin)
    let distance = pageDistance(
      min(canvas.bounds.height, window.contentView?.bounds.height ?? editorScroll.bounds.height))
    var candidates: [(BlockTextView, TextVisualLine, NSRect)] = []
    var hasFurtherLine = false
    var hasLineBeyondPage = false
    for text in textViews {
      for line in text.visualLines() {
        let rect = canvas.convert(line.rect, from: text)
        let delta = (forward ? 1 : -1) * (rect.midY - startRect.midY)
        guard delta > 1 else { continue }
        hasFurtherLine = true
        if delta <= distance { candidates.append((text, line, rect)) }
        else { hasLineBeyondPage = true }
      }
    }
    candidates.sort {
      let a = abs($0.2.midY - startRect.midY)
      let b = abs($1.2.midY - startRect.midY)
      if abs(a - b) > 1 { return a > b }
      func horizontal(_ rect: NSRect) -> CGFloat { max(rect.minX - x, x - rect.maxX, 0) }
      return horizontal($0.2) < horizontal($1.2)
    }
    guard let target = candidates.first else {
      return hasFurtherLine ? true : moveToDocumentBoundary(forward: forward, extending: extending)
    }
    let localX =
      verticalCodeColumn?.path == target.0.nodePath
      ? verticalCodeColumn!.x : target.0.convert(NSPoint(x: x, y: 0), from: canvas).x
    // At the first or last visual line Blink snaps to the document edge.
    // Recycled pages may contain other lines, so verify the model boundary.
    var offset = target.0.insertionOffset(on: target.1, x: localX)
    if !hasLineBeyondPage {
      let entries = session.textBlocks
      if let edge = forward ? entries.last : entries.first, target.0.nodePath == edge.path {
        offset = forward ? edge.length : 0
      }
    }
    guard
      let position = try? DocumentModel.position(
        in: session.document, path: target.0.nodePath, offset: offset)
    else { return false }
    isMovingVertically = true
    defer {
      isMovingVertically = false
      verticalPreferredX = x
    }
    applyDocumentSelection(
      DocumentSelection(anchor: extending ? range.anchor : position, head: position))
    if focused === target.0 {
      updatingDocumentSelection = true
      target.0.setSelectedRange(
        target.0.selectedRange(), affinity: offset == target.1.end ? .upstream : .downstream,
        stillSelecting: false)
      updatingDocumentSelection = false
    }
    if let focused { focused.scrollRangeToVisible(focused.selectedRange()) }
    return true
  }
}
