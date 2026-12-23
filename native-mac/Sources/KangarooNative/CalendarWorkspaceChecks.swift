import AppKit
import KangarooCore

extension NativeApp {
  func calendarWorkspaceChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("native-calendar-"+UUID().uuidString)
    let saved = sessions, index = activeIndex, caret = selection(), oldRoot = workspace
    let clock = dateTodoClock, preferences = todoPreferences, auto = automaticSavingEnabled
    let suite = UUID().uuidString
    let left = workspacePane.superview != nil, todo = todoPane.superview != nil, attachments = attachmentPane.superview != nil
    let lastDetail = lastDetailPanel
    cancelAutomaticSaveTimer()
    automaticSavingEnabled = false
    todoPreferences = UserDefaults(suiteName: suite)!
    defer {
      formatPopover?.close()
      calendarWorkspace?.close()
      if todoPane.superview != nil { toggleTodoPane() }
      if attachmentPane.superview != nil { toggleAttachmentPane() }
      todoPreferences.removePersistentDomain(forName: suite)
      todoPreferences = preferences; dateTodoClock = clock
      sessions = saved; activeIndex = index
      setWorkspaceRoot(oldRoot)
      if left != (workspacePane.superview != nil) { toggleWorkspacePane() }
      if todo { toggleTodoPane() }
      if attachments { toggleAttachmentPane() }
      lastDetailPanel = lastDetail
      render(); restoreSelection(caret)
      automaticSavingEnabled = auto
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ ok: Bool, _ message: String) throws { if !ok { throw BundleFailure("Calendar workspace: "+message) } }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    setWorkspaceRoot(root)
    let base = workspace!
    let store = try BundleStore.create(at: base.appendingPathComponent("文档.kangaroo"))
    try store.save(.object(["type":.string("doc"),"content":.array([.paragraph("原来选中的文字")])]))
    let session = Session(store)
    sessions = [session]; activeIndex = 0
    render()
    restoreSelection(.init(path: [0],range: .init(location: 2,length: 3)))
    let old = focused, range = selection()?.range, doc = session.document
    if workspacePane.superview != nil { toggleWorkspacePane() }
    if attachmentPane.superview == nil { toggleAttachmentPane() }
    todoPreferences.set("completed",forKey:"todo.dateFilter")
    todoPreferences.set(true,forKey:"todo.sortByStatus")
    let now = Calendar(identifier: .gregorian).date(from: .init(year: 2025,month: 1,day: 1,hour: 12))!
    dateTodoClock = { now }
    let opening = CACurrentMediaTime()
    calendarButton?.performClick(nil)
    if ProcessInfo.processInfo.environment["KANGAROO_CALENDAR_BENCHMARK"] != nil {
      print("PERF calendar open via button (ms)", (CACurrentMediaTime() - opening) * 1000)
    }
    guard let panel = calendarWorkspace else { throw BundleFailure("Calendar button did not open") }
    func available(_ action: Selector) -> Bool {
      let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
      item.representedObject = "insert"
      return validateMenuItem(item)
    }
    let edits = [#selector(headingShortcut(_:)), #selector(bold), #selector(toggleBulletList), #selector(toggleBlockquote),
      #selector(toggleTodoShortcut), #selector(tableCommand(_:)), #selector(pasteAttachmentCopy(_:)),
      #selector(importAttachments), #selector(insertInlineMath)]
    try check(!edits.contains(where: available), "calendar blocks hidden editor menu commands")
    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "B",
      charactersIgnoringModifiers: "B", isARepeat: false, keyCode: 11)!
    _ = NSApp.mainMenu?.performKeyEquivalent(with: key)
    try check(session.document == doc && !session.undo.canUndo, "calendar shortcut cannot format hidden text")
    try calendarReminderChecks(panel,root: base,now: now)
    try check(panel.grid.dates.first?.key == "2024-12-30" && panel.grid.dates.last?.key == "2025-01-05"
      && panel.titleButton.title == "2024年12月30日 – 2025年1月5日","Monday week and cross-year title")
    try check(showingDateTodos && todoDateFilter == .today && todoPane.superview != nil
      && navigationWidth.constant == 36 && editorTopBar?.isHidden == true,"calendar chrome and right sidebar")
    guard let scroll = panel.grid.subviews.compactMap({ $0 as? NSScrollView }).first else { throw BundleFailure("Calendar scroll view missing") }
    try check(abs(scroll.contentView.bounds.minY-313) <= 1 && scroll.documentView?.bounds.height == 1248,"06:00 initial scroll and 48 half-hour slots")
    try mediaScreenshot(panel, path: "/private/tmp/kangaroo-native-calendar-week.png")
    if ProcessInfo.processInfo.environment["KANGAROO_CALENDAR_BENCHMARK"] != nil {
      try benchmarkCalendar(panel, url: store.url)
    }
    try checkCalendarLayout(panel, url: store.url)
    panel.advance(1)
    try check(panel.period.date.key == "2025-01-06" && panel.titleButton.title == "2025年1月6日 – 12日","week advance anchors to Monday")
    panel.setMode(.month); panel.go(to: TodoDay("2024-02-01")!)
    try mediaScreenshot(panel, path: "/private/tmp/kangaroo-native-calendar-month.png")
    try check(panel.grid.dates.count == 217 && panel.grid.dates.first?.key == "2023-10-30" && panel.grid.dates.last?.key == "2024-06-02","continuous seven-month February window")
    // Moving through the continuous range should reuse a bounded set of
    // controls. A recycled diary button must always point to its current date.
    for key in ["2024-04-01", "2024-02-01", "2023-12-01", "2024-02-01"] {
      let target = TodoDay(key)!
      panel.grid.reveal(target,time: nil)
      window.displayIfNeeded()
      let markers = panel.grid.keyboardStops.compactMap { $0 as? NSButton }
      try check(markers.count < panel.grid.dates.count && markers.contains {
        $0.accessibilityLabel()?.hasPrefix(key) == true && !$0.visibleRect.isEmpty
      }, "visible diary after recycling " + key)
    }
    _ = panel.grid.scrollTimeArea(119)
    try check(panel.grid.dates.last!.key > "2024-06-02" && panel.grid.scrollTop > 0,
      "continuous scrolling extends the last month")
    panel.go(to: TodoDay("2024-02-01")!)
    for (key, first) in [(-1,"2023-10-01"),(1,"2023-11-01")] {
      panel.go(to: TodoDay("2024-02-01")!)
      panel.grid.reveal(TodoDay("2024-03-04")!,time: nil)
      panel.advanceWithKeyboard(key)
      try check(panel.grid.scrollTop > 1 && panel.period.date.key == first, "keyboard uses active month even after scrolling")
      let deadline = Date(timeIntervalSinceNow: 2)
      while panel.keyboardRange != nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
      try check(panel.period.date == panel.grid.viewportCenterThursday && panel.period.date.weekday == 4 && panel.period.date.firstOfMonth()?.key == first, "keyboard recenters on the target month’s visible Thursday")
    }
    panel.go(to: TodoDay("2024-02-01")!)
    panel.advance(1)
    try check(panel.period.date.key == "2024-03-01","next visible month")
    panel.close()
    try check(available(#selector(toggleBlockquote)), "editor commands restored after calendar")
    try check(workspacePane.superview == nil && attachmentPane.superview != nil && todoDateFilter == .completed && !showingDateTodos
      && todoPreferences.bool(forKey:"todo.sortByStatus") && session.document == doc && selection()?.range == range && focused === old,
      "editor selection and panel state restored without rewriting document")
    calendarButton?.performClick(nil)
    guard let active = calendarWorkspace else { throw BundleFailure("Calendar failed to reopen") }
    try check(active.period.mode == .month && active.period.date.key == "2024-03-01","reopen restores view and date")
    let day = TodoDay("2024-03-12")!, next = day.adding(days: 1)!
    active.setMode(.week); active.go(to: day)
    active.newTask(start: day,end: next,from: 1380,until: 0)
    guard let form = formatPopover as? TodoScheduleDialog else { throw BundleFailure("New task form missing") }
    try check(form.checked.isEnabled == false && form.endTime.stringValue == "00:00","next-day midnight default")
    form.title.stringValue = "  跨午夜  "; form.save()
    let url = try calendarDiaryURL(for: day.key,in: base)
    let firstSave = try BundleStore(url: url)
    let content = firstSave.originalDocument
    try check(content.children.map(\.type) == ["heading","paragraph","taskList"] && (try String(contentsOf: url.appendingPathComponent("text.md"),encoding: .utf8)) == "# 2024-03-12日记\n\n\n\n- [ ] 跨午夜\n\n","v3 new calendar diary JSON and Markdown")
    let item = WorkspaceTodo(url: url,entry: DocumentTodo.entries(in: content)[0])
    try check(item.entry.text == "跨午夜" && item.entry.schedule?.end == next.key && item.entry.id.hasPrefix("task-"),"timed task persistence")
    func locateButton(_ view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.accessibilityLabel() == "跳转到日历" { return button }
      return view.subviews.lazy.compactMap(locateButton).first
    }
    active.go(to: TodoDay("2024-05-01")!)
    showTodoSchedule(item)
    guard let settings = formatPopover as? TodoScheduleDialog,
      let button = settings.contentViewController.flatMap({ locateButton($0.view) }), button.isEnabled else { throw BundleFailure("Missing locate action") }
    settings.start.field.stringValue = "2024-06-02"
    button.performClick(nil)
    try check(!settings.isShown && active.period.mode == .week && active.period.date == day
      && active.located?.day == day && active.located?.todo == item.key && active.grid.scrollTop > 313
      && (try BundleStore(url: url).originalDocument) == content, "locate uses the saved date, scrolls to the timed event, highlights the correct identity and leaves the file intact")
    for completed in [true, false] {
      active.refreshEvents()
      let label = (completed ? "完成：" : "取消完成：") + item.entry.text
      guard let box = active.grid.keyboardStops.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == label })
      else { throw BundleFailure("Calendar: missing completion control") }
      box.performClick(nil)
      let saved = DocumentTodo.entries(in: try BundleStore(url: url).originalDocument).first
      try check(saved?.checked == completed && saved?.schedule == item.entry.schedule, "card toggles completion without moving the task")
    }
    var moved = item.entry.schedule!.calendarAttributes(diaryOwned: true)
    moved["startDate"] = .string(next.key); moved["endDate"] = .string(next.adding(days: 1)!.key)
    _ = try editTodoSchedule(item,schedule: moved,title: "保留新标题",checked: true,recordCalendarUndo: true)
    active.undoSchedule()
    let restored = DocumentTodo.entries(in: try BundleStore(url: url).originalDocument).first
    try check(restored?.id == item.entry.id && restored?.schedule?.start == day.key && restored?.checked == true && restored?.text == "保留新标题"
      && calendarUndo == nil,"calendar undo moves a timed task back independently of title and completion")
    let returnedFrom = try calendarDiaryURL(for: next.key,in: base)
    try check(try BundleStore(url: returnedFrom).originalDocument.children.last == .object(["type":.string("paragraph")])
      && String(contentsOf: returnedFrom.appendingPathComponent("text.md"),encoding: .utf8) == "# 2024-03-13日记\n\n",
      "undo leaves the v3 empty destination diary and Markdown")
    try calendarDragChecks(in: active,root: base,day: day)
    try calendarSelectionChecks(active)
    let marker = TodoDay("2024-03-20")!
    let createMenu = active.dayMenu(marker)!
    try check(createMenu.items.map(\.title) == ["新建待办","新建日记"], "empty date menu")
    createMenu.performActionForItem(at: 0)
    guard let newForm = formatPopover as? TodoScheduleDialog else { throw BundleFailure("Missing new task form") }
    try check(newForm.start.field.stringValue == marker.key && newForm.allDay.state == .on, "date menu creates all-day task")
    newForm.close()
    createMenu.performActionForItem(at: 1)
    let newURL = try calendarDiaryURL(for: marker.key,in: base)
    try check(calendarWorkspace == nil && current?.store.url.standardizedFileURL == newURL.standardizedFileURL
      && current?.document.children.map(\.type) == ["heading","paragraph"]
      && (try String(contentsOf: newURL.appendingPathComponent("text.md"),encoding: .utf8)) == "# 2024-03-20日记","diary marker opens canonical template")
    let unscheduled = JSONValue.object(["type":.string("taskItem"),"attrs":.object(["id":.string("diary-inferred")]),"content":.array([.paragraph("日记待办")])])
    let list = JSONValue.object(["type":.string("taskList"),"content":.array([unscheduled])])
    let diaryDocument = JSONValue.object(["type":.string("doc"),"content":.array([list])])
    try current!.store.save(diaryDocument)
    current!.document = diaryDocument
    render()
    let diaryTodo = WorkspaceTodo(url: newURL, entry: DocumentTodo.entries(in: diaryDocument)[0])
    toggleCalendarWorkspace()
    openWorkspaceTodo(diaryTodo)
    try check(calendarWorkspace == nil && current?.store.url == newURL && focused?.nodePath == [0, 0, 0],
      "calendar detail to-do opens its source even in the current tab")
    showTodoSchedule(diaryTodo)
    guard let inferredForm = formatPopover as? TodoScheduleDialog, let inferredButton = inferredForm.contentViewController.flatMap({ locateButton($0.view) }) else {
      throw BundleFailure("Missing inferred diary settings")
    }
    try check(inferredButton.isEnabled, "document sidebar enables locating an inferred diary task")
    inferredButton.performClick(nil)
    try check(calendarWorkspace?.located?.day == marker && calendarWorkspace?.located?.todo.id == "diary-inferred",
      "inferred diary jump uses its filename without writing an explicit schedule")
    guard let context = calendarWorkspace else { throw BundleFailure("Missing active calendar") }
    for suffix in [" 2"," 10"] {
      let duplicate = newURL.deletingLastPathComponent().appendingPathComponent(marker.key + "日记" + suffix + ".kangaroo")
      try FileManager.default.copyItem(at: newURL,to: duplicate)
    }
    let diaries = try calendarDiaries(for: marker.key,in: base)
    try check(diaries.count == 3 && diaries.first?.lastPathComponent.contains(" 10.") == true, "same-day diary filename order: \(diaries.map(\.path))")
    func confirmDeletion(_ response: NSApplication.ModalResponse) throws {
      let menu = context.dayMenu(marker)!
      try check(menu.items.map(\.title) == ["新建待办","打开当天日记","新建日记","","删除当天日记"], "existing diary menu order")
      menu.performActionForItem(at: 4)
      guard let sheet = window.attachedSheet else { throw BundleFailure("Missing diary deletion confirmation") }
      window.endSheet(sheet,returnCode: response)
      let limit = Date(timeIntervalSinceNow: 2)
      while Date() < limit && (window.attachedSheet != nil ||
        (response == .alertSecondButtonReturn && FileManager.default.fileExists(atPath: diaries.last!.path))) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
      }
    }
    try confirmDeletion(.alertFirstButtonReturn)
    try check(diaries.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } && calendarWorkspace === context, "cancel preserves all diaries and calendar")
    try confirmDeletion(.alertSecondButtonReturn)
    try check(try calendarDiaries(for: marker.key,in: base).isEmpty && TrashStore(root: base).items().count == 3
      && calendarWorkspace === context, "confirm moves all same-day diaries into workspace trash and keeps calendar open")
    calendarWorkspace?.close()
    let initialCount = sessions.count
    toggleCalendarWorkspace()
    closeCurrentTab()
    try check(calendarWorkspace == nil && sessions.count == initialCount, "Cmd+W only exits calendar")
    toggleCalendarWorkspace()
    let draft = try newUntitledDocument()
    defer { draft.removeUntitledBackingStore() }
    try check(calendarWorkspace == nil && current === draft, "new document exits calendar")
    toggleCalendarWorkspace()
    open(store.url)
    try check(calendarWorkspace == nil && current === session, "opening an existing document exits calendar")
    toggleCalendarWorkspace()
    previousTab()
    try check(calendarWorkspace == nil && current === draft, "switching tabs exits calendar")
    print("PASS native calendar workspace: entry and restored panels, weekly and monthly navigation, timed diary creation, schedule undo and reader-compatible diary templates, plus locating explicit and inferred tasks.")
  }
}

