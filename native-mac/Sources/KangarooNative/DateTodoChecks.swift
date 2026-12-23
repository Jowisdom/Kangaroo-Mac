import AppKit
import KangarooCore

extension NativeApp {
  func dateTodoChecks() throws {
    let savedSessions = sessions, index = activeIndex, selection = selection(), oldRoot = workspace
    let preferences = todoPreferences, clock = dateTodoClock, auto = automaticSavingEnabled
    let wasTodo = todoPane.superview != nil, wasAttachment = attachmentPane.superview != nil, last = lastDetailPanel
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("date-todo-" + UUID().uuidString, isDirectory: true)
    let suite = UUID().uuidString
    todoPreferences = UserDefaults(suiteName: suite)!
    automaticSavingEnabled = false
    defer {
      if todoPane.superview != nil { toggleTodoPane() }
      if attachmentPane.superview != nil { toggleAttachmentPane() }
      todoPreferences.removePersistentDomain(forName: suite)
      todoPreferences = preferences
      dateTodoClock = clock
      sessions = savedSessions
      activeIndex = index
      setWorkspaceRoot(oldRoot)
      lastDetailPanel = last
      render()
      if wasTodo { toggleTodoPane() }
      if wasAttachment { toggleAttachmentPane() }
      restoreSelection(selection)
      automaticSavingEnabled = auto
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ predicate: Bool, _ explanation: String) throws {
      if !predicate { throw BundleFailure("Date todo: " + explanation) }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    setWorkspaceRoot(root)
    let realRoot = workspace!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    dateTodoClock = { now }
    func doc(_ tasks: [JSONValue]) -> JSONValue {
      .object(["type": .string("doc"), "content": .array([.object(["type": .string("taskList"), "content": .array(tasks)])])])
    }
    func task(_ id: String, _ day: String?, checked: Bool = false, stamp: String? = nil) -> JSONValue {
      var attrs: JSONValue = .object(["id": .string(id), "checked": .bool(checked)])
      if let day {
        attrs["calendar"] = .object(["startDate": .string(day), "endDate": .string(day), "allDay": .bool(true)])
      }
      if let stamp { attrs["completedAt"] = .string(stamp) }
      return .object(["type": .string("taskItem"), "attrs": attrs, "content": .array([.paragraph(id)])])
    }
    func store(_ path: String, _ tasks: [JSONValue]) throws -> BundleStore {
      let s = try BundleStore.create(at: realRoot.appendingPathComponent(path))
      try s.save(doc(tasks))
      return s
    }
    let a = try store("甲.kangaroo", [task("today", "2026-12-04"), task("day7", "2026-12-11"), task("later", "2026-12-12")])
    let b = try store("乙.kangaroo", [task("done", "2026-12-04", checked: true, stamp: "2026-12-03 15:00"), task("old", "2026-12-03"), task("free",nil)])
    let padding = Array(repeating: JSONValue.paragraph("正文"), count: 32)
    try b.save(.object(["type": .string("doc"), "content": .array(padding + b.originalDocument.children + padding)]))
    _ = try store("Dairy/2026/12/2026-12-04日记.kangaroo", [task("diary",nil)])
    _ = try store("回收站/不应显示.kangaroo", [task("trash",nil)])
    let session = Session(a)
    session.document = doc(a.originalDocument.children[0].children + [task("unsaved",nil)])
    sessions = [session]
    activeIndex = 0
    render()
    if !wasTodo { toggleTodoPane() }
    let documentButton = todoModeControl.buttons[0], dateButton = todoModeControl.buttons[1]
    func key(_ code: UInt16, _ characters: String, type: NSEvent.EventType = .keyDown) {
      let event = NSEvent.keyEvent(with: type,location: .zero,modifierFlags: [],timestamp: 0,
        windowNumber: window.windowNumber,context: nil,characters: characters,charactersIgnoringModifiers: characters,
        isARepeat: false,keyCode: code)!
      NSApp.sendEvent(event)
    }
    documentButton.performClick(nil)
    window.makeFirstResponder(documentButton)
    key(48,"\t")
    try check(window.firstResponder === dateButton && !showingDateTodos,"Tab only moves focus")
    key(49," ")
    try check(!showingDateTodos,"Space waits for release")
    key(49," ",type: .keyUp)
    try check(showingDateTodos && dateButton.state == .on && documentButton.state == .off,"Space activates the selected view")
    key(48,"\t")
    try check(window.firstResponder === dateTodoButtons.first,"date mode continues to its first filter")
    let until = Date(timeIntervalSinceNow: 8)
    while workspaceTodos.loading && Date() < until { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    // An open draft supersedes the disk index with either spelling of a bundle URL.
    workspaceTodos.updated(URL(fileURLWithPath: a.url.path,isDirectory: false),document: a.originalDocument)
    workspaceTodos.updated(URL(fileURLWithPath: a.url.path,isDirectory: true),document: a.originalDocument)
    let merged = workspaceTodos.all(in: self).filter { $0.url.path == a.url.path }
    try check(merged.count == 4 && Set(merged.map(\.key)).count == 4 && merged.contains { $0.entry.id == "unsaved" },
      "directory URL aliases produce one copy of each live task")
    func select(_ option: TodoDateFilter) {
      dateTodoButtons[TodoDateFilter.allCases.firstIndex(of: option)!].performClick(nil)
    }
    for (filter, expected): (TodoDateFilter,[String]) in [
      (.today,["diary","done","today","old"]), (.upcoming,["day7"]), (.later,["later"]), (.overdue,["old"]),
      (.unscheduled,["free","unsaved"]), (.completed,["done"]), (.unfinished,["day7","diary","free","later","old","today","unsaved"])
    ] {
      select(filter)
      if filter == .today { try mediaScreenshot(todoPane, path: "/private/tmp/kangaroo-native-todos-today.png") }
      try check(Set(visibleDateTodos?.map { $0.entry.id } ?? []) == Set(expected)
        && visibleDateTodos?.count == expected.count && dateTodoButtons.first { $0.filter == filter }?.count == expected.count,
        filter.rawValue + " membership and badge")
    }
    func todayLines() -> [String] {
      todoRows.arrangedSubviews.compactMap { view in
        if let row = view as? DocumentTodoRow { return row.dateSource?.entry.id }
        return ((view as? NSStackView)?.arrangedSubviews.first as? NSTextField)?.stringValue
      }
    }
    select(.today)
    let today = TodoDateFilter.today, overdue = TodoDateFilter.overdue
    let mixed = [today.heading(count: 3), "diary", "done", "today", overdue.heading(count: 1), "old"]
    try check(todayLines() == mixed, "today rows come before a separate overdue section")
    do {
      let original = session.document, language = NativeLanguage.current
      defer {
        session.document = original
        NativeLanguage.current = language
        refreshDocumentTodos()
      }
      // The overdue heading starts the next drawing batch after forty rows.
      NativeLanguage.current = "en"
      let extra = (1...37).map { task("additional-\($0)", "2026-12-04") }
      session.document = doc(original.children[0].children + extra)
      refreshDocumentTodos()
      let deadline = Date(timeIntervalSinceNow: 2)
      while todayLines().count < 43 && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
      }
      let lines = todayLines()
      try check(lines.first == "Today · 40" && lines.suffix(2) == ["Overdue · 1", "old"]
        && Set(lines).count == 43 && lines.count == 43, "localized section boundary in a long list")
    }
    dateTodoClock = { calendar.date(byAdding: .day, value: 1, to: now)! }
    todoDayChanged()
    try check(todayLines() == [today.heading(count: 0), overdue.heading(count: 3), "old", "diary", "today"]
      && todayAddButton?.window != nil, "rollover excludes completed tasks and keeps quick add with only overdue rows")
    dateTodoClock = { now }
    todoDayChanged()
    guard let old = visibleDateTodos?.first(where: { $0.entry.id == "old" }) else { throw BundleFailure("Missing overdue task") }
    var span = task("old", "2026-12-03")["attrs"]["calendar"]
    span["endDate"] = .string("2026-12-04")
    try editTodoSchedule(old, schedule: span, title: nil, checked: nil)
    try check(todayLines() == [today.heading(count: 4), "old", "diary", "done", "today"],
      "a multi-day task ending today moves into today exactly once")
    try editTodoSchedule(old, schedule: task("old", "2026-12-03")["attrs"]["calendar"], title: nil, checked: nil)
    try check(todayLines() == mixed, "rescheduling back restores the overdue section")
    guard let row = todoRows.arrangedSubviews.last as? DocumentTodoRow, row.dateSource?.entry.id == "old",
      let checkbox = row.arrangedSubviews.first as? NSButton else { throw BundleFailure("Missing overdue row") }
    checkbox.performClick(nil)
    let saved = try BundleStore(url: b.url)
    try check(saved.originalDocument.node(at: [padding.count,1])["attrs"]["checked"].bool && current === session
      && todayLines() == [today.heading(count: 3), "diary", "done", "today"]
      && dateTodoButtons.first { $0.filter == .today }?.count == 3
      && dateTodoButtons.first { $0.filter == .overdue }?.count == 0,
      "checking the last overdue task removes the section without switching tabs")
    select(.overdue)
    try check(visibleDateTodos?.isEmpty == true, "the standalone overdue filter updates too")
    select(.completed)
    guard let clicked = visibleDateTodos?.first(where: { $0.entry.id == "old" }) else { throw BundleFailure("Updated task missing") }
    openWorkspaceTodo(clicked)
    guard current?.store.url.path == b.url.path, let target = focused, target.nodePath == [padding.count,1,0] else {
      throw BundleFailure("Date todo: jump opens the file and selects only that task")
    }
    window.contentView?.layoutSubtreeIfNeeded()
    let clip = editorScroll.contentView
    guard let line = target.visualLines().first else { throw BundleFailure("Missing task line") }
    let targetRect = target.convert(line.rect, to: editorScroll.documentView)
    try check(todoJumpHighlight?.superview === target.listMarkerLane?.superview && todoJumpHighlight != nil,
      "highlight the matching task after opening its document")
    try check(abs(targetRect.midY - clip.bounds.midY) <= 1,
      "center task in reopened document, line \(targetRect), viewport \(clip.bounds), block \(target.convert(target.bounds, to: clip))")
    select(.today)
    showAddToday()
    addTodayField?.stringValue = "新任务"
    submitTodayTodo()
    try check(visibleDateTodos?.contains { $0.entry.text == "新任务" && $0.entry.schedule?.allDay == true } == true && current?.store.url.path == b.url.path,
      "create scheduled task in the existing diary from the form")
    let diaryURL = realRoot.appendingPathComponent("Dairy/2026/12/2026-12-04日记.kangaroo")
    let diary = try BundleStore(url: diaryURL)
    try check(DocumentTodo.entries(in: diary.originalDocument).count == 2 && diary.originalDocument.node(at: [0,1])["attrs"]["calendarDiaryOwned"].bool,
      "diary task persisted without disturbing earlier items")
    let legacyDay = calendar.date(byAdding: .day, value: 1, to: now)!
    dateTodoClock = { legacyDay }
    let legacy = try store("Dairy/2026-12-05日记 2.textbundle", [task("legacy", nil)])
    try createTodayTodo("追加到原日记")
    try check(DocumentTodo.entries(in: try BundleStore(url: legacy.url).originalDocument).last?.text == "追加到原日记"
      && !FileManager.default.fileExists(atPath: realRoot.appendingPathComponent("Dairy/2026/12/2026-12-05日记.kangaroo").path),
      "historical flat diary is reused with a suffix and TextBundle extension")
    dateTodoClock = { calendar.date(byAdding: .day, value: 2, to: now)! }
    try createTodayTodo("全新日记")
    let newDiary = try BundleStore(url: realRoot.appendingPathComponent("Dairy/2026/12/2026-12-06日记.kangaroo"))
    try check(newDiary.manifest["title"].string == "2026-12-06日记" && DocumentTodo.entries(in: newDiary.originalDocument).count == 1,
      "new dated diary has its v3 title in the manifest")
    dateTodoClock = { now }
    let legacyStamp = doc([task("无空格@+2026-12-03 08:03", nil, checked: true)])
    try check(DocumentTodo.entries(in: legacyStamp).first?.completedAt != nil && DocumentTodo.entries(in: legacyStamp, indexed: true).first?.completedAt == nil,
      "legacy timestamp differs between the v3 live editor and disk index")
    let duplicated = try store("重复标识.kangaroo", [task("same", nil), task("same", nil)])
    let repeated = WorkspaceTodo(url: duplicated.url, entry: DocumentTodo.entries(in: duplicated.originalDocument)[1])
    try mutateWorkspaceTodo(repeated, checked: true)
    let checkedDuplicate = try BundleStore(url: duplicated.url).originalDocument
    try check(!checkedDuplicate.node(at: [0,0])["attrs"]["checked"].bool && checkedDuplicate.node(at: [0,1])["attrs"]["checked"].bool,
      "checkbox falls back to the selected ordinal for duplicate IDs")
    do {
      try mutateWorkspaceTodo(repeated, checked: nil)
      throw BundleFailure("Deleted a task with ambiguous identity")
    } catch let error as BundleFailure where error.message.contains("重试") {}
    select(.today)
    showAddToday()
    guard let field = addTodayField, let form = field.superview as? TodayTodoForm else { throw BundleFailure("Missing quick add form") }
    field.stringValue = "保留草稿"
    form.setMessage("保留错误")
    visibleDateTodos = nil
    refreshDocumentTodos()
    try check(addTodayField === field && field.stringValue == "保留草稿" && form.message.stringValue == "保留错误", "refresh preserves inline draft, field and error")
    field.stringValue = "排队提交后关闭"
    performAfterAutomaticSaves {
      self.submitTodayTodo()
      self.closeAddToday()
      self.dateTodoClock = { legacyDay }
    }
    let queued = try BundleStore(url: diaryURL)
    try check(DocumentTodo.entries(in: queued.originalDocument).last?.text == "排队提交后关闭" && addTodayField == nil,
      "closing the form during a queued save retains the submitted task and date")
    dateTodoClock = { now }
    select(.later)
    toggleTodoPane()
    toggleTodoPane()
    try check(todoDateFilter == .later && showingDateTodos, "date view and category persist")
    print("PASS native workspace date todos: seven filters, separate overdue rows in Today, rescheduling, rollover, inclusive boundaries, diary projection, unsaved tabs, closed-file check and jump, quick creation and preferences.")
  }
}
