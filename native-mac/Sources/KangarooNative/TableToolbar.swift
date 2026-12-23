import AppKit
import KangarooCore

final class TableSizeButton: ThemedButton {
  var onHover: (() -> Void)?
  var onExit: (() -> Void)?
  var onPress: (() -> Void)?
  var onArrow: ((UInt16) -> Void)?
  var highlightedCell = false
  var currentCell = false
  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { currentCell }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    target = self
    action = #selector(activate)
    setButtonType(.momentaryPushIn)
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func activate() { onPress?() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  override func mouseEntered(with event: NSEvent) { onHover?() }
  override func mouseExited(with event: NSEvent) { onExit?() }
  override func mouseDown(with event: NSEvent) {
    onHover?()
    super.mouseDown(with: event)
  }
  override func becomeFirstResponder() -> Bool {
    onHover?()
    needsDisplay = true
    return super.becomeFirstResponder()
  }
  override func keyDown(with event: NSEvent) {
    if [123, 124, 125, 126].contains(event.keyCode) {
      onArrow?(event.keyCode)
      return
    }
    if [36, 49, 76].contains(event.keyCode) {
      onPress?()
      return
    }
    super.keyDown(with: event)
  }
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
    let accent = NativeTheme.color("accent-strong")
    (currentCell ? accent : highlightedCell ? accent.withAlphaComponent(0.23)
      : NativeTheme.color("panel-soft")).setFill()
    path.fill()
    (currentCell || highlightedCell ? accent : NativeTheme.color("text-soft").withAlphaComponent(0.46)).setStroke()
    path.lineWidth = currentCell ? 2 : 1
    path.stroke()
    if showsKeyboardFocus {
      let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 2, yRadius: 2)
      (currentCell ? NativeTheme.contrastingInk(for: accent) : accent).setStroke()
      ring.lineWidth = 2
      ring.stroke()
    }
  }
  @objc override func accessibilityPerformPress() -> Bool {
    onPress?()
    return true
  }
}

final class NativeTablePanel: NSViewController, NSPopoverDelegate, NSTextFieldDelegate {
  weak var owner: NativeApp?
  weak var session: Session?
  weak var anchor: NSView?
  let document: JSONValue
  let savedSelection: EditorSelection?
  let context: TableContext?
  let keyboardOpened: Bool
  let content = NSStackView()
  let heading = NSTextField(labelWithString: "")
  let error = NSTextField(wrappingLabelWithString: "")
  let rowInput = NSTextField(string: "3")
  let columnInput = NSTextField(string: "3")
  let widthInput = NSTextField(string: "")
  var buttons: [String: PopoverActionButton] = [:]
  var sizeButtons: [TableSizeButton] = []
  var pickedRows = 3
  var pickedColumns = 3
  var mode = "insert"
  var custom = false

