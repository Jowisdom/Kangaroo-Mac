import AppKit
import KangarooCore

struct TextVisualLine {
  let range: NSRange
  let rect: NSRect
  let end: Int
}

extension BlockTextView {
  /// TextKit insertion geometry also works when the caret is outside the
  /// visible clip view, where NSTextInputClient's screen rectangle may be empty.
  func insertionRect(at offset: Int) -> NSRect? {
    guard let manager = layoutManager else { return nil }
    let lines = visualLines()
    guard !lines.isEmpty else { return nil }
    let length = (string as NSString).length
    let position = min(length, max(0, offset))
    let line = lines[visualLineIndex(at: position, in: lines)]
    if line.range.length == 0 {
      return NSRect(x: line.rect.minX, y: line.rect.minY, width: 1, height: line.rect.height)
    }
    let probe = min(max(line.range.location, position), NSMaxRange(line.range) - 1)
    let count = manager.getLineFragmentInsertionPoints(
      forCharacterAt: probe,
      alternatePositions: false, inDisplayOrder: false, positions: nil, characterIndexes: nil)
    guard count > 0 else { return nil }
    var positions = [CGFloat](repeating: 0, count: count)
    var indices = [Int](repeating: 0, count: count)
    _ = manager.getLineFragmentInsertionPoints(
      forCharacterAt: probe,
      alternatePositions: false, inDisplayOrder: false, positions: &positions,
      characterIndexes: &indices)
    guard let index = indices.firstIndex(of: position) else { return nil }
    return NSRect(
      x: line.rect.minX + positions[index], y: line.rect.minY, width: 1, height: line.rect.height)
  }

  func visualLines() -> [TextVisualLine] {
    guard let manager = layoutManager, let container = textContainer else { return [] }
    manager.ensureLayout(for: container)
    let value = string as NSString
    var result: [TextVisualLine] = []
    var glyph = 0
    while glyph < manager.numberOfGlyphs {
      var glyphs = NSRange()
      let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
      let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      var end = NSMaxRange(characters)
      while end > characters.location
        && [10, 13, 0x2028, 0x2029].contains(value.character(at: end - 1))
      { end -= 1 }
      result.append(TextVisualLine(range: characters, rect: rect, end: end))
      guard NSMaxRange(glyphs) > glyph else { break }
      glyph = NSMaxRange(glyphs)
    }
    if result.isEmpty || result.last!.end < value.length {
      let extra = manager.extraLineFragmentRect
      result.append(
        TextVisualLine(
          range: NSRange(location: value.length, length: 0),
          rect: NSRect(
            x: textContainerOrigin.x, y: textContainerOrigin.y + extra.minY,
            width: max(1, bounds.width), height: max(20, extra.height)), end: value.length))
    }
    return result
  }
  func visualLineIndex(at offset: Int, in lines: [TextVisualLine]) -> Int {
    if selectionAffinity == .upstream,
      let index = lines.indices.last(where: {
        lines[$0].end == offset && lines[$0].range.location < offset
      })
    {
      return index
    }
    return lines.indices.last(where: { lines[$0].range.location <= offset }) ?? 0
  }
  func insertionOffset(on line: TextVisualLine, x: CGFloat) -> Int {
    let index = characterIndexForInsertion(at: NSPoint(x: x, y: line.rect.midY))
    let clamped = min(line.end, max(line.range.location, index))
    // AppKit hit testing normally returns a grapheme boundary; retain that
    // guarantee when clamping a line containing a surrogate or combining mark.
    guard clamped < (string as NSString).length else { return clamped }
    return max(
      line.range.location,
      (string as NSString).rangeOfComposedCharacterSequence(at: clamped).location)
  }
}

struct TableSelectionPoint: Equatable {
  var row: Int
  var column: Int
  init(_ cell: TableGrid.Cell) {
    row = cell.row
    column = cell.column
  }
}

