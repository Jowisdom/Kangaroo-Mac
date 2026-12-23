import AppKit
import KangarooCore

struct DocumentTodo: Equatable {
  let ordinal: Int
  var anchorPosition: Int? = nil
  let path: [Int]
  let blockPath: [Int]?
  var id: String
  let checked: Bool
  let text: String
  let runs: [JSONValue]
  var schedule: TodoSchedule?
  let completedAt: Date?

  static func entries(in document: JSONValue, indexed: Bool = false) -> [Self] {
    var entries: [Self] = []
    func visit(_ node: JSONValue, path: [Int], position: Int) -> Int {
      if node.type == "taskItem" {
        let index = node.children.firstIndex { ["paragraph", "heading", "codeBlock"].contains($0.type) }
        // The stored JSON index uses the first child with text, while the live
        // editor follows the first paragraph even when it contains no text.
        let block = indexed
          ? node.children.first { !DocumentSearch.text($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? node
          : index.map { node.children[$0] } ?? node
        func textRuns(_ node: JSONValue) -> [JSONValue] {
          if node.type == "text" || node.type == "hardBreak" { return [node] }
          return node.children.flatMap(textRuns)
        }
        let runs = textRuns(block)
        let primaryText = runs.map { $0["text"].string }.joined()
        let text = (primaryText.isEmpty ? textRuns(node).map { $0["text"].string }.joined() : primaryText)
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .replacingOccurrences(of: #"\s*@\+\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?\s*$"#, with: "", options: .regularExpression)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        entries.append(Self(ordinal: entries.count, anchorPosition: position, path: path, blockPath: index.map { path + [$0] }, id: node["attrs"]["id"].string.trimmingCharacters(in: .whitespacesAndNewlines),
          checked: node["attrs"]["checked"].bool, text: text, runs: runs, schedule: TodoSchedule(node["attrs"]["calendar"]),
          completedAt: node["attrs"]["checked"].bool ? TodoSchedule.completion(node["attrs"]["completedAt"].string, text: primaryText, indexed: indexed) : nil))
      }
      guard !node.children.isEmpty else { return DocumentModel.nodeSize(node) }
      var childPosition = position + 1
      for (i, child) in node.children.enumerated() {
        childPosition += visit(child, path: path + [i], position: childPosition)
      }
      return childPosition + 1 - position
    }
    _ = visit(document, path: [], position: -1)
    return entries
  }

  static func assigningMissingIdentities(in document: JSONValue) -> JSONValue? {
    var seen = Set<String>()
    func repair(_ node: JSONValue) -> JSONValue? {
      var updated: JSONValue?
      if node.type == "taskItem" {
        let id = node["attrs"]["id"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty || !seen.insert(id).inserted {
          var task = node
          let replacement = "task-" + UUID().uuidString.lowercased()
          task["attrs"]["id"] = .string(replacement)
          seen.insert(replacement)
          updated = task
        }
      }
      var children = node.children
      var changedChildren = false
      for i in children.indices {
        if let child = repair(children[i]) { children[i] = child; changedChildren = true }
      }
      if changedChildren {
        var parent = updated ?? node
        parent["content"] = .array(children)
        return parent
      }
      return updated
    }
    return repair(document)
  }

  static func isDatedDiary(_ url: URL) -> Bool {
    let name = url.deletingPathExtension().lastPathComponent
    guard name.range(of: #"^\d{4}-\d{2}-\d{2}日记(?:\s+\d+)?$"#, options: .regularExpression) != nil else { return false }
    return TodoSchedule.validDate(String(name.prefix(10)))
  }

  var title: NSAttributedString {
    var style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
      .foregroundColor: checked ? DocumentTodoRow.completedInk : NativeTheme.color("right-text")]
    if checked { style[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    let result = NSMutableAttributedString(string: "")
    for run in runs {
      if run.type == "hardBreak" {
        result.append(NSAttributedString(string: "\n", attributes: style))
        continue
      }
      var attributes = style
      for mark in run["marks"].array {
        guard let color = RichText.color(mark["attrs"]["color"].string) else { continue }
        if mark.type == "textColor" { attributes[.foregroundColor] = color }
        if mark.type == "textHighlight" { attributes[.backgroundColor] = color.withAlphaComponent(0.32) }
      }
      result.append(NSAttributedString(string: run["text"].string, attributes: attributes))
    }
    if !text.isEmpty {
      let range = (result.string as NSString).range(of: text)
      if range.location != NSNotFound { return result.attributedSubstring(from: range) }
    }
    return NSAttributedString(string: text.isEmpty ? "(空的待办)" : text, attributes: style)
  }
}

/// A temporary backdrop, independent of the document's text attributes and selection.
final class TodoJumpHighlight: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(behind text: BlockTextView, in row: NSView) {
    setAccessibilityElement(false)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.backgroundColor = NativeTheme.color("accent").withAlphaComponent(0.24).cgColor
    translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(self, positioned: .below, relativeTo: nil)
    // Include the checkbox and wrapped title, excluding any nested tasks.
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: -3),
      trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 3),
      topAnchor.constraint(equalTo: text.topAnchor),
      bottomAnchor.constraint(equalTo: text.bottomAnchor),
    ])
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.8 : 0.4)) { [weak self] in
      guard let self, self.window != nil else { return }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = reduceMotion ? 0.15 : 0.9
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        self.animator().alphaValue = 0
      } completionHandler: { [weak self] in
        self?.removeFromSuperview()
      }
    }
  }
}

