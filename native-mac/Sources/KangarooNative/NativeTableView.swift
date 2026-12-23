import AppKit
import KangarooCore

final class TableSelectionOverlay: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NativeTableGridView: NSGridView, NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(cut(_:)) || item.action == #selector(paste(_:)) { return editable }
    return true
  }
  var onCopy: ((Bool) -> Void)?
  var onPaste: (() -> Void)?
  var onDelete: (() -> Void)?
  var onEnter: (() -> Void)?
  var onTab: ((Bool) -> Bool)?
  var onArrow: ((Bool, Bool, Bool) -> Void)?
  var onTyping: ((NSEvent) -> Void)?
  var editable = true
  @objc func copy(_ sender: Any?) { onCopy?(false) }
  @objc func cut(_ sender: Any?) { if editable { onCopy?(true) } }
  @objc func paste(_ sender: Any?) { if editable { onPaste?() } }
  var onDocumentNavigation: ((DocumentNavigation) -> Bool)?
  override func keyDown(with event: NSEvent) {
    if let action = DocumentNavigation.key(event), onDocumentNavigation?(action) == true { return }
    if [51, 117].contains(event.keyCode) {
      if editable { onDelete?() }
      return
    }
    if [123, 124, 125, 126].contains(event.keyCode), !event.modifierFlags.contains(.command),
      !event.modifierFlags.contains(.option)
    {
      onArrow?(
        [123, 124].contains(event.keyCode), [124, 125].contains(event.keyCode),
        event.modifierFlags.contains(.shift))
      return
    }
    if event.keyCode == 48, onTab?(event.modifierFlags.contains(.shift)) == true { return }
    if event.keyCode == 36 {
      onEnter?()
      return
    }
    if editable, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
      let scalar = event.characters?.unicodeScalars.first, scalar.value >= 32,
      !(0xF700...0xF8FF).contains(scalar.value)
    {
      onTyping?(event)
      return
    }
    super.keyDown(with: event)
  }
  var resizeHandles: [NativeTableResizeHandle] = []
  override func layout() {
    super.layout()
    var edge: CGFloat = 0
    for (index, handle) in resizeHandles.enumerated() where widths.indices.contains(index) {
      edge += widths[index]
      handle.frame = NSRect(x: edge - 8, y: 0, width: 8, height: bounds.height)
      handle.setAccessibilityValue(Int(index == widths.count - 1 ? widths.reduce(0, +) : widths[index]))
      edge += columnSpacing
    }
  }
  var widths: [CGFloat] = []
  var boxWidths: [(column: Int, span: Int, constraint: NSLayoutConstraint)] = []
  var storedWidths: [Int] = []
  var automaticWidth = false
  var onResize: (([Int]) -> Void)?
  var onBeginResize: (() -> Bool)?
  var canContinueResize: (() -> Bool)?
  var isResizing: Bool { drag != nil }
  private var escapeMonitor: Any?
  private var resizeObservers: [NSObjectProtocol] = []
  var onPointerSelection: ((NSEvent, Bool) -> Bool)?
  var onPointerEnd: (() -> Void)?
  private var trackingSelection = false
  struct Region {
    let cell: TableGrid.Cell
    let view: NSView
    let selectionOverlay: TableSelectionOverlay
  }
  var regions: [Region] = []
  var onCellSelection: ((ClosedRange<Int>, ClosedRange<Int>) -> Void)?
  var contextMenu: (() -> NSMenu?)?
  var clipboardMenu: (() -> NSMenu?)?
  private var selectionAnchor: Region?
  private(set) var selectionHead: Region?
  var selectionStart: Region? { selectionAnchor }
  override var acceptsFirstResponder: Bool { true }
  override func menu(for event: NSEvent) -> NSMenu? {
    if let menu = clipboardMenu?() { return menu }
    let menu = contextMenu?() ?? NSMenu()
    if window?.firstResponder === self {
      menu.insertItem(.separator(), at: 0)
      for (title, action) in [
        ("粘贴", #selector(paste(_:))), ("剪切", #selector(cut(_:))), ("复制", #selector(copy(_:))),
      ] {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
      }
    }
    return menu
  }
  private func region(at point: NSPoint) -> Region? {
    regions.first { $0.view.bounds.contains($0.view.convert(point, from: self)) }
  }
  func selectCells(rows: ClosedRange<Int>?, columns: ClosedRange<Int>?) {
    for region in regions {
      let selected =
        rows?.contains(region.cell.row) == true && columns?.contains(region.cell.column) == true
      region.selectionOverlay.isHidden = !selected
      // Matches .selectedCell::after in the existing macOS editor. Keep the
      // underlying cell color and border; the overlay never receives input.
      region.selectionOverlay.layer?.backgroundColor =
        NativeTheme.color("accent").withAlphaComponent(0.17).cgColor
    }
  }
  private func extendSelection(to region: Region) {
    guard let anchor = selectionAnchor else { return }
    selectionHead = region
    var top = min(anchor.cell.row, region.cell.row)
    var bottom = max(
      anchor.cell.row + anchor.cell.rowSpan - 1, region.cell.row + region.cell.rowSpan - 1)
    var left = min(anchor.cell.column, region.cell.column)
    var right = max(
      anchor.cell.column + anchor.cell.columnSpan - 1,
      region.cell.column + region.cell.columnSpan - 1)
    var expanded = true
    while expanded {
      expanded = false
      for item in regions
      where item.cell.row <= bottom && item.cell.row + item.cell.rowSpan > top
        && item.cell.column <= right && item.cell.column + item.cell.columnSpan > left
      {
        let bounds = (
          min(top, item.cell.row), max(bottom, item.cell.row + item.cell.rowSpan - 1),
          min(left, item.cell.column), max(right, item.cell.column + item.cell.columnSpan - 1)
        )
        if bounds != (top, bottom, left, right) {
          (top, bottom, left, right) = bounds
          expanded = true
        }
      }
    }
    selectCells(rows: top...bottom, columns: left...right)
    onCellSelection?(top...bottom, left...right)
  }
  private var drag: (column: Int, start: CGFloat, widths: [Int])?

  func cancelResize() {
    guard let drag else { return }
    finishResize(commit: false, original: drag.widths)
  }

  private func finishResize(commit: Bool, original: [Int]) {
    let changed = widths.map { Int($0.rounded()) }
    let valid = canContinueResize?() == true
    drag = nil
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    escapeMonitor = nil
    for observer in resizeObservers { NotificationCenter.default.removeObserver(observer) }
    resizeObservers.removeAll()
    widths = original.map(CGFloat.init)
    applyWidths()
    if commit && valid && changed != original { onResize?(changed) }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow !== window { cancelResize() }
    super.viewWillMove(toWindow: newWindow)
  }

  func fitRowHeights() {
    // NSGridView puts a rowspan's excess into its first row. HTML tables
    // distribute it across the covered rows according to their content heights.
    let measured = regions.map { region -> CGFloat in
      guard let box = region.view as? NSStackView else { return region.view.fittingSize.height }
      let children = box.arrangedSubviews.filter { !$0.isHidden }
      let height = children.reduce(CGFloat(0)) { total, view in
        let intrinsic = view.intrinsicContentSize.height
        return total + (intrinsic == NSView.noIntrinsicMetric ? view.fittingSize.height : intrinsic)
      }
      return box.edgeInsets.top + box.edgeInsets.bottom + height
        + CGFloat(max(0, children.count - 1)) * box.spacing
    }
    var heights = [CGFloat](repeating: 0, count: numberOfRows)
    for (index, region) in regions.enumerated() where region.cell.rowSpan == 1 {
      heights[region.cell.row] = max(heights[region.cell.row], measured[index])
    }
    for index in regions.indices.sorted(by: {
      let a = regions[$0].cell
      let b = regions[$1].cell
      return a.rowSpan == b.rowSpan ? a.row < b.row : a.rowSpan < b.rowSpan
    }) where regions[index].cell.rowSpan > 1 {
      let cell = regions[index].cell
      let range = cell.row..<cell.row + cell.rowSpan
      let total = range.reduce(CGFloat(0)) { $0 + heights[$1] }
      let extra = measured[index] - total
      if extra > 0 {
        let empty = range.filter { heights[$0] == 0 }
        if !empty.isEmpty {
          for row in empty { heights[row] += extra / CGFloat(empty.count) }
        } else {
          for row in range { heights[row] += extra * heights[row] / total }
        }
      }
    }
    for (index, height) in heights.enumerated() {
      if abs(row(at: index).height - height) > 0.01 { row(at: index).height = height }
    }
  }

  func applyWidths() {
    for (index, width) in widths.enumerated() { column(at: index).width = width }
    for box in boxWidths {
      box.constraint.constant =
        widths[box.column..<box.column + box.span].reduce(0, +) + CGFloat(box.span - 1)
        * columnSpacing
    }
    needsLayout = true
    enclosingScrollView?.needsLayout = true
    window?.invalidateCursorRects(for: self)
  }
  private func boundary(at x: CGFloat) -> Int? {
    var edge: CGFloat = 0
    for (index, width) in widths.enumerated() {
      edge += width
      if abs(x - edge) <= 4 { return index }
      edge += columnSpacing
    }
    return nil
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    if onResize != nil, bounds.contains(local), boundary(at: local.x) != nil { return self }
    if let region = region(at: local) {
      let inside = region.view.convert(local, from: self)
      if inside.x < 12 || inside.x > region.view.bounds.width - 12 || inside.y < 8
        || inside.y > region.view.bounds.height - 8
      {
        return self
      }
    }
    return super.hitTest(point)
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    guard onResize != nil else { return }
    var edge: CGFloat = 0
    for width in widths {
      edge += width
      addCursorRect(
        NSRect(x: edge - 4, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
      edge += columnSpacing
    }
  }
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if let column = boundary(at: point.x), onResize != nil {
      guard onBeginResize?() == true else { return }
      drag = (column, point.x, widths.map { Int($0.rounded()) })
      escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, event.keyCode == 53, self.isResizing else { return event }
        self.cancelResize()
        return nil
      }
      if let window {
        for name in [NSWindow.didResignKeyNotification, NSWindow.willStartLiveResizeNotification] {
          resizeObservers.append(
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
              [weak self] _ in
              MainActor.assumeIsolated { self?.cancelResize() }
            })
        }
      }
    } else if onPointerSelection?(event, false) == true {
      trackingSelection = true
    } else if let region = region(at: point) {
      window?.makeFirstResponder(self)
      selectionAnchor = region
      extendSelection(to: region)
    } else {
      super.mouseDown(with: event)
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if trackingSelection {
      _ = onPointerSelection?(event, true)
      _ = autoscroll(with: event)
      return
    }
    guard let drag else {
      if let region = region(at: convert(event.locationInWindow, from: nil)) {
        extendSelection(to: region)
      }
      _ = autoscroll(with: event)
      return
    }
    guard canContinueResize?() == true else {
      cancelResize()
      return
    }
    let delta = Int((convert(event.locationInWindow, from: nil).x - drag.start).rounded())
    widths = TableLayout.resized(drag.widths, boundary: drag.column, delta: delta).map(CGFloat.init)
    applyWidths()
  }
  override func mouseUp(with event: NSEvent) {
    selectionAnchor = nil
    if trackingSelection {
      trackingSelection = false
      onPointerEnd?()
      return
    }
    guard let drag else { return }
    finishResize(commit: true, original: drag.widths)
  }
}