  init(owner: NativeApp, session: Session, anchor: NSView) {
    self.owner = owner
    self.session = session
    self.anchor = anchor
    document = session.document
    savedSelection = owner.selection()
    context = owner.selectedTableContext() ?? owner.tableContext()
    keyboardOpened = NSApp.currentEvent?.type == .keyDown
    super.init(nibName: nil, bundle: nil)
    mode = context == nil ? "insert" : "edit"
  }
  required init?(coder: NSCoder) { fatalError() }
  override func loadView() {
    view = toolbarPanelSurface()
    view.frame = NSRect(x: 0, y: 0, width: 236, height: 440)
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = 2
    content.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
      content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
      content.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      content.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -6),
    ])
    error.font = .systemFont(ofSize: 11)
    error.textColor = NativeTheme.color("danger")
    error.setAccessibilityRole(.staticText)
    heading.textColor = NativeTheme.color("text-soft")
    heading.heightAnchor.constraint(equalToConstant: 25).isActive = true
    error.preferredMaxLayoutWidth = 216
    error.widthAnchor.constraint(lessThanOrEqualToConstant: 216).isActive = true
    for (field, title) in [(rowInput, "行数（含表头）"), (columnInput, "列数"), (widthInput, "当前列宽（px）")] {
      field.delegate = self
      field.font = .systemFont(ofSize: 12)
      field.textColor = NativeTheme.color("text")
      field.backgroundColor = NativeTheme.color("panel-soft")
      field.setAccessibilityLabel(NativeLanguage.text(title))
      field.widthAnchor.constraint(equalToConstant: 86).isActive = true
      field.heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    build()
  }
  var isCurrent: Bool {
    guard let owner, let session else { return false }
    return owner.current === session && session.document == document && session.store.warning == nil
      && owner.tablePanel === self && owner.formatPopover?.isShown == true
  }
  func refreshValidity() { if !isCurrent { dismiss() } }
  func observePresentation() {
    guard let owner else { return }
    let center = NotificationCenter.default
    for name in [NSWindow.willStartLiveResizeNotification, NSWindow.didResizeNotification] {
      center.addObserver(
        self, selector: #selector(presentationChanged), name: name, object: owner.window)
    }
    center.addObserver(
      self, selector: #selector(presentationChanged),
      name: NSApplication.didResignActiveNotification, object: NSApp)
    center.addObserver(
      self, selector: #selector(presentationChanged),
      name: NSView.boundsDidChangeNotification, object: owner.editorScroll.contentView)
  }
  @objc private func presentationChanged(_ notification: Notification) { dismiss() }
  func popoverDidClose(_ notification: Notification) {
    NotificationCenter.default.removeObserver(self)
    guard let owner, owner.tablePanel === self else { return }
    owner.tablePanel = nil
    if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.keyCode == 53 { restoreFocus() }
  }
  func restoreFocus() {
    guard let owner, owner.current === session, session?.document == document else { return }
    if keyboardOpened, let anchor {
      owner.window.makeFirstResponder(anchor)
    } else {
      owner.restoreSelection(savedSelection)
    }
  }
  func dismiss(restore: Bool = false) {
    guard owner?.formatPopover?.contentViewController === self else { return }
    owner?.formatPopover?.close()
    if restore { restoreFocus() }
  }
  private func dimensions(rows: Int, columns: Int) -> String {
    if NativeLanguage.current == "en" {
      return "\(columns) \(columns == 1 ? "column" : "columns") × \(rows) \(rows == 1 ? "row" : "rows")"
    }
    return "\(columns) 列 × \(rows) 行"
  }

  func restoreCustomPreview() {
    if mode == "insert", custom, let rows = integer(rowInput, range: 1...100),
       let columns = integer(columnInput, range: 1...30) {
      pick(rows, columns)
    }
  }
  func controlTextDidChange(_ notification: Notification) {
    restoreCustomPreview()
    if !error.isHidden {
      error.stringValue = ""
      error.isHidden = true
      resize()
    }
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      dismiss(restore: true)
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      if mode == "layout" { applyWidth() } else { insertCustom() }
      return true
    }
    return false
  }
  func action(
    _ key: String, title: String, symbol: String? = nil, enabled: Bool = true,
    active: Bool = false, danger: Bool = false, perform: @escaping () -> Void
  ) {
    let button = PopoverActionButton(NativeLanguage.text(title), action: perform)
    button.alignment = .left
    button.font = .systemFont(ofSize: 13)
    button.isEnabled = enabled
    button.danger = danger
    button.state = active ? .on : .off
    button.identifier = NSUserInterfaceItemIdentifier("table-" + key)
    if let symbol {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.imagePosition = .imageLeading
    }
    content.addArrangedSubview(button)
    button.widthAnchor.constraint(equalToConstant: 224).isActive = true
    button.heightAnchor.constraint(equalToConstant: 31).isActive = true
    button.isPrimaryAction = ["insert", "columnWidth"].contains(key)
    buttons[key] = button
  }
  func divider() {
    let gap = NSView()
    let separator = ChromeSeparator(.bottom)
    separator.translatesAutoresizingMaskIntoConstraints = false
    gap.addSubview(separator)
    content.addArrangedSubview(gap)
    NSLayoutConstraint.activate([
      gap.widthAnchor.constraint(equalToConstant: 224),
      gap.heightAnchor.constraint(equalToConstant: 5),
      separator.leadingAnchor.constraint(equalTo: gap.leadingAnchor, constant: 5),
      separator.trailingAnchor.constraint(equalTo: gap.trailingAnchor, constant: -5),
      separator.centerYAnchor.constraint(equalTo: gap.centerYAnchor),
      separator.heightAnchor.constraint(equalToConstant: 1),
    ])
  }
  func field(_ input: NSTextField, title: String) {
    let row = NSStackView()
    row.orientation = .horizontal
    row.spacing = 4
    let label = NSTextField(labelWithString: NativeLanguage.text(title))
    label.font = .systemFont(ofSize: 12)
    label.textColor = NativeTheme.color("text")
    row.addArrangedSubview(label)
    row.addArrangedSubview(input)
    label.widthAnchor.constraint(equalToConstant: 126).isActive = true
    content.addArrangedSubview(row)
  }
  func build() {
    content.arrangedSubviews.forEach {
      content.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }
    buttons = [:]
    sizeButtons = []
    error.stringValue = ""
    error.isHidden = true
    heading.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    heading.stringValue =
      context.map { dimensions(rows: $0.grid.rows, columns: $0.grid.columns) }
      ?? dimensions(rows: pickedRows, columns: pickedColumns)
    content.addArrangedSubview(heading)
    if mode == "insert" {
      let matrix = NSGridView(numberOfColumns: 8, rows: 8)
      matrix.rowSpacing = 4
      matrix.columnSpacing = 4
      for row in 1...8 {
        for column in 1...8 {
          let button = TableSizeButton()
          button.isBordered = false
          button.setAccessibilityLabel(dimensions(rows: row, columns: column))
          button.onHover = { [weak self] in self?.pick(row, column) }
          button.onExit = { [weak self] in self?.restoreCustomPreview() }
          button.onPress = { [weak self] in self?.insert(rows: row, columns: column) }
          button.onArrow = { [weak self] key in self?.movePicker(key) }
          matrix.cell(atColumnIndex: column - 1, rowIndex: row - 1).contentView = button
          button.widthAnchor.constraint(equalToConstant: 22).isActive = true
          button.heightAnchor.constraint(equalToConstant: 22).isActive = true
          sizeButtons.append(button)
        }
      }
      let gridHolder = NSView()
      matrix.translatesAutoresizingMaskIntoConstraints = false
      gridHolder.addSubview(matrix)
      content.addArrangedSubview(gridHolder)
      NSLayoutConstraint.activate([
        gridHolder.widthAnchor.constraint(equalToConstant: 224),
        gridHolder.heightAnchor.constraint(equalToConstant: 204),
        matrix.centerXAnchor.constraint(equalTo: gridHolder.centerXAnchor),
        matrix.centerYAnchor.constraint(equalTo: gridHolder.centerYAnchor),
        matrix.widthAnchor.constraint(equalToConstant: 204),
        matrix.heightAnchor.constraint(equalToConstant: 204),
      ])
      pick(pickedRows, pickedColumns)
      action("custom", title: "自定义大小") { [weak self] in
        guard let self, self.isCurrent else { return }
        self.custom.toggle()
        self.rowInput.stringValue = String(self.pickedRows)
        self.columnInput.stringValue = String(self.pickedColumns)
        self.build()
        if self.custom { self.view.window?.makeFirstResponder(self.rowInput) }
      }
      if custom {
        field(rowInput, title: "行数（含表头）")
        field(columnInput, title: "列数")
        content.addArrangedSubview(error)
        action("insert", title: "插入表格") { [weak self] in self?.insertCustom() }
      }
    } else if mode == "edit", let context {
      let explicit = context.cell.node["attrs"]["textAlign"].string
      let align = explicit.isEmpty ? context.cell.node["attrs"]["align"].string : explicit
      for (key, title, symbol) in [
        ("rowBefore", "上方插入行", "arrow.up"), ("rowAfter", "下方插入行", "arrow.down"),
        ("deleteRow", "删除当前行", "trash"),
        ("columnBefore", "左侧插入列", "arrow.left"), ("columnAfter", "右侧插入列", "arrow.right"),
        ("deleteColumn", "删除当前列", "trash"),
        ("alignLeft", "当前列左对齐", "text.alignleft"), ("alignCenter", "当前列居中", "text.aligncenter"),
        ("alignRight", "当前列右对齐", "text.alignright"),
      ] {
        let enabled = owner?.tableStructureActions.contains(key) == true
          ? owner?.canPerformTableStructureCommand(key) == true : true
        action(
          key, title: title, symbol: symbol, enabled: enabled,
          active: key == "align"
            + (align.isEmpty ? "Left" : align.prefix(1).uppercased() + align.dropFirst()),
          danger: key.hasPrefix("delete")
        ) { [weak self] in self?.execute(key) }
        if ["deleteRow", "deleteColumn", "alignRight"].contains(key) { divider() }
      }
      action("layout", title: "尺寸与布局", symbol: "tablecells") { [weak self] in
        guard let self, self.isCurrent else { return }
        self.mode = "layout"
        self.build()
        self.view.window?.makeFirstResponder(self.widthInput)
      }
      divider()
      action("delete", title: "删除表格", symbol: "trash", danger: true) { [weak self] in
        self?.execute("delete")
      }
    } else if mode == "layout", let context, let widths = owner?.renderedTableWidths(context) {
      action("back", title: "返回表格操作", symbol: "arrow.left") { [weak self] in
        guard let self, self.isCurrent else { return }
        self.mode = "edit"
        self.build()
      }
      let label = NSTextField(labelWithString: NativeLanguage.text("表格宽度")
        + (NativeLanguage.current == "en" ? ": " : "：") + "\(widths.reduce(0, +)) px")
      label.font = .systemFont(ofSize: 12)
      label.textColor = NativeTheme.color("text")
      content.addArrangedSubview(label)
      widthInput.stringValue = String(widths[context.cell.column])
      field(widthInput, title: "当前列宽（px）")
      content.addArrangedSubview(error)
      action("columnWidth", title: "应用列宽") { [weak self] in self?.applyWidth() }
      divider()
      for (key, title, symbol) in [
        ("equal", "平均分配列宽", "arrow.left.and.right"),
        ("fit", "适应正文宽度", "arrow.up.left.and.arrow.down.right"),
        ("reset", "恢复默认布局", "arrow.counterclockwise"),
      ] {
        action(
          key, title: title, symbol: symbol,
          active: key == "fit" && context.grid.table["attrs"]["layoutMode"].string != "fixed"
        ) { [weak self] in self?.executeLayout(key) }
      }
    }
    resize()
  }
  func resize() {
    let height: CGFloat = mode == "edit" ? 429 : mode == "layout" ? 252 : custom ? 365 : 282
    preferredContentSize = NSSize(width: 236, height: height + (error.isHidden ? 0 : 32))
    if owner?.formatPopover?.contentViewController === self {
      owner?.formatPopover?.contentSize = preferredContentSize
    }
  }
  func pick(_ rows: Int, _ columns: Int) {
    pickedRows = rows
    pickedColumns = columns
    heading.stringValue = dimensions(rows: rows, columns: columns)
    for (index, button) in sizeButtons.enumerated() {
      let row = index / 8 + 1
      let column = index % 8 + 1
      button.highlightedCell = row <= rows && column <= columns
      button.currentCell = row == rows && column == columns
      button.setAccessibilityValue(button.currentCell ? 1 : 0)
      button.needsDisplay = true
    }
  }
  func movePicker(_ key: UInt16) {
    let rows = min(8, max(1, pickedRows + (key == 125 ? 1 : key == 126 ? -1 : 0)))
    let columns = min(8, max(1, pickedColumns + (key == 124 ? 1 : key == 123 ? -1 : 0)))
    if custom {
      rowInput.stringValue = String(rows)
      columnInput.stringValue = String(columns)
      controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: rowInput))
    } else { pick(rows, columns) }
    view.window?.makeFirstResponder(sizeButtons[(rows - 1) * 8 + columns - 1])
  }
  func showError(_ message: String) {
    error.stringValue = NativeLanguage.text(message)
    error.isHidden = false
    resize()
  }
  func integer(_ field: NSTextField, range: ClosedRange<Int>) -> Int? {
    guard let number = Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
      number.isFinite,
      number.rounded() == number, number >= Double(range.lowerBound),
      number <= Double(range.upperBound)
    else { return nil }
    return Int(number)
  }
  func insertCustom() {
    guard let rows = integer(rowInput, range: 1...100),
      let columns = integer(columnInput, range: 1...30)
    else {
      showError("请输入 1–100 行、1–30 列的整数。")
      return
    }
    insert(rows: rows, columns: columns)
  }
  func insert(rows: Int, columns: Int) {
    guard isCurrent, let owner else {
      dismiss()
      return
    }
    owner.restoreSelection(savedSelection)
    if owner.insertNativeTable(rows: rows, columns: columns) { dismiss() }
  }
  func execute(_ key: String) {
    guard isCurrent, let owner else {
      dismiss()
      return
    }
    owner.restoreSelection(savedSelection)
    if key.hasPrefix("align") {
      owner.alignTableColumns(String(key.dropFirst(5)).lowercased())
    } else {
      owner.performTableCommand(key)
    }
    dismiss()
  }
  func applyWidth() {
    guard let width = integer(widthInput, range: 60...10_000) else {
      showError("请输入 60–10000 之间的整数。")
      return
    }
    executeLayout("columnWidth", value: width)
  }
  func executeLayout(_ key: String, value: Int? = nil) {
    guard isCurrent, let owner else {
      dismiss()
      return
    }
    owner.restoreSelection(savedSelection)
    owner.applyTableLayout(key, value: value)
    dismiss()
  }
}