extension NativeApp {
  private func checkCalendarLayout(_ panel: CalendarWorkspace, url: URL) throws {
    let frame = window.frame, original = panel.items, period = panel.period, language = NativeLanguage.current
    let oldAppearance = calendarAppearance
    let diaries = panel.diaryDays
    defer {
      NativeLanguage.current = language
      calendarAppearance = oldAppearance
      window.setFrame(frame, display: true)
      panel.items = original
      panel.diaryDays = diaries
      panel.period = period
      panel.updateLanguage()
      panel.setMode(period.mode)
    }
    func task(_ title: String, _ from: String, _ until: String, _ color: String) -> WorkspaceTodo {
      let date = period.date.key
      let schedule = TodoSchedule(.object(["startDate": .string(date), "endDate": .string(date),
        "startTime": .string(from), "endTime": .string(until), "allDay": .bool(false), "color": .string(color)]))
      let entry = DocumentTodo(ordinal: 0, path: [], blockPath: nil, id: title, checked: false,
        text: title, runs: [], schedule: schedule, completedAt: nil)
      return WorkspaceTodo(url: url, entry: entry)
    }
    let sample = [task("项目讨论", "08:00", "09:30", "#179b83"),
      task("评审", "08:30", "10:00", "#9462ce"), task("电话", "10:00", "10:15", "#3982d4")]
    window.setFrame(.init(origin: frame.origin, size: .init(width: 850, height: 620)), display: true)
    panel.items = sample
    panel.diaryDays = [period.date.key]
    for language in ["zh", "en"] {
      NativeLanguage.current = language
      panel.updateLanguage()
      panel.setMode(.week)
      window.contentView?.layoutSubtreeIfNeeded()
      guard let toolbar = panel.titleButton.superview, let viewport = toolbar.enclosingScrollView,
        toolbar.bounds.width <= viewport.bounds.width + 1 else {
        throw BundleFailure("Calendar: narrow toolbar scrolls off screen")
      }
      let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
      for (index, button) in buttons.enumerated() {
        guard toolbar.bounds.contains(button.frame),
          !buttons.dropFirst(index+1).contains(where: { $0.frame.intersects(button.frame) })
        else { throw BundleFailure("Calendar: clipped or overlapping toolbar buttons") }
      }
      let cards = panel.grid.timeArea.subviews.filter { $0.toolTip != nil }
      guard cards.count == 3, !cards[0].frame.intersects(cards[1].frame),
        cards[2].frame.width > cards[0].frame.width else {
        throw BundleFailure("Calendar: simultaneous appointments must have separate lanes")
      }
      let top = panel.grid.scrollTop, originalColor = cards[0].layer?.backgroundColor
      calendarAppearance[NativeTheme.current] = 80
      guard cards[0].layer?.backgroundColor != originalColor, cards[0].superview === panel.grid.timeArea,
        panel.grid.scrollTop == top else { throw BundleFailure("Calendar: live tint must repaint in place") }
      calendarAppearance = oldAppearance
      guard cards[0].layer?.backgroundColor == originalColor else { throw BundleFailure("Calendar: restore event tint") }
      let short = cards[2]
      guard let box = short.subviews.first as? NSButton, short.hitTest(.init(
        x: short.frame.minX + box.frame.midX, y: short.frame.minY + 2)) === box
      else { throw BundleFailure("Calendar: resize handle obstructs a short event's checkbox") }
      if ProcessInfo.processInfo.environment["KANGAROO_CALENDAR_BENCHMARK"] != nil {
        try mediaScreenshot(panel, path: "/private/tmp/calendar-narrow-\(language).png")
      }
    }
    panel.setMode(.month)
    panel.grid.reveal(period.date, time: nil)
    let markers = panel.grid.keyboardStops.filter { ($0 as? NSButton)?.accessibilityLabel()?.hasPrefix(period.date.key) == true }
    guard let marker = markers.first, let day = period.date.adding(days: 7),
      let below = panel.grid.keyboardStops.first(where: { ($0 as? NSButton)?.accessibilityLabel()?.hasPrefix(day.key) == true })
    else { throw BundleFailure("Calendar: missing month markers") }
    let cell = CalendarDropCell(day: period.date, minute: nil)
    panel.grid.showSelection(CalendarCellRange(cell, cell))
    let height = below.frame.minY - marker.frame.minY
    guard panel.grid.timeArea.subviews.contains(where: { abs($0.frame.height - (height - 1)) < 0.5 }) else {
      throw BundleFailure("Calendar: selected day does not fill its month row")
    }
    panel.grid.showSelection(nil)
    guard let more = panel.grid.timeArea.subviews.compactMap({ $0 as? NSButton }).first(where: {
      $0.accessibilityLabel()?.hasSuffix("+2 more") == true
    }) else { throw BundleFailure("Calendar: crowded month cell should disclose two more entries") }
    more.performClick(nil)
    guard let popup = panel.grid.overflowPopup, popup.isShown, let content = popup.contentViewController?.view,
      let list = content.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView,
      list.subviews.compactMap({ $0.toolTip.map { String($0.prefix(5)) } }) == ["08:00", "08:30", "10:00"]
    else { throw BundleFailure("Calendar: expected all three appointments in chronological order") }
    if ProcessInfo.processInfo.environment["KANGAROO_CALENDAR_BENCHMARK"] != nil {
      try mediaScreenshot(content, path: "/private/tmp/calendar-overflow.png")
    }
    popup.close()
    let top = marker.frame.minY - panel.grid.scrollTop
    window.setFrame(.init(origin: frame.origin, size: .init(width: 900, height: 800)), display: true)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let resized = panel.grid.keyboardStops.first(where: { ($0 as? NSButton)?.accessibilityLabel()?.hasPrefix(period.date.key) == true }),
      abs(resized.frame.minY - panel.grid.scrollTop - top) < 1 else {
      throw BundleFailure("Calendar: window resize moved the visible week")
    }
    print("PASS calendar layout: bilingual narrow toolbar, concurrent appointments, month selection, overflow and resize")
  }