final class NativeTableScrollView: NSScrollView {
  var contentHeight: NSLayoutConstraint?
  override func layout() {
    super.layout()
    guard let grid = documentView as? NativeTableGridView else { return }
    if grid.automaticWidth && !grid.isResizing && contentSize.width > 0 {
      let fitted = TableLayout.fit(grid.storedWidths, to: Double(contentSize.width)).map(
        CGFloat.init)
      if grid.widths != fitted {
        grid.widths = fitted
        grid.applyWidths()
      }
    }
    grid.layoutSubtreeIfNeeded()
    grid.fitRowHeights()
    grid.layoutSubtreeIfNeeded()
    let size = grid.fittingSize
    let target = NSSize(width: max(1, size.width), height: max(1, size.height))
    if grid.frame.size != target { grid.setFrameSize(target) }
    let overflow = target.width > contentSize.width + 0.5
    let scroller =
      overflow && scrollerStyle == .legacy
      ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    let height = target.height + scroller
    if contentHeight?.constant != height { contentHeight?.constant = height }
  }
}

extension NativeApp {
  func renderTable(_ node: JSONValue, path: [Int], into parent: NSStackView, index: Int? = nil) {
    do {
      let model = try TableGrid(node)
      let grid = NativeTableGridView(numberOfColumns: model.columns, rows: model.rows)
      tableViews[path] = grid
      grid.editable = current?.store.warning == nil
      grid.onPointerSelection = { [weak self, weak grid] event, dragging in
        guard let self, let grid else { return false }
        return self.handleTableGridPointer(grid, path: path, event: event, dragging: dragging)
      }
      grid.onPointerEnd = { [weak self] in self?.pointerGesture = nil }
      grid.onCopy = { [weak self] in _ = self?.copyTableSelection(cut: $0) }
      grid.onPaste = { [weak self] in _ = self?.pasteDocument() }
      grid.onDelete = { [weak self] in self?.clearSelectedCells() }
      grid.onEnter = { [weak self] in self?.enterSelectedCell() }
      grid.onTab = { [weak self] in self?.performTableTab(backward: $0) ?? false }
      grid.onDocumentNavigation = { [weak self, weak grid] action in
        guard let self, let grid, self.tableViews[path] === grid else { return false }
        return self.navigateDocument(action)
      }
      grid.onArrow = { [weak self] in
        self?.moveSelectedCells(horizontal: $0, forward: $1, extending: $2)
      }
      grid.onTyping = { [weak self] event in self?.beginTableTyping()?.keyDown(with: event) }
      grid.storedWidths = try TableLayout.storedWidths(node)
      grid.widths = grid.storedWidths.map(CGFloat.init)
      grid.automaticWidth = node["attrs"]["layoutMode"].string != "fixed"
      grid.rowSpacing = 0
      grid.columnSpacing = 0
      grid.xPlacement = .fill
      grid.yPlacement = .fill
      grid.wantsLayer = true
      grid.layer?.backgroundColor = NSColor.clear.cgColor
      grid.layer?.borderColor = NativeTheme.editorDivider.cgColor
      grid.layer?.borderWidth = 1
      grid.layer?.cornerRadius = 5
      grid.layer?.masksToBounds = true
      for cell in model.cells {
        if cell.rowSpan > 1 || cell.columnSpan > 1 {
          grid.mergeCells(
            inHorizontalRange: NSRange(location: cell.column, length: cell.columnSpan),
            verticalRange: NSRange(location: cell.row, length: cell.rowSpan))
        }
        let box = stack(.vertical)
        box.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        box.wantsLayer = true
        box.layer?.backgroundColor =
          (RichText.color(cell.node["attrs"]["backgroundColor"].string)
          ?? (cell.node.type == "tableHeader"
            ? NativeTheme.color("native-table-header-bg") : NSColor.clear))
          .cgColor
        box.layer?.borderWidth = 0.5
        box.layer?.borderColor = NativeTheme.editorDivider.cgColor
        let width = box.widthAnchor.constraint(equalToConstant: 160)
        width.isActive = true
        box.heightAnchor.constraint(greaterThanOrEqualToConstant: 16).isActive = true
        grid.boxWidths.append((cell.column, cell.columnSpan, width))
        for (index, child) in cell.node.children.enumerated() {
          render(child, path: path + [cell.row, cell.childIndex, index], into: box)
        }
        let alignment: NSTextAlignment
        let storedAlignment = cell.node["attrs"]["textAlign"].string
        switch storedAlignment.isEmpty ? cell.node["attrs"]["align"].string : storedAlignment {
        case "center": alignment = .center
        case "right": alignment = .right
        case "justify": alignment = .justified
        default: alignment = .natural
        }
        for text in textViews
        where text.nodePath.starts(with: path + [cell.row, cell.childIndex])
          && tableContext(text)?.path == path
        {
          text.alignment = alignment
        }
        grid.cell(atColumnIndex: cell.column, rowIndex: cell.row).contentView = box
        let overlay = TableSelectionOverlay()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.wantsLayer = true
        overlay.isHidden = true
        overlay.setAccessibilityElement(false)
        box.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
          overlay.leadingAnchor.constraint(equalTo: box.leadingAnchor),
          overlay.trailingAnchor.constraint(equalTo: box.trailingAnchor),
          overlay.topAnchor.constraint(equalTo: box.topAnchor),
          overlay.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        grid.regions.append(.init(cell: cell, view: box, selectionOverlay: overlay))
      }
      grid.applyWidths()
      grid.contextMenu = { [weak self] in self?.tableMenuItem().submenu }
      grid.clipboardMenu = { [weak self] in self?.attachmentCopyContextMenu() }
      grid.onCellSelection = { [weak self, weak grid] rows, columns in
        guard let self, let grid, self.tableViews[path] === grid else { return }
        self.focused?.unmarkText()
        self.focused = nil
        self.clearDocumentSelection()
        self.clearMediaSelection()
        if self.selectedTableView !== grid { self.clearTableSelection() }
        self.selectedTableView = grid
        self.selectedTableCells = TableCellSelection(
          path: path, rows: rows, columns: columns,
          anchor: grid.selectionStart.map { TableSelectionPoint($0.cell) },
          head: grid.selectionHead.map { TableSelectionPoint($0.cell) })
        self.refreshFormatTools()
      }
      if current?.store.warning == nil {
        var resizeDocument: JSONValue?
        weak var resizeSession: Session?
        grid.onBeginResize = { [weak self, weak grid] in
          guard let self, let grid, self.tableViews[path] === grid else { return false }
          self.focused?.unmarkText()
          guard self.tableViews[path] === grid, let session = self.current else { return false }
          resizeSession = session
          resizeDocument = session.document
          return true
        }
        grid.canContinueResize = { [weak self, weak grid] in
          guard let self, let grid else { return false }
          return self.tableViews[path] === grid && self.current === resizeSession
            && self.current?.document == resizeDocument
        }
        grid.onResize = { [weak self, weak grid] widths in
          guard let self, let grid, grid.canContinueResize?() == true, let session = self.current
          else { return }
          do {
            let table = try TableLayout.applying(widths, to: session.document.node(at: path))
            var document = session.document
            document.replace(at: path, with: table)
            self.change(document, session: session, rerender: true)
          } catch { self.show(error) }
        }
      }
      configureResizeHandles(grid, path: path)
      let scroll = NativeTableScrollView()
      scroll.documentView = grid
      scroll.hasHorizontalScroller = true
      scroll.hasVerticalScroller = false
      scroll.drawsBackground = false
      scroll.contentView.drawsBackground = false
      scroll.autohidesScrollers = true
      scroll.contentHeight = scroll.heightAnchor.constraint(equalToConstant: 90)
      scroll.contentHeight?.isActive = true
      parent.insertArrangedSubview(scroll, at: index ?? parent.arrangedSubviews.count)
      scroll.widthAnchor.constraint(
        equalTo: parent.widthAnchor, constant: -(parent.edgeInsets.left + parent.edgeInsets.right)
      ).isActive = true
      scroll.needsLayout = true
    } catch {
      let label = NSTextField(wrappingLabelWithString: "此表格结构需要修复：" + error.localizedDescription)
      parent.insertArrangedSubview(label, at: index ?? parent.arrangedSubviews.count)
    }
  }
}
