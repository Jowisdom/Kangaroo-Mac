import AppKit
import KangarooCore

extension NativeApp {
  var showingDateTodos: Bool { todoPreferences.string(forKey: "todo.view") == "date" }
  var todoDateFilter: TodoDateFilter { TodoDateFilter(rawValue: todoPreferences.string(forKey: "todo.dateFilter") ?? "") ?? .today }

  func installDateTodoControls() {
    workspaceTodos.owner = self
    let mode = TodoModeControls(self)
    todoModeControl = mode
    todoPane.addArrangedSubview(mode)
    mode.heightAnchor.constraint(equalToConstant: 40).isActive = true
    mode.widthAnchor.constraint(equalTo: todoPane.widthAnchor).isActive = true
    dateTodoFilters.orientation = .vertical
    dateTodoFilters.spacing = 2
    for (index, filter) in TodoDateFilter.allCases.enumerated() {
      let button = TodoDateFilterButton(filter, target: self, action: #selector(selectDateFilter(_:)))
      button.tag = index
      dateTodoButtons.append(button)
      dateTodoFilters.addArrangedSubview(button)
      button.heightAnchor.constraint(equalToConstant: 26).isActive = true
      button.widthAnchor.constraint(equalTo: dateTodoFilters.widthAnchor, constant: -12).isActive = true
    }
    todoPane.addArrangedSubview(dateTodoFilters)
    dateTodoFilters.widthAnchor.constraint(equalTo: todoPane.widthAnchor).isActive = true
    NotificationCenter.default.addObserver(self, selector: #selector(todoDayChanged), name: .NSCalendarDayChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(todoDayChanged), name: .NSSystemTimeZoneDidChange, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(todoDayChanged), name: NSApplication.didBecomeActiveNotification, object: nil)
  }

  @objc func todoDayChanged() { if showingDateTodos { refreshDocumentTodos() } }
  func switchTodoMode(date: Bool) {
    todoPreferences.set(date ? "date" : "document", forKey: "todo.view")
    displayedTodos = nil
    visibleDateTodos = nil
    refreshDocumentTodos()
  }
  @objc func selectDateFilter(_ sender: NSButton) {
    todoPreferences.set(TodoDateFilter.allCases[sender.tag].rawValue, forKey: "todo.dateFilter")
    refreshDocumentTodos()
  }
  func configureTodoMode() {
    let date = showingDateTodos
    todoModeControl.select(date: date)
    dateTodoFilters.isHidden = !date
    todoSortButton?.isHidden = date
    todoHideButton?.isHidden = date
    if !date && calendarWorkspace == nil { if reminderTimer == nil { workspaceTodos.stop() }; visibleDateTodos = nil }
  }

  func refreshDateTodos() {
    workspaceTodos.use(workspace)
    let snapshot = workspaceTodos.all(in: self)
    calendarWorkspace?.refreshEvents(snapshot)
    let model = DateTodoGroups(snapshot, now: dateTodoClock())
    let filter = todoDateFilter
    for button in dateTodoButtons {
      button.update(count: model.displayedCount(button.filter), selected: button.filter == filter)
    }
    let entries = model.displayedItems(filter)
    let readOnly = sessions.filter { $0.store.warning != nil }.map { $0.store.url.path }.sorted().joined(separator: "|")
    let key = [workspace?.path ?? "", model.day, TimeZone.current.identifier, filter.rawValue, NativeTheme.current.id, NativeLanguage.current,
      readOnly, workspaceTodos.loading ? "loading" : ""].joined(separator: "|")
    guard visibleDateTodos != entries || visibleDateKey != key else { return }
    let context = [workspace?.path ?? "", model.day, filter.rawValue].joined(separator: "|")
    let reuseHeading = visibleDateContext == context && dateCaption?.window != nil
    let reuseRows = reuseHeading && key == visibleDateKey
    var retained: [WorkspaceTodo.Key: DocumentTodoRow] = [:]
    visibleDateContext = context
    visibleDateTodos = entries
    visibleDateKey = key
    if reuseHeading {
      let byKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
      for row in todoRows.arrangedSubviews where row !== dateCaption?.superview && !(row is TodayTodoForm) {
        if reuseRows, let todo = row as? DocumentTodoRow, let previous = todo.dateSource,
          let next = byKey[previous.key], next.sameRow(as: previous) {
          retained[next.key] = todo
          continue
        }
        todoRows.removeArrangedSubview(row)
        row.removeFromSuperview()
      }
    } else {
      clear(todoRows)
      let header = stack(.horizontal)
      header.alignment = .centerY
      let caption = sidebarHeading("")
      dateCaption = caption
      header.addArrangedSubview(caption)
      header.addArrangedSubview(NSView())
      if filter == .today {
        let add = chromeButton("新增今日全天待办", symbol: "plus", action: #selector(showAddToday), side: 24)
        todayAddButton = add
        header.addArrangedSubview(add)
      }
      addDateLine(header)
    }
    dateCaption?.stringValue = filter.heading(count: model.groups[filter]?.count ?? 0)
    updateTodayFormButtons()
    let sections = model.sections(filter)
    var lines: [(String, WorkspaceTodo?)] = []
    for (heading, rows) in sections {
      if !heading.isEmpty { lines.append((heading, nil)) }
      lines.append(contentsOf: rows.map { ("", $0) })
    }
    dateBatchGeneration &+= 1
    let generation = dateBatchGeneration
    func drawBatch(from start: Int) {
      guard generation == dateBatchGeneration, showingDateTodos, todoPane.superview != nil else { return }
      let end = min(start + 40, lines.count)
      for index in start..<end {
        let (label, item) = lines[index]
        let view: NSView
        if let item { view = dateTodoRow(item, reusing: retained.removeValue(forKey: item.key)) }
        else {
          view = filter == .today ? overdueHeading(label) : sidebarHeading(label)
          addDateLine(view)
        }
        // The form may open or close while a long list is drawn over several turns.
        let offset = addTodayField?.window == nil ? 1 : 2
        let destination = min(index + offset, todoRows.arrangedSubviews.count - 1)
        if todoRows.arrangedSubviews[destination] !== view {
          todoRows.removeArrangedSubview(view)
          todoRows.insertArrangedSubview(view, at: destination)
        }
      }
      if end < lines.count { DispatchQueue.main.async { drawBatch(from: end) } }
    }
    drawBatch(from: 0)
    if entries.isEmpty { addDateLine(sidebarEmptyLabel(workspaceTodos.loading ? "正在加载工作空间待办…" : "此分类暂无待办。")) }
  }

  private func overdueHeading(_ title: String) -> NSView {
    let header = stack(.horizontal)
    header.alignment = .centerY
    header.edgeInsets = .init(top: 8, left: 0, bottom: 3, right: 0)
    header.addChromeSeparator(.top)
    let label = sidebarHeading(title)
    label.identifier = .init("todo-overdue-heading")
    label.textColor = NativeTheme.color("danger")
    header.addArrangedSubview(label)
    header.addArrangedSubview(NSView())
    return header
  }

  private func dateTodoRow(_ item: WorkspaceTodo, reusing previous: DocumentTodoRow?) -> DocumentTodoRow {
    let live = sessions.first { $0.store.url.standardizedFileURL.path == item.url.path }
    let row = previous ?? appendTodoRow(item.entry, title: item.title, diary: isWorkspaceDiary(item.url) && DocumentTodo.isDatedDiary(item.url),
      writable: live?.store.warning == nil)
    if let old = previous?.dateSource, old.entry.checked != item.entry.checked {
      row.todoLabel?.attributedStringValue = item.entry.title
      (row.arrangedSubviews.first as? NSButton)?.state = item.entry.checked ? .on : .off
    }
    row.dateSource = item
    row.onSchedule = { [weak self] in self?.showTodoSchedule(item) }
    row.onOpen = { [weak self] in self?.openWorkspaceTodo(item) }
    row.onToggle = { [weak self] button in
      let state = button.state == .on
      button.isEnabled = false
      self?.performAfterAutomaticSaves { [weak self] in
        guard let self else { return }
        defer { button.isEnabled = true; self.deferredAutomaticSaveSession = self.current }
        do { try self.mutateWorkspaceTodo(item, checked: state) }
        catch { button.state = item.entry.checked ? .on : .off; self.show(error) }
      }
    }
    row.onRemove = { [weak self] in self?.confirmWorkspaceTodoRemoval(item) }
    return row
  }

  private func addDateLine(_ view: NSView) {
    todoRows.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: todoRows.widthAnchor, constant: -20).isActive = true
  }

  func resolveWorkspaceTodo(_ source: WorkspaceTodo, in document: JSONValue, indexed: Bool = false, fallbackByOrder: Bool = false) throws -> DocumentTodo {
    let candidates = DocumentTodo.entries(in: document, indexed: indexed)
    let match = candidates.filter { source.entry.id.isEmpty
      ? $0.path == source.entry.path && $0.text == source.entry.text : $0.id == source.entry.id }
    if match.count == 1 { return match[0] }
    if fallbackByOrder && candidates.indices.contains(source.entry.ordinal) { return candidates[source.entry.ordinal] }
    throw BundleFailure("待办已更改或不存在，请刷新后重试。")
  }

  func openWorkspaceTodo(_ item: WorkspaceTodo) {
    guard workspaceContainsTodo(at: item.url) else { return }
    if let session = sessions.first(where: { $0.store.url.path == item.url.path }) {
      calendarWorkspace?.close()
      activateSession(session)
    } else if item.url.pathExtension.lowercased() == "textbundle" {
      do {
        let store = try BundleStore(url: item.url, workspaceRoot: workspace, legacyCacheDirectory: legacyDatabaseCacheDirectory)
        let session = Session(store)
        calendarWorkspace?.close()
        sessions.append(session)
        if sessions.count == 1 { activeIndex = 0; render(); restoreTabState() }
        else { activateSession(session) }
      } catch { show(error); return }
    } else { open(item.url) }
    guard let session = current, session.store.url.standardizedFileURL.path == item.url.path else { return }
    let entries = DocumentTodo.entries(in: session.document)
    let source = item.entry, ids = entries.filter { !source.id.isEmpty && $0.id == source.id }
    let atIndex = entries.first { $0.ordinal == source.ordinal }
    let sameText = entries.filter { !source.text.isEmpty && $0.text == source.text }
    let match: DocumentTodo?
    if ids.count == 1 { match = ids[0] }
    else if let atIndex, source.text.isEmpty || atIndex.text == source.text { match = atIndex }
    else if sameText.count == 1 { match = sameText[0] }
    else { match = atIndex } // v3's live task line number is its one-based ordinal.
    if let path = match?.blockPath {
      jumpToTodoSource(at: path)
    } else if let position = source.anchorPosition, position <= DocumentModel.contentSize(session.document) {
      // A click can beat the next index refresh. v3 resolves the old task anchor
      // against the edited document, preferring the next selectable block.
      let blocks = DocumentModel.textBlocks(in: session.document)
      guard let block = blocks.first(where: { $0.start + $0.length >= position }) ?? blocks.last else { return }
      var offset = min(block.length,max(0,position-block.start))
      if offset < block.length {
        var start = 0
        for run in block.node.children {
          let end = start + DocumentModel.nodeSize(run)
          if offset < end { offset = start; break }
          start = end
        }
      }
      jumpToTodoSource(at: block.path, offset: offset)
    }
  }

  func workspaceContainsTodo(at url: URL, in root: URL? = nil) -> Bool {
    guard let workspace = root ?? workspace, let relative = WorkspaceFiles.relative(url.standardizedFileURL, to: workspace.standardizedFileURL),
      !WorkspaceFiles.contains(url.standardizedFileURL, in: workspace.appendingPathComponent(WorkspaceFiles.trash)), (try? BundleStore.safeURL(relative, in: workspace)) != nil else { return false }
    return true
  }

  func updateWorkspaceTodoFile(_ url: URL, in root: URL? = nil, assets: AssetTree? = nil, registerUndo: Bool = true, markdownStyle: Markdown.ProjectionStyle = .literalSafe, edit: (JSONValue) throws -> JSONValue) throws {
    guard let root = root ?? workspace, workspaceContainsTodo(at: url, in: root) else { throw BundleFailure("请选择当前工作空间中的待办。") }
    let session = sessions.first { $0.store.url.standardizedFileURL.path == url.path }
    let store = try session?.store ?? BundleStore(url: url, workspaceRoot: root, legacyCacheDirectory: legacyDatabaseCacheDirectory)
    try persistTodoEdit(store: store, session: session, assets: assets, registerUndo: registerUndo, markdownStyle: markdownStyle, edit: edit)
  }

  func persistTodoEdit(store: BundleStore, session: Session?, assets supplied: AssetTree? = nil, registerUndo: Bool = true, markdownStyle: Markdown.ProjectionStyle = .literalSafe, edit: (JSONValue) throws -> JSONValue) throws {
    if let session { try requireAutomaticSaveFinished(session) }
    if let warning = store.warning { throw BundleFailure(warning) }
    let before = session?.document ?? store.originalDocument
    let after = try edit(before)
    guard after != before else { return }
    let assets = supplied ?? session?.stagedTree ?? AssetTree()
    try store.save(after, assets: assets.files, directories: assets.directories, markdownStyle: markdownStyle)
    if let session {
      session.markAssetsCommitted(assets, document: after)
      if !registerUndo { session.undo.disableUndoRegistration() }
      defer { if !registerUndo { session.undo.enableUndoRegistration() } }
      let caret = current === session ? selection() : session.editorSelection
      change(after, session: session, rerender: current === session, undoSelection: caret)
    }
    if let workspace, WorkspaceFiles.contains(store.url, in: workspace) {
      workspaceTodos.updated(store.url, document: after)
      refreshDocumentTodos()
    }
  }

  func mutateWorkspaceTodo(_ item: WorkspaceTodo, checked: Bool?) throws {
    if let checked, let session = current, session.store.url.path == item.url.path {
      let entry = try resolveWorkspaceTodo(item, in: session.document, fallbackByOrder: true)
      guard session.store.warning == nil, let button = taskCheckbox(at: entry.path) else { throw BundleFailure("无法更新当前待办。") }
      if entry.checked != checked { setTaskFromSidebar(button, checked: checked) }
      return
    }
    try updateWorkspaceTodoFile(item.url, markdownStyle: calendarWorkspace != nil ? .v3TodoDocument : .literalSafe) { document in
      let indexed = current?.store.url.path != item.url.path
      let entry = try resolveWorkspaceTodo(item, in: document, indexed: indexed, fallbackByOrder: checked != nil)
      guard let checked else { return try removingDocumentTodo(entry, from: document, indexed: indexed) }
      if entry.checked == checked { return document }
      var task = document.node(at: entry.path)
      task["attrs"]["checked"] = .bool(checked)
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      task["attrs"]["completedAt"] = checked ? .string(formatter.string(from: dateTodoClock())) : .null
      var result = document
      result.replace(at: entry.path, with: task)
      return result
    }
  }

  private func confirmWorkspaceTodoRemoval(_ item: WorkspaceTodo) {
    let alert = NSAlert()
    alert.messageText = NativeLanguage.text("删除待办")
    alert.informativeText = NativeLanguage.deleteTodoMessage(item.entry.text)
    alert.addButton(withTitle: NativeLanguage.text("取消"))
    alert.addButton(withTitle: NativeLanguage.text("删除"))
    alert.beginSheetModal(for: window) { [weak self] result in
      guard result == .alertSecondButtonReturn, let self else { return }
      self.performAfterAutomaticSaves {
        defer { self.deferredAutomaticSaveSession = self.current }
        do { try self.mutateWorkspaceTodo(item, checked: nil) } catch { self.show(error) }
      }
    }
  }
}