extension NativeApp {
  func selectTableCells(path: [Int], model: TableGrid, anchor: TableGrid.Cell, head: TableGrid.Cell, reveal: Bool = true)
  {
    guard let grid = tableViews[path] else { return }
    var top = min(anchor.row, head.row)
    var bottom = max(anchor.row + anchor.rowSpan - 1, head.row + head.rowSpan - 1)
    var left = min(anchor.column, head.column)
    var right = max(anchor.column + anchor.columnSpan - 1, head.column + head.columnSpan - 1)
    var expanded = true
    while expanded {
      expanded = false
      for cell in model.cells
      where cell.row <= bottom && cell.row + cell.rowSpan > top && cell.column <= right
        && cell.column + cell.columnSpan > left
      {
        let bounds = (
          min(top, cell.row), max(bottom, cell.row + cell.rowSpan - 1), min(left, cell.column),
          max(right, cell.column + cell.columnSpan - 1)
        )
        if bounds != (top, bottom, left, right) {
          (top, bottom, left, right) = bounds
          expanded = true
        }
      }
    }
    focused?.unmarkText()
    clearDocumentSelection()
    clearMediaSelection()
    clearTableSelection()
    focused = nil
    window.makeFirstResponder(grid)
    selectedTableView = grid
    selectedTableCells = TableCellSelection(
      path: path, rows: top...bottom, columns: left...right, anchor: TableSelectionPoint(anchor),
      head: TableSelectionPoint(head))
    grid.selectCells(rows: top...bottom, columns: left...right)
    if reveal, let region = grid.regions.first(where: {
      $0.cell.row == head.row && $0.cell.column == head.column
    }) {
      region.view.scrollToVisible(region.view.bounds)
    }
    refreshFormatTools()
  }
  func adjacentCell(_ cell: TableGrid.Cell, in grid: TableGrid, horizontal: Bool, forward: Bool)
    -> TableGrid.Cell?
  {
    grid.cell(
      row: horizontal ? cell.row : (forward ? cell.row + cell.rowSpan : cell.row - 1),
      column: horizontal ? (forward ? cell.column + cell.columnSpan : cell.column - 1) : cell.column
    )
  }
  func moveSelectedCells(horizontal: Bool, forward: Bool, extending: Bool) {
    guard let selection = selectedTableCells, let context = selectedTableContext(),
      let head = selection.head.flatMap({ context.grid.cell(row: $0.row, column: $0.column) })
        ?? context.grid.cell(row: selection.rows.upperBound, column: selection.columns.upperBound),
      let anchor = selection.anchor.flatMap({ context.grid.cell(row: $0.row, column: $0.column) })
        ?? context.grid.cell(row: selection.rows.lowerBound, column: selection.columns.lowerBound)
    else { return }
    if extending {
      if let next = adjacentCell(head, in: context.grid, horizontal: horizontal, forward: forward) {
        selectTableCells(path: context.path, model: context.grid, anchor: anchor, head: next)
      }
    } else if let session = current,
      let position = try? DocumentModel.position(
        in: session.document, path: context.path + [head.row, head.childIndex], offset: 0)
    {
      selectNearDocumentPosition(position - 1, forward: forward)
    }
  }
  @discardableResult func selectNearDocumentPosition(_ position: Int, forward: Bool) -> Bool {
    guard let session = current else { return false }
    struct Candidate {
      let position: Int
      let path: [Int]?
      let offset: Int
      let media: NativeMediaCard?
    }
    func candidates(_ forward: Bool) -> [Candidate] {
      var result: [Candidate] = []
      for entry in session.textBlocks {
        guard forward ? position <= entry.start + entry.length : position >= entry.start else { continue }
        let target = min(entry.start + entry.length, max(entry.start, position))
        result.append(
          Candidate(position: target, path: entry.path, offset: target - entry.start, media: nil))
      }
      for card in mediaViews {
        guard let range = mediaRange(card.path),
          forward ? range.from >= position : range.to <= position
        else { continue }
        result.append(
          Candidate(position: forward ? range.from : range.to, path: nil, offset: 0, media: card))
      }
      return result.sorted { abs($0.position - position) < abs($1.position - position) }
    }
    guard let target = candidates(forward).first ?? candidates(!forward).first else { return false }
    if let path = target.path {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: target.offset, length: 0)))
    } else if let media = target.media {
      selectMedia(media.path)
      media.scrollToVisible(media.bounds)
    }
    return true
  }

  func moveAtTableBoundary(
    _ text: BlockTextView, horizontal: Bool, forward: Bool, extending: Bool, atVisualEdge: Bool
  ) -> Bool {
    guard atVisualEdge, let context = tableContext(text), let range = activeDocumentRange() else {
      return false
    }
    let prefix = context.path + [context.cell.row, context.cell.childIndex]
    let values = textViews.filter { $0.nodePath.starts(with: prefix) }
    guard (forward ? values.last : values.first) === text else { return false }
    guard atCellContentEdge(text, context: context, forward: forward) else { return false }
    if extending {
      guard
        let next = adjacentCell(
          context.cell, in: context.grid, horizontal: horizontal, forward: forward)
      else { return false }
      selectTableCells(path: context.path, model: context.grid, anchor: context.cell, head: next)
      return true
    }
    guard !horizontal, range.from == range.to else { return false }
    guard let session = current else { return false }
    if let next = adjacentCell(context.cell, in: context.grid, horizontal: false, forward: forward),
      let position = try? DocumentModel.position(
        in: session.document, path: context.path + [next.row, next.childIndex], offset: 0)
    {
      selectNearDocumentPosition(position - 1, forward: true)
      return true
    }
    // At the first/last row, leave the whole table, not the neighboring column.
    if let inside = try? DocumentModel.position(in: session.document, path: context.path, offset: 0)
    {
      let edge = inside - 1 + (forward ? DocumentModel.nodeSize(context.grid.table) : 0)
      selectNearDocumentPosition(edge, forward: forward)
    }
    return true
  }
  func atCellContentEdge(_ text: BlockTextView, context: TableContext, forward: Bool) -> Bool {
    guard let session = current else { return false }
    for depth in (context.path.count + 2)..<text.nodePath.count {
      let parent = session.document.node(at: Array(text.nodePath.prefix(depth)))
      if text.nodePath[depth] != (forward ? parent.children.count - 1 : 0) { return false }
    }
    return true
  }

  func moveVertically(_ origin: BlockTextView, forward: Bool, extending: Bool) -> Bool {
    guard !origin.hasMarkedText(), let session = current,
      textViews.contains(where: { $0 === origin }), let selection = activeDocumentRange()
    else { return false }
    window.contentView?.layoutSubtreeIfNeeded()
    guard let canvas = editorScroll.documentView else { return false }
    let entries = session.textBlocks
    guard let originEntry = entries.first(where: { $0.path == origin.nodePath }) else {
      return false
    }
    let originOffset = min(originEntry.length, max(0, selection.head - originEntry.start))
    let screenCaret = origin.firstRect(
      forCharacterRange: NSRange(location: originOffset, length: 0), actualRange: nil)
    if originEntry.node.type == "codeBlock" && verticalCodeColumn?.path != origin.nodePath {
      verticalCodeColumn = (
        origin.nodePath, origin.convert(window.convertFromScreen(screenCaret), from: nil).minX
      )
    }
    // Chromium moves from the directional edge of a nonempty range, retaining
    // the horizontal position of its active head even for a backward selection.
    let sourcePosition =
      !extending && selection.from != selection.to
      ? (forward ? selection.to : selection.from) : selection.head
    let source = point(for: sourcePosition)
    if let index = source?.path.first { ensureParagraph(at: [index + (forward ? 1 : -1)]) }
    let text = textViews.first { $0.nodePath == source?.path } ?? origin
    guard let entry = entries.first(where: { $0.path == text.nodePath }) else { return false }
    let offset = min(entry.length, max(0, sourcePosition - entry.start))
    let lines = text.visualLines()
    guard !lines.isEmpty else { return false }
    let lineIndex = text.visualLineIndex(at: offset, in: lines)
    let nextLine = lineIndex + (forward ? 1 : -1)
    let caret = canvas.convert(window.convertFromScreen(screenCaret), from: nil)
    let preferredX = verticalPreferredX ?? caret.minX
    let mediaHead =
      extending && documentSelection != nil
      ? mediaViews.first { card in
        guard let range = mediaRange(card.path) else { return false }
        return selection.head == range.from || selection.head == range.to
      } : nil
    isMovingVertically = true
    defer {
      isMovingVertically = false
      verticalPreferredX = preferredX
    }
    func clampedHead(_ position: Int) -> Int {
      guard extending else { return position }
      if selection.head > selection.anchor && position < selection.anchor
        || selection.head < selection.anchor && position > selection.anchor
      {
        return selection.anchor
      }
      return position
    }
    if mediaHead == nil
      && moveAtTableBoundary(
        text, horizontal: false, forward: forward, extending: extending,
        atVisualEdge: !lines.indices.contains(nextLine))
    {
      return true
    }
    func move(to target: BlockTextView, line: TextVisualLine) {
      let localX =
        verticalCodeColumn?.path == target.nodePath
        ? verticalCodeColumn!.x : target.convert(NSPoint(x: preferredX, y: 0), from: canvas).x
      let targetOffset = target.insertionOffset(on: line, x: localX)
      guard
        let position = try? DocumentModel.position(
          in: session.document, path: target.nodePath, offset: targetOffset)
      else { return }
      if clampedHead(position) != position {
        applyDocumentSelection(DocumentSelection(anchor: selection.anchor, head: selection.anchor))
        if let focused { focused.scrollRangeToVisible(focused.selectedRange()) }
        return
      }
      if extending {
        applyDocumentSelection(DocumentSelection(anchor: selection.anchor, head: position))
      } else {
        restoreSelection(
          EditorSelection(path: target.nodePath, range: NSRange(location: targetOffset, length: 0)))
      }
      if focused === target {
        updatingDocumentSelection = true
        target.setSelectedRange(
          target.selectedRange(), affinity: targetOffset == line.end ? .upstream : .downstream,
          stillSelecting: false)
        updatingDocumentSelection = false
      }
      if let focused { focused.scrollRangeToVisible(focused.selectedRange()) }
    }
    if mediaHead == nil && lines.indices.contains(nextLine) {
      move(to: text, line: lines[nextLine])
      return true
    }
    let currentRect =
      mediaHead.map { canvas.convert($0.bounds, from: $0) }
      ?? canvas.convert(lines[lineIndex].rect, from: text)
    let cellScope: [Int]? =
      mediaHead == nil
      ? tableContext(text).flatMap { context in
        atCellContentEdge(text, context: context, forward: forward)
          ? nil : context.path + [context.cell.row, context.cell.childIndex]
      } : nil
    var candidates: [(BlockTextView, TextVisualLine, NSRect)] = []
    for target in textViews where target !== text || mediaHead != nil {
      if let cellScope, !target.nodePath.starts(with: cellScope) { continue }
      for line in target.visualLines() {
        let rect = canvas.convert(line.rect, from: target)
        if forward ? rect.midY > currentRect.maxY : rect.midY < currentRect.minY {
          candidates.append((target, line, rect))
        }
      }
    }
    candidates.sort {
      let a = abs($0.2.midY - currentRect.midY)
      let b = abs($1.2.midY - currentRect.midY)
      if abs(a - b) > 1 { return a < b }
      func distance(_ rect: NSRect) -> CGFloat {
        max(rect.minX - preferredX, preferredX - rect.maxX, 0)
      }
      return distance($0.2) < distance($1.2)
    }
    let target = candidates.first
    let media = mediaViews.compactMap { card -> (NativeMediaCard, NSRect)? in
      if let cellScope, !card.path.starts(with: cellScope) { return nil }
      let rect = canvas.convert(card.bounds, from: card)
      return (forward ? rect.minY >= currentRect.maxY : rect.maxY <= currentRect.minY)
        ? (card, rect) : nil
    }.min { abs($0.1.midY - currentRect.midY) < abs($1.1.midY - currentRect.midY) }
    if let media,
      target == nil || (forward ? media.1.minY < target!.2.minY : media.1.maxY > target!.2.maxY),
      let range = mediaRange(media.0.path)
    {
      if extending {
        applyDocumentSelection(
          DocumentSelection(
            anchor: selection.anchor, head: clampedHead(forward ? range.to : range.from)))
      } else {
        selectMedia(media.0.path)
        media.0.scrollToVisible(media.0.bounds)
      }
    } else if let target {
      move(to: target.0, line: target.1)
    } else {
      let position = entry.start + (forward ? entry.length : 0)
      applyDocumentSelection(
        DocumentSelection(
          anchor: extending ? selection.anchor : position, head: clampedHead(position)))
    }
    return true
  }
}