extension NativeApp {
  var canInsertNativeTable: Bool {
    guard let session = current, session.store.warning == nil, selectedTableContext() == nil,
      tableContext() == nil, selectedMediaPath == nil, let range = activeDocumentRange(),
      let entry = session.textBlocks.first(where: {
        $0.start <= range.to && range.to <= $0.start + $0.length
      })
    else { return false }
    return entry.node.type != "codeBlock"
  }
  @objc func showTablePalette(_ sender: NSView) {
    if tablePanel != nil && formatPopover?.isShown == true {
      tablePanel?.dismiss(restore: true)
      return
    }
    focused?.unmarkText()
    // A previous row insertion or undo may still have pending grid sizing.
    // Resolve its clip-view changes before observing scrolls for the new panel.
    window.contentView?.layoutSubtreeIfNeeded()
    guard let session = current, session.store.warning == nil,
      selectedTableContext() != nil || tableContext() != nil || canInsertNativeTable
    else { return }
    let panel = NativeTablePanel(owner: self, session: session, anchor: sender)
    _ = panel.view
    showFormatPopover(panel, at: sender, size: panel.preferredContentSize)
    tablePanel = panel
    (formatPopover as? NSPopover)?.delegate = panel
    if panel.mode == "insert" { panel.view.window?.makeFirstResponder(panel.sizeButtons[18]) }
    panel.observePresentation()
  }
  func renderedTableWidths(_ context: TableContext) -> [Int] {
    window.contentView?.layoutSubtreeIfNeeded()
    return tableViews[context.path]?.widths.map { Int($0.rounded()) } ?? context.grid.columnWidths
  }
  func applyTableLayout(_ action: String, value: Int? = nil) {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil,
      let context = selectedTableContext() ?? tableContext()
    else { return }
    do {
      let table = try TableToolbarEditing.layout(
        context.grid.table, action: action, column: context.cell.column,
        renderedWidths: renderedTableWidths(context), value: value)
      var document = session.document
      document.replace(at: context.path, with: table)
      let before = selection()
      change(
        document, session: session, rerender: true, afterSelection: before, undoSelection: before)
    } catch { show(error) }
  }
  func alignTableColumns(_ alignment: String) {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil,
      let context = selectedTableContext() ?? tableContext()
    else { return }
    let columns =
      selectedTableCells?.columns ?? context.cell
      .column...(context.cell.column + context.cell.columnSpan - 1)
    do {
      let table = try TableToolbarEditing.align(
        context.grid.table, columns: columns, alignment: alignment)
      var document = session.document
      document.replace(at: context.path, with: table)
      let before = selection()
      change(
        document, session: session, rerender: true, afterSelection: before, undoSelection: before)
    } catch { show(error) }
  }
  @discardableResult func insertNativeTable(rows: Int, columns: Int) -> Bool {
    focused?.unmarkText()
    guard canInsertNativeTable, let session = current, let range = activeDocumentRange() else {
      return false
    }
    do {
      let edit = try TableToolbarEditing.insert(
        session.document, at: range.to, rows: rows, columns: columns)
      change(edit.document, session: session, rerender: true)
      if let caret = point(for: edit.caret) { restoreSelection(caret) }
      return true
    } catch {
      show(error)
      return false
    }
  }
}