final class TodoDeleteButton: BorderlessButton {
  var rowHovered = false { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    if rowHovered || showsKeyboardFocus { super.draw(dirtyRect) }
  }
}

final class DocumentTodoRow: NSStackView {
  static var hoverColor: NSColor { NativeTheme.color("accent").withAlphaComponent(0.10) }
  static var completedInk: NSColor {
    let surface = NativeTheme.composite(hoverColor, over: NativeTheme.color("right-sidebar-bg-start"))
    return NativeTheme.readableInk(NativeTheme.color("right-text-muted"), on: surface)
  }

  var dateSource: WorkspaceTodo?
  weak var calendarOwner: NativeApp?
  weak var todoLabel: NSTextField?
  weak var deleteButton: TodoDeleteButton?
  private var hovered = false
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { setHover(true) }
  override func mouseExited(with event: NSEvent) { setHover(false) }
  private func setHover(_ value: Bool) {
    hovered = value
    deleteButton?.rowHovered = value
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    if hovered {
      Self.hoverColor.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    super.draw(dirtyRect)
  }
  var onSchedule: (() -> Void)?
  override func rightMouseDown(with event: NSEvent) { onSchedule?() }
  var onOpen: (() -> Void)?
  var onToggle: ((NSButton) -> Void)?
  var onRemove: (() -> Void)?
  @objc func removeTask() { onRemove?() }
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { onSchedule?() }
    else if event.clickCount == 2 { onOpen?() }
    else if let source = dateSource { calendarOwner?.calendarWorkspace?.drag.begin(source,action: .receive,at: event.locationInWindow,origin: nil,source: self) }
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit is NSButton ? hit : self
  }
  override func mouseDragged(with event: NSEvent) { calendarOwner?.calendarWorkspace?.drag.track(event.locationInWindow) }
  override func mouseUp(with event: NSEvent) { calendarOwner?.calendarWorkspace?.drag.finish(event.locationInWindow) }
  @objc func clicked(_ button: NSButton) { onToggle?(button) }
}

enum DetailPanel { case todo, attachment, pomodoro }

