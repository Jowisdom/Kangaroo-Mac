import AppKit
import KangarooCore

/// Keyboard counterpart of the table boundary's existing pointer resize target.
final class NativeTableResizeHandle: NSView {
  weak var grid: NativeTableGridView?
  var column = 0
  var onMoveFocus: ((Bool) -> Void)?
  var onResizeKeyboard: ((Int) -> Void)?
  override var acceptsFirstResponder: Bool { grid?.editable == true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
  override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
  override func draw(_ dirtyRect: NSRect) {
    guard window?.firstResponder === self else { return }
    NativeTheme.color("accent").setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 2, yRadius: 2).fill()
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 48 { onMoveFocus?(event.modifierFlags.contains(.shift)); return }
    if [123, 124].contains(event.keyCode) {
      onResizeKeyboard?((event.keyCode == 123 ? -1 : 1) * (event.modifierFlags.contains(.shift) ? 1 : 10))
      return
    }
    // The original resize handle does not forward typing to the document.
  }
}

extension NativeApp {
  var tableResizeHandles: [NativeTableResizeHandle] {
    // A nested table's controls precede its containing table's controls in DOM order.
    tableViews.keys.sorted { a, b in
      if a == b { return false }
      if a.starts(with: b) { return true }
      if b.starts(with: a) { return false }
      return a.lexicographicallyPrecedes(b)
    }.flatMap { tableViews[$0]?.resizeHandles ?? [] }
  }
  func configureResizeHandles(_ grid: NativeTableGridView, path: [Int]) {
    guard grid.editable else { return }
    for column in grid.widths.indices {
      let handle = NativeTableResizeHandle()
      handle.grid = grid; handle.column = column
      handle.setAccessibilityElement(true)
      handle.setAccessibilityRole(.slider)
      handle.setAccessibilityLabel(column == grid.widths.count - 1 ? "调整表格宽度" : "调整第 \(column + 1) 列宽")
      handle.onMoveFocus = { [weak self, weak handle] backward in
        guard let self, let handle, let index = self.tableResizeHandles.firstIndex(where: { $0 === handle }) else { return }
        let next = index + (backward ? -1 : 1)
        if self.tableResizeHandles.indices.contains(next) {
          self.window.makeFirstResponder(self.tableResizeHandles[next])
        } else if backward {
          self.restoreSelection(self.selection())
        } else { self.advanceFocusPastEditor(backward: false) }
      }
      handle.onResizeKeyboard = { [weak self, weak grid] delta in
        guard let self, let grid, self.tableViews[path] === grid, grid.onBeginResize?() == true else { return }
        let widths = TableLayout.resized(grid.widths.map { Int($0.rounded()) }, boundary: column, delta: delta)
        grid.onResize?(widths)
        if let updated = self.tableViews[path]?.resizeHandles, updated.indices.contains(column) {
          self.window.makeFirstResponder(updated[column])
        }
      }
      grid.resizeHandles.append(handle)
      grid.addSubview(handle, positioned: .above, relativeTo: nil)
    }
  }
}