  // Run identical in-window workloads in Debug or Release without touching workspace files.
  private func benchmarkCalendar(_ panel: CalendarWorkspace, url: URL) throws {
    let period = panel.period, saved = panel.items
    defer {
      panel.items = saved
      panel.period = period
      panel.setMode(period.mode)
    }
    var sample: [WorkspaceTodo] = []
    let colors = ["#3982d4", "#169e83", "#9661cb", "#e59234"]
    let names = ["讨论设计方案", "项目进度同步", "复盘会议", "整理阅读笔记"]
    for i in -100...100 {
      let day = period.date.adding(days: i)!
      let j = abs(i) % colors.count
      let start = 8 + j * 2
      let source: JSONValue = .object(["startDate":.string(day.key), "endDate":.string(day.key),
        "startTime":.string(String(format: "%02d:00", start)), "endTime":.string(String(format: "%02d:30", start+1)),
        "allDay":.bool(j == 3), "color":.string(colors[j])])
      let task: JSONValue = .object(["type":.string("taskItem"),"attrs":.object(["taskId":.string("test-\(i)"),
        "checked":.bool(i == -1),"calendar":source]),"content":.array([.paragraph(names[j])])])
      let list = JSONValue.object(["type":.string("taskList"),"content":.array([task])])
      let doc = JSONValue.object(["type":.string("doc"),"content":.array([list])])
      sample.append(WorkspaceTodo(url: url,entry: DocumentTodo.entries(in: doc)[0]))
    }
    for mode in [CalendarMode.week, .month, .day] {
      panel.items = sample
      panel.setMode(mode)
      panel.go(to: period.date)
      window.displayIfNeeded()
      var times: [Double] = []
      for i in 0..<10 {
        let start = CACurrentMediaTime()
        panel.advance(i.isMultiple(of: 2) ? 1 : -1)
        window.displayIfNeeded()
        times.append((CACurrentMediaTime() - start) * 1000)
      }
      let sorted = times.sorted()
      print("PERF calendar \(mode) 201 events median ms", (sorted[4] + sorted[5])/2)
      panel.go(to: period.date)
      try mediaScreenshot(panel,path: "/private/tmp/calendar-sample-\(mode).png")
      if mode != .day, let light = ThemePalette.all.first(where: { !$0.isDark }) {
        let old = NativeTheme.current, appearance = window.appearance
        defer {
          NativeTheme.current = old
          window.appearance = appearance
          paintTheme()
          panel.updateTheme()
        }
        NativeTheme.current = light
        window.appearance = NSAppearance(named: .aqua)
        paintTheme()
        panel.updateTheme()
        try mediaScreenshot(panel,path: "/private/tmp/calendar-light-\(mode).png")
        if mode == .week {
          let initial = calendarAppearance
          defer { calendarAppearance = initial }
          for percent in [12, 28, 55, 100] {
            calendarAppearance.light = percent
            try mediaScreenshot(panel, path: "/private/tmp/calendar-tint-\(percent).png")
          }
        }
      }
    }
  }
}
