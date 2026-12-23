import AppKit
import KangarooCore

struct TablePointerGesture {
  let context: TableContext
  var selectingCells = false
}

extension NativeApp {
  func handleTableGridPointer(
    _ grid: NativeTableGridView, path: [Int], event: NSEvent, dragging: Bool
  ) -> Bool {
    guard tableViews[path] === grid, let session = current else { return false }
    if dragging {
      guard let gesture = pointerGesture, gesture.session === session,
        gesture.document == session.document
      else { return true }
      return dragTablePointerSelection(event: event)
    }
    guard let target = tablePointerContext(at: event.locationInWindow), target.path == path else {
      return false
    }
    focused?.unmarkText()
    guard tableViews[path] === grid else { return true }
    let anchor = event.modifierFlags.contains(.shift) ? tablePointerAnchor() ?? target : target
    pointerGesture = DocumentPointerGesture(
      session: session, document: session.document,
      start: DocumentSelection(anchor: 0, head: 0), granularity: 1, fixedAnchor: nil,
      table: TablePointerGesture(context: anchor, selectingCells: true))
    return beginTablePointerSelection(event: event)
  }

  func tablePointerContext(at point: NSPoint) -> TableContext? {
    guard let session = current else { return nil }
    // Prefer the innermost table, and respect both the table's clip view and
    // the outer editor viewport. A point outside a table must not snap to it.
    for (path, grid) in tableViews.sorted(by: { $0.key.count > $1.key.count }) {
      for region in grid.regions {
        let local = region.view.convert(point, from: nil)
        guard region.view.bounds.contains(local), region.view.visibleRect.contains(local),
          let model = try? TableGrid(session.document.node(at: path)),
          let cell = model.cell(row: region.cell.row, column: region.cell.column)
        else { continue }
        return TableContext(path: path, grid: model, cell: cell)
      }
    }
    return nil
  }

  func tablePointerAnchor() -> TableContext? {
    if let selection = selectedTableCells, let context = selectedTableContext() {
      let anchor =
        selection.anchor.flatMap { context.grid.cell(row: $0.row, column: $0.column) }
        ?? context.cell
      return TableContext(path: context.path, grid: context.grid, cell: anchor)
    }
    guard let session = current, let anchor = activeDocumentRange()?.anchor,
      let entry = DocumentModel.textBlocks(in: session.document).first(where: {
        $0.start <= anchor && anchor <= $0.start + $0.length
      }), let text = textViews.first(where: { $0.nodePath == entry.path })
    else { return nil }
    return tableContext(text)
  }

  func initialTablePointer(_ origin: BlockTextView, event: NSEvent) -> TablePointerGesture? {
    let start = tableContext(origin)
    if event.modifierFlags.contains(.shift), let anchor = tablePointerAnchor(),
      selectedTableCells != nil || (start != nil && !samePointerCell(start, anchor))
    {
      return TablePointerGesture(context: anchor, selectingCells: true)
    }
    return start.map { TablePointerGesture(context: $0) }
  }

  func samePointerCell(_ first: TableContext?, _ second: TableContext) -> Bool {
    first?.path == second.path && first?.cell.row == second.cell.row
      && first?.cell.column == second.cell.column
  }

  func beginTablePointerSelection(event: NSEvent) -> Bool {
    guard let gesture = pointerGesture, let table = gesture.table,
      table.selectingCells || gesture.granularity == 3
    else { return false }
    let target = tablePointerContext(at: event.locationInWindow)
    let head = target?.path == table.context.path ? target!.cell : table.context.cell
    selectTableCells(
      path: table.context.path, model: table.context.grid,
      anchor: table.context.cell, head: head)
    return true
  }

  func dragTablePointerSelection(event: NSEvent) -> Bool {
    guard let gesture = pointerGesture, let table = gesture.table else { return false }
    let target = tablePointerContext(at: event.locationInWindow)
    guard table.selectingCells || !samePointerCell(target, table.context) else {
      return gesture.granularity == 3
    }
    startTableAutoScroll()
    // Once a rectangular drag starts, leaving its table retains the last
    // rectangle. Leaving before it starts selects only the original cell.
    guard target?.path == table.context.path || !table.selectingCells else { return true }
    let head = target?.path == table.context.path ? target!.cell : table.context.cell
    pointerGesture?.table?.selectingCells = true
    selectTableCells(
      path: table.context.path, model: table.context.grid,
      anchor: table.context.cell, head: head)
    return true
  }
}

extension NativeApp {
  private func startTableAutoScroll() {
    guard tableScrollTimer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self, NSEvent.pressedMouseButtons & 1 != 0, self.window.isKeyWindow,
          self.pointerGesture?.table != nil else {
          timer.invalidate()
          self?.tableScrollTimer = nil
          return
        }
        self.scrollTableSelection(at: self.window.mouseLocationOutsideOfEventStream)
      }
    }
    tableScrollTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .eventTracking)
  }

  // A stationary pointer generates no drag events. Advance the outer document
  // and the inner table independently, then hit-test the newly exposed cell.
  func scrollTableSelection(at location: NSPoint) {
    guard let gesture = pointerGesture, let anchor = gesture.table?.context,
      let session = current, gesture.session === session, gesture.document == session.document,
      let grid = tableViews[anchor.path], let inner = grid.enclosingScrollView,
      let canvas = editorScroll.documentView else { return }
    let clip = editorScroll.contentView
    let local = clip.convert(location, from: nil)
    let horizontal = inner.contentView
    let x = horizontal.convert(location, from: nil).x
    func step(_ value: CGFloat, _ minValue: CGFloat, _ maxValue: CGFloat) -> CGFloat {
      let zone: CGFloat = 24
      if value < minValue + zone { return -min(36, ceil((minValue + zone - value) * 0.6)) }
      if value > maxValue - zone { return min(36, ceil((value + zone - maxValue) * 0.6)) }
      return 0
    }
    let dy = step(local.y, clip.bounds.minY, clip.bounds.maxY)
    let dx = step(x, horizontal.bounds.minX, horizontal.bounds.maxX)
    guard dx != 0 || dy != 0 else { return }
    let region = grid.convert(grid.bounds, to: canvas)
    let top = max(0, region.minY)
    let bottom = min(canvas.bounds.height, region.maxY) - clip.bounds.height
    let currentY = clip.bounds.minY
    if (dy > 0 && currentY < bottom) || (dy < 0 && currentY > top) {
      scrollDocument(to: dy > 0 ? min(bottom, currentY + dy) : max(top, currentY + dy))
    }
    if dx != 0 {
      let maxX = max(0, grid.bounds.width - horizontal.bounds.width)
      horizontal.scroll(to: NSPoint(x: max(0, min(maxX, horizontal.bounds.minX + dx)), y: horizontal.bounds.minY))
      inner.reflectScrolledClipView(horizontal)
    }
    let visible = grid.visibleRect.insetBy(dx: 3, dy: 3)
    guard !visible.isEmpty else { return }
    let point = grid.convert(location, from: nil)
    let hit = NSPoint(x: max(visible.minX, min(point.x, visible.maxX)), y: max(visible.minY, min(point.y, visible.maxY)))
    guard let cell = grid.regions.first(where: { $0.view.convert($0.view.bounds, to: grid).contains(hit) })?.cell,
      selectedTableCells?.head?.row != cell.row || selectedTableCells?.head?.column != cell.column else { return }
    pointerGesture?.table?.selectingCells = true
    selectTableCells(path: anchor.path, model: anchor.grid, anchor: anchor.cell, head: cell, reveal: false)
  }
}