extension NativeApp {
  func buildDetailRail(in root: NSView, beside host: NSView) -> NSView {
    let rail = SidebarRail()
    rightRail = rail; rail.app = self
    rail.orientation = .vertical
    rail.alignment = .leading
    rail.spacing = 2
    rail.edgeInsets = .init(top: 4, left: 4, bottom: 9, right: 3)
    let todo = chromeButton("显示待办", symbol: "checklist", action: #selector(toggleTodoPane), side: 28, rail: (.todo, rail))
    let attachment = chromeButton("显示附件", symbol: "paperclip", action: #selector(toggleAttachmentPane), side: 28, rail: (.attachment, rail))
    todo.image = NavigationArtwork.images["todo"]
    attachment.image = NavigationArtwork.images["attachment"]
    let timer = chromeButton("显示番茄钟", symbol: "stopwatch.fill", action: #selector(togglePomodoroPane), side: 28, rail: (.pomodoro, rail))
    if let glyph = PomodoroArtwork.image("stopwatch",size: 14,color: .black) {
      glyph.isTemplate = true; timer.image = glyph
    }
    pomodoroPaneButton = timer
    let toggle = chromeButton("显示详情侧边栏", symbol: "chevron.left.2", action: #selector(toggleLastDetail), side: 28)
    toggle.isSidebarRailControl = true
    todoPaneButton = todo
    attachmentPaneButton = attachment
    detailToggleButton = toggle
    for view in [todo, attachment, timer, NSView(), toggle] { rail.addArrangedSubview(view) }
    let divider = RailUtilityDivider()
    divider.translatesAutoresizingMaskIntoConstraints = false
    rail.addSubview(divider)
    NSLayoutConstraint.activate([
      divider.widthAnchor.constraint(equalToConstant: 18), divider.heightAnchor.constraint(equalToConstant: 1),
      divider.centerXAnchor.constraint(equalTo: toggle.centerXAnchor),
      divider.bottomAnchor.constraint(equalTo: toggle.topAnchor, constant: -2)
    ])
    rail.restoreOrder()
    themeSurface(rail, "right-sidebar-bg-start")
    rail.addChromeSeparator(.leading)
    root.addSubview(rail)
    rail.translatesAutoresizingMaskIntoConstraints = false
    let trailing = rail.trailingAnchor.constraint(equalTo: root.trailingAnchor)
    documentSplit.detailTrailingConstraint = trailing
    let bottom = rail.bottomAnchor.constraint(equalTo: host.bottomAnchor)
    detailRailBottom = bottom
    NSLayoutConstraint.activate([rail.widthAnchor.constraint(equalToConstant: 36), trailing, bottom,
      rail.topAnchor.constraint(equalTo: host.topAnchor, constant: 2)])
    themeSurface(todoPane, "right-sidebar-bg-start", "right-sidebar-bg-end")
    todoPane.identifier = .init("theme-right")
    let header = stack(.horizontal)
    header.alignment = .centerY
    header.edgeInsets = .init(top: 0, left: 10, bottom: 0, right: 8)
    header.spacing = 4
    let sort = chromeButton("切换到按状态排序", symbol: "arrow.down", action: #selector(toggleTodoSort), side: 24)
    let hide = chromeButton("隐藏已完成待办", symbol: "eye.slash", action: #selector(toggleTodoHide), side: 24)
    todoSortButton = sort
    todoHideButton = hide
    let heading = sidebarHeading("待办")
    todoHeading = heading
    for view in [heading, NSView(), sort, hide] { header.addArrangedSubview(view) }
    todoPane.addArrangedSubview(header)
    header.widthAnchor.constraint(equalTo: todoPane.widthAnchor).isActive = true
    header.heightAnchor.constraint(equalToConstant: 30).isActive = true
    header.addChromeSeparator(.bottom)
    installDateTodoControls()
    configureList(todoRows)
    todoRows.spacing = 2
    todoRows.edgeInsets = .init(top: 6, left: 10, bottom: 6, right: 10)
    let list = scroll(todoRows)
    list.drawsBackground = false
    list.scrollerStyle = .overlay
    todoPane.addArrangedSubview(list)
    list.widthAnchor.constraint(equalTo: todoPane.widthAnchor).isActive = true
    list.bottomAnchor.constraint(equalTo: todoPane.bottomAnchor).isActive = true
    return rail
  }

  @objc func toggleTodoPane() { toggleDetailPanel(todo: true) }
  @objc func togglePomodoroPane() { toggleDetailPanel(.pomodoro) }
  @objc func toggleLastDetail() { toggleDetailPanel(lastDetailPanel) }
  func toggleDetailPanel(todo: Bool) { toggleDetailPanel(todo ? .todo : .attachment) }
  var visibleDetailPanel: DetailPanel? {
    guard let pane = documentSplit.attachmentPane, pane.superview != nil else { return nil }
    return pane === todoPane ? .todo : pane === attachmentPane ? .attachment : .pomodoro
  }
  func toggleDetailPanel(_ panel: DetailPanel, persist: Bool = true) {
    if persist && writingFocus != nil {
      endWritingFocus()
      if visibleDetailPanel == panel { return }
    }
    if panel == .pomodoro && !pomodoroEnabled { return }
    let requested: NSView
    switch panel {
    case .todo: requested = todoPane
    case .attachment: requested = attachmentPane
    case .pomodoro: requested = pomodoroPane
    }
    let close = requested.superview != nil
    if visibleDetailPanel != nil {
      attachmentNameEditor?.dismiss()
      attachmentNameEditor = nil
    }
    lastDetailPanel = panel
    documentSplit.replaceDetailPane(with: close ? nil : requested)
    if !close {
      if panel == .attachment { rebuildAttachmentSidebar(repaint: false) }
      if panel == .todo { displayedTodos = nil; refreshDocumentTodos() }
      if panel == .pomodoro { startPomodoroTicker(); pomodoroPane.refresh() }
    }
    if todoPane.superview == nil && calendarWorkspace == nil { if reminderTimer == nil { workspaceTodos.stop() }; visibleDateTodos = nil }
    documentSplit.layoutPanes()
    detailRailBottom?.constant = close ? 0 : -1
    rightRail?.edgeInsets = .init(top: 4, left: close ? 4 : 4.5, bottom: close ? 9 : 8, right: 3)
    if persist { saveDetailLayout(visibilityChanged:true) }
    updatePaneButtons()
    paintTheme()
  }

  @objc func toggleTodoSort() {
    todoPreferences.set(!todoPreferences.bool(forKey: "todo.sortByStatus"), forKey: "todo.sortByStatus")
    refreshDocumentTodos()
  }
  @objc func toggleTodoHide() {
    todoPreferences.set(!todoPreferences.bool(forKey: "todo.hideCompleted"), forKey: "todo.hideCompleted")
    refreshDocumentTodos()
  }

  func refreshDocumentTodos() {
    if todoPane.superview != nil {
      configureTodoMode()
      if showingDateTodos { refreshDateTodos(); return }
    }
    calendarWorkspace?.refreshEvents()
    guard todoPane.superview != nil else { return }
    let sort = todoPreferences.bool(forKey: "todo.sortByStatus")
    let hide = todoPreferences.bool(forKey: "todo.hideCompleted")
    todoSortButton?.setGlyph(sort ? "checklist" : "line.3.horizontal.decrease", label: sort ? "切换到按出现位置排序" : "切换到按状态排序")
    todoSortButton?.state = sort ? .on : .off
    todoHideButton?.setGlyph(hide ? "eye.slash" : "eye", label: hide ? "显示已完成待办" : "隐藏已完成待办")
    todoHideButton?.state = hide ? .on : .off
    let session = current
    var items = session?.todoEntries() ?? []
    let hadTodos = !items.isEmpty
    if hide { items.removeAll { $0.checked } }
    if sort {
      items = items.filter { !$0.checked } + items.filter { $0.checked }
    }
    let message: String
    if session == nil { message = "打开或新建文档后，可在这里查看待办。" }
    else if hadTodos && items.isEmpty { message = "已隐藏全部已完成待办。点击眼睛图标即可显示。" }
    else if session?.store.warning != nil { message = "此只读文档没有待办。" }
    else { message = "当前文档还没有待办。按 Cmd+T 就能把当前段落变成待办。" }
    let hint = items.isEmpty ? NativeLanguage.text(message) : nil
    guard items != displayedTodos || hint != displayedTodoHint else { return }
    // Keep unchanged rows and their tracking areas when only a title,
    // checkbox or source offset changes. render() resets this on a tab switch.
    let previous = displayedTodos ?? []
    let rows = todoRows.arrangedSubviews.compactMap { $0 as? DocumentTodoRow }
    let reuse = !items.isEmpty && rows.count == items.count && previous.count == items.count
      && zip(previous, items).allSatisfy { $0.id == $1.id && $0.path == $1.path }
    displayedTodoHint = hint
    displayedTodos = items
    if !reuse { clear(todoRows) }
    if let hint {
      let empty = NSTextField(wrappingLabelWithString: hint)
      empty.font = .systemFont(ofSize: 12)
      empty.identifier = .init("theme-muted")
      todoRows.addArrangedSubview(empty)
      empty.widthAnchor.constraint(equalTo: todoRows.widthAnchor, constant: -20).isActive = true
    }
    let diary = session.map { isWorkspaceDiary($0.store.url) && DocumentTodo.isDatedDiary($0.store.url) } ?? false
    for (index, entry) in items.enumerated() {
      if reuse {
        var old = previous[index]
        old.anchorPosition = entry.anchorPosition
        if old == entry {
          rows[index].dateSource?.entry = entry
          continue
        }
        rows[index].removeFromSuperview()
      }
      let row = appendTodoRow(entry, title: session?.title ?? "未命名", diary: diary,
        writable: session?.store.warning == nil, at: reuse ? index : nil)
      if let session, !session.isUntitled { row.dateSource = WorkspaceTodo(url: session.store.url,entry: entry) }
      let live = { [weak self, weak session] () -> DocumentTodo? in
        guard let session, self?.current === session else { return nil }
        let entries = session.todoEntries()
        if let same = entries.first(where: { $0.path == entry.path && $0.id == entry.id }) { return same }
        return entry.id.isEmpty ? nil : entries.first { $0.id == entry.id }
      }
      row.onSchedule = { [weak self, weak session] in
        guard let session, let item = live() else { return }
        self?.showTodoSchedule(WorkspaceTodo(url: session.store.url, entry: item))
      }
      row.onRemove = { [weak self, weak session] in
        guard let self, let session, let item = live() else { return }
        let alert = NSAlert()
        alert.messageText = NativeLanguage.text("删除待办")
        alert.informativeText = NativeLanguage.deleteTodoMessage(item.text)
        alert.addButton(withTitle: NativeLanguage.text("取消"))
        alert.addButton(withTitle: NativeLanguage.text("删除"))
        alert.beginSheetModal(for: self.window) { [weak self] response in
          guard response == .alertSecondButtonReturn, let self else { return }
          do { try self.deleteDocumentTodo(item, in: session) } catch { self.show(error) }
        }
      }
      row.onOpen = { [weak self] in
        guard let self, let path = live()?.blockPath else { return }
        self.jumpToTodoSource(at: path)
      }
      row.onToggle = { [weak self, weak session] button in
        guard let self, let item = live(), let session, session.store.warning == nil else {
          button.state = entry.checked ? .on : .off
          return
        }
        guard let editorControl = self.taskCheckbox(at: item.path) else { button.state = item.checked ? .on : .off; return }
        self.setTaskFromSidebar(editorControl, checked: button.state == .on)
      }
    }
  }

  func jumpToTodoSource(at path: [Int], offset: Int = 0) {
    todoJumpHighlight?.removeFromSuperview()
    restoreSelection(.init(path: path, range: .init(location: offset, length: 0)))
    guard let text = focused, text.nodePath == path, let canvas = editorScroll.documentView else { return }
    // Measure nearby pages before positioning the target line in a long document.
    window.contentView?.layoutSubtreeIfNeeded()
    refreshViewport()
    let line = text.insertionRect(at: text.selectedRange().location) ?? text.bounds
    scrollDocument(to: text.convert(line, to: canvas).midY - editorScroll.contentView.bounds.height / 2)
    guard let lane = text.listMarkerLane, lane.marker is NativeTaskCheckbox, let row = lane.superview else { return }
    let highlight = TodoJumpHighlight(frame: .zero)
    highlight.show(behind: text, in: row)
    todoJumpHighlight = highlight
  }

  func appendTodoRow(_ entry: DocumentTodo, title: String, diary: Bool, writable: Bool,
    at index: Int? = nil) -> DocumentTodoRow {
    let row = DocumentTodoRow()
    row.calendarOwner = self
    row.orientation = .horizontal
    row.alignment = .top
    row.spacing = 6
    row.edgeInsets = .init(top: 3, left: 6, bottom: 3, right: 6)
    let button = NativeTaskCheckbox()
    button.target = row
    button.action = #selector(DocumentTodoRow.clicked(_:))
    let taskName = entry.text.isEmpty ? NativeLanguage.text("(空的待办)") : entry.text
    button.setAccessibilityLabel(taskName)
    button.state = entry.checked ? .on : .off
    button.isEnabled = writable
    let label = NSTextField(wrappingLabelWithString: "")
    label.identifier = .init("todo-formatted-label")
    row.todoLabel = label
    label.attributedStringValue = entry.title
    label.toolTip = taskName
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let badge = NSImageView(image: NSImage(systemSymbolName: diary ? "pencil.tip" : "doc.text", accessibilityDescription: NativeLanguage.text(diary ? "日记待办" : "文档待办")) ?? NSImage())
    let body = stack(.vertical)
    body.spacing = 1
    let first = stack(.horizontal)
    first.spacing = 4
    first.addArrangedSubview(badge)
    first.addArrangedSubview(label)
    body.addArrangedSubview(first)
    let schedule = entry.schedule?.summary
    let detail = NSTextField(wrappingLabelWithString: [schedule, title].compactMap { $0 }.joined(separator: " · "))
    detail.identifier = .init("theme-muted")
    detail.toolTip = detail.stringValue
    detail.font = .systemFont(ofSize: 11)
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let meta = stack(.horizontal)
    meta.spacing = 4
    let icon = NSImageView(image: NSImage(systemSymbolName: schedule == nil ? "doc.text" : "calendar", accessibilityDescription: nil) ?? NSImage())
    icon.widthAnchor.constraint(equalToConstant: 11).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 15).isActive = true
    meta.addArrangedSubview(icon)
    meta.addArrangedSubview(detail)
    body.addArrangedSubview(meta)
    for line in [first, meta] { line.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
    badge.contentTintColor = NativeTheme.color("accent-strong")
    let remove = TodoDeleteButton(title: "×", target: row, action: #selector(DocumentTodoRow.removeTask))
    row.deleteButton = remove
    remove.font = .systemFont(ofSize: 17)
    remove.isBordered = false
    remove.toolTip = NativeLanguage.text("删除待办")
    remove.setAccessibilityLabel(NativeLanguage.text("删除待办") + (NativeLanguage.current == "en" ? ": " : "：") + taskName)
    remove.isEnabled = button.isEnabled
    remove.heightAnchor.constraint(equalToConstant: 24).isActive = true
    remove.widthAnchor.constraint(equalToConstant: 24).isActive = true
    for view in [button, body, remove] { row.addArrangedSubview(view) }
    // The original text column fills the space between the checkbox and row action.
    body.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -(12 + 14 + 24 + 2 * row.spacing)).isActive = true
    button.widthAnchor.constraint(equalToConstant: 14).isActive = true
    button.heightAnchor.constraint(equalToConstant: 20).isActive = true
    badge.widthAnchor.constraint(equalToConstant: 14).isActive = true
    badge.heightAnchor.constraint(equalToConstant: 20).isActive = true
    if let index { todoRows.insertArrangedSubview(row, at: index) }
    else { todoRows.addArrangedSubview(row) }
    row.widthAnchor.constraint(equalTo: todoRows.widthAnchor, constant: -20).isActive = true
    meta.heightAnchor.constraint(greaterThanOrEqualToConstant: 16).isActive = true
    return row
  }

  func deleteDocumentTodo(_ entry: DocumentTodo, in session: Session) throws {
    let failure = BundleFailure("无法删除待办，请检查原文后重试。")
    guard current === session, session.store.warning == nil else { throw failure }
    let document = try removingDocumentTodo(entry, from: session.document)
    change(document, session: session, rerender: true)
  }

  func removingDocumentTodo(_ entry: DocumentTodo, from source: JSONValue, indexed: Bool = false) throws -> JSONValue {
    let failure = BundleFailure("无法删除待办，请检查原文后重试。")
    let items = DocumentTodo.entries(in: source, indexed: indexed)
    let matches = items.filter { entry.id.isEmpty ? $0.path == entry.path && $0.text == entry.text : $0.id == entry.id }
    guard matches.count == 1, let item = matches.first else { throw failure }
    var document = source
    var path = item.path
    while let index = path.popLast() {
      var parent = document.node(at: path)
      var children = parent.children
      children.remove(at: index)
      if parent.type == "taskList", children.isEmpty { continue }
      if children.isEmpty && ["doc", "tableCell", "blockquote", "tableHeader"].contains(parent.type) { children = [.paragraph()] }
      parent["content"] = .array(children)
      document.replace(at: path, with: parent)
      break
    }
    return document
  }

  func taskCheckbox(at path: [Int]) -> NativeTaskCheckbox? {
    let id = path.map(String.init).joined(separator: ".")
    func find(in view: NSView) -> NativeTaskCheckbox? {
      if let button = view as? NativeTaskCheckbox, button.identifier?.rawValue == id { return button }
      for child in view.subviews { if let button = find(in: child) { return button } }
      return nil
    }
    return find(in: blocks)
  }
}
