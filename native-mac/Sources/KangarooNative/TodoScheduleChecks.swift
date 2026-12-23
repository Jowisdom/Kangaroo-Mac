import AppKit
import KangarooCore

extension NativeApp {
  func todoScheduleChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-" + UUID().uuidString)
    let oldRoot = workspace, previous = sessions, index = activeIndex, caret = selection(), clock = dateTodoClock
    let auto = automaticSavingEnabled, prefs = todoPreferences, suite = UUID().uuidString
    let hadTodo = todoPane.superview != nil, hadFiles = attachmentPane.superview != nil, last = lastDetailPanel
    automaticSavingEnabled = false
    todoPreferences = UserDefaults(suiteName: suite)!
    defer {
      formatPopover?.close()
      if todoPane.superview != nil { toggleTodoPane() }
      todoPreferences.removePersistentDomain(forName: suite)
      todoPreferences = prefs
      sessions = previous
      activeIndex = index
      setWorkspaceRoot(oldRoot)
      dateTodoClock = clock
      lastDetailPanel = last
      render()
      if hadTodo { toggleTodoPane() }
      if hadFiles && attachmentPane.superview == nil { toggleAttachmentPane() }
      restoreSelection(caret)
      automaticSavingEnabled = auto
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ condition: Bool, _ description: String) throws {
      if !condition { throw BundleFailure("Todo schedule: " + description) }
    }
    func task(_ id: String, _ title: String) -> JSONValue {
      .object(["type": .string("taskItem"), "attrs": .object(["id": .string(id), "checked": .bool(false)]),
        "content": .array([.paragraph(title)])])
    }
    func list(_ items: [JSONValue]) -> JSONValue { .object(["type": .string("taskList"), "content": .array(items)]) }
    func document(_ tasks: [JSONValue]) -> JSONValue { .object(["type": .string("doc"), "content": .array([list(tasks)])]) }
    func item(_ url: URL, _ doc: JSONValue) throws -> WorkspaceTodo {
      guard let entry = DocumentTodo.entries(in: doc).first else { throw BundleFailure("Test task missing") }
      return WorkspaceTodo(url: url, entry: entry)
    }
    func formFromRow() throws -> TodoScheduleDialog {
      guard let row = todoRows.arrangedSubviews.compactMap({ $0 as? DocumentTodoRow }).first,
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: row.convert(.zero, to: nil), modifierFlags: [],
          timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw BundleFailure("Test todo row missing") }
      row.rightMouseDown(with: event)
      guard let dialog = formatPopover as? TodoScheduleDialog, dialog.isShown else { throw BundleFailure("Test schedule form missing") }
      return dialog
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    setWorkspaceRoot(root)
    let workspace = self.workspace!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 23, minute: 45))!
    dateTodoClock = { now }
    var initial = task("", "甲乙 @+2025-01-02")
    let mark = DocumentModel.settingMark(.text("甲乙"), name: "bold", attributes: .object([:]))
    initial["content"] = .array([.object(["type": .string("paragraph"), "content": .array([mark, .text(" @+2025-01-02")])])])
    initial["attrs"]["custom"] = .string("keep")
    let store = try BundleStore.create(at: workspace.appendingPathComponent("安排.kangaroo"))
    try store.save(document([initial]))
    let session = Session(store)
    sessions = [session]
    activeIndex = 0
    render()
    if !hadTodo { toggleTodoPane() }
    todoModeControl.buttons[0].performClick(nil)
    let form = try formFromRow()
    try check(form.title.currentEditor() != nil && form.title.stringValue == "甲乙" && form.start.field.stringValue == "2026-12-04"
      && form.end.field.stringValue == "2026-12-05" && form.endTime.stringValue == "00:45", "initial focus and local midnight crossing")
    form.due.scrollToVisible(form.due.bounds)
    window.contentView?.layoutSubtreeIfNeeded()
    form.due.choose.performClick(nil)
    let popupDeadline = Date(timeIntervalSinceNow: 1)
    while form.due.popover?.isShown != true && Date() < popupDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    guard let popup = form.due.popover, popup.isShown, let datePicker = popup.contentViewController?.view as? NSDatePicker else {
      throw BundleFailure("System date picker did not open from the schedule form: " + String(describing: form.due.popover) + " " + String(describing: form.due.popover?.contentViewController?.view))
    }
    datePicker.dateValue = now
    _ = NSApp.sendAction(datePicker.action!, to: datePicker.target, from: datePicker)
    let closeDeadline = Date(timeIntervalSinceNow: 1)
    while popup.isShown && Date() < closeDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    try check(!popup.isShown && form.due.dateValue == "2026-12-04", "system calendar selects a day and dismisses")
    form.due.field.stringValue = ""
    form.custom.activate(true)
    let colors = NSColorPanel.shared
    try check(colors.isVisible && form.custom.isActive, "system color panel opened")
    colors.color = NSColor(srgbRed: 0, green: 0.4, blue: 0.8, alpha: 1)
    form.custom.deactivate()
    colors.orderOut(nil)
    form.allDay.performClick(nil)
    form.reminder.selectItem(at: 7)
    form.sync()
    try check(!form.startTime.isEnabled && !form.endTime.isEnabled && !form.minutes.isHidden, "all-day and custom reminder controls")
    form.save()
    try check(form.isShown && form.error.stringValue == "请输入提前提醒的分钟数。", "invalid draft stays open")
    form.minutes.stringValue = "17"
    form.title.stringValue = "甲新乙"
    form.checked.state = .on
    form.save()
    let saved = try BundleStore(url: store.url).originalDocument
    let node = saved.node(at: [0,0]), attrs = node["attrs"], schedule = attrs["calendar"]
    try check(!form.isShown && saved == session.document && !attrs["id"].string.isEmpty && attrs["checked"].bool
      && attrs["custom"].string == "keep" && !attrs["completedAt"].string.isEmpty, "saved file, stable identity, checked timestamp and unknown fields")
    try check(schedule.object.count == 9 && schedule["allDay"].bool && schedule["startTime"] == .null
      && schedule["endTime"] == .null && schedule["reminderMinutes"] == .number(17) && schedule["dueDate"] == .null, "normalized calendar fields")
    let runs = node.children[0].children
    try check(runs.map { $0["text"].string }.joined() == "甲新乙 @+2025-01-02" && runs.contains { $0["text"].string.contains("新") && $0["marks"] == mark["marks"] },
      "rich title insertion retains adjacent marks and the legacy completion timestamp")
    let clear = try formFromRow()
    clear.title.stringValue = "未提交"
    clear.checked.state = .off
    clear.clearSchedule()
    let cleared = try BundleStore(url: store.url).originalDocument.node(at: [0,0])
    try check(cleared["attrs"]["calendar"] == .null && cleared["attrs"]["checked"].bool && cleared.children == node.children, "clear ignores unrelated draft fields")

    var crossDay: JSONValue = .object(["startDate": .string("2026-12-06"), "endDate": .string("2026-12-06"),
      "allDay": .bool(true), "startTime": .string("18:00"), "color": .string("#ABCDEF"), "reminderMinutes": .string("17"), "extra": .bool(true)])
    let scratch = try newUntitledDocument()
    scratch.document = document([task("scratch", "临时")])
    render()
    restoreSelection(.init(path: [0,0,0], range: .init(location: 1, length: 0)))
    let originalDisk = scratch.store.originalDocument, before = selection()
    _ = try editTodoSchedule(item(scratch.store.url, scratch.document), schedule: crossDay, title: nil, checked: nil)
    let normalized = scratch.document.node(at: [0,0])["attrs"]["calendar"]
    try check(scratch.dirty && selection()?.path == before?.path && selection()?.range == before?.range && (try BundleStore(url: scratch.store.url).originalDocument) == originalDisk,
      "untitled edit preserves selection and stays in memory")
    try check(normalized.object.count == 9 && normalized["color"].string == "#abcdef" && normalized["reminderMinutes"] == .number(17)
      && normalized["startTime"] == .null, "partial and historical calendar values normalize exactly once")

    let source = try BundleStore.create(at: workspace.appendingPathComponent("Dairy/2026/12/2026-12-04日记.kangaroo"))
    let target = try BundleStore.create(at: workspace.appendingPathComponent("Dairy/2026/12/2026-12-06日记.kangaroo"))
    var parent = task("parent", "父任务")
    let child = task("child", "子任务"), bytes = Data("附件数据".utf8)
    let attachment: JSONValue = .object(["type": .string("kangarooAttachment"), "attrs": .object(["href": .string("attachments/probe.txt"), "filename": .string("probe.txt")])])
    parent["content"] = .array(parent.children + [attachment, list([child])])
    let original = document([parent, task("sibling", "同行")])
    try source.save(original, assets: ["attachments/probe.txt": bytes])
    let sourceItem = try item(source.url, original)
    try target.save(document([child]))
    do {
      _ = try editTodoSchedule(sourceItem, schedule: crossDay, title: nil, checked: nil)
      throw BundleFailure("Allowed colliding nested ID")
    } catch let failure as BundleFailure where failure.message.contains("同一待办") {}
    try check(try BundleStore(url: source.url).originalDocument == original, "failed move leaves source complete")
    try target.save(document([task("existing", "已有")]))
    let moved = try editTodoSchedule(sourceItem, schedule: crossDay, title: nil, checked: nil)
    let loaded = try BundleStore(url: moved).originalDocument
    let destination = loaded.node(at: [0,1])
    try check(moved.path == target.url.path && destination["attrs"]["calendar"]["diaryOwned"].bool
      && DocumentTodo.entries(in: loaded).map(\.id) == ["existing","parent","child"]
      && DocumentTodo.entries(in: try BundleStore(url: source.url).originalDocument).map(\.id) == ["sibling"], "move preserves both diaries and child identity")
    let refs = try DocumentAssets.references(in: [destination])
    try check(refs.count == 1 && (try Data(contentsOf: BundleStore.safeURL(refs.first!, in: moved))) == bytes, "attachment readable in destination")
    crossDay["startDate"] = .string("2026-12-07")
    crossDay["endDate"] = .string("2026-12-07")
    let next = try editTodoSchedule(WorkspaceTodo(url: moved, entry: DocumentTodo.entries(in: loaded)[1]),
      schedule: crossDay, title: nil, checked: nil)
    try check(next.lastPathComponent == "2026-12-07日记.kangaroo" && DocumentTodo.entries(in: try BundleStore(url: next).originalDocument).count == 2,
      "moving into a new day creates a diary containing the whole task")
    let diary = try BundleStore(url: next)
    let treeItem = try item(next, diary.originalDocument)
    let duplicate = try BundleStore.create(at: workspace.appendingPathComponent("20261207父任务.kangaroo"))
    let duplicateDocument = duplicate.originalDocument
    let project = try convertTodoToProject(treeItem)
    let output = try BundleStore(url: project)
    let projectTask = output.originalDocument.node(at: [0,0])
    try check(project.lastPathComponent == "20261207父任务 2.kangaroo" && output.manifest["title"].string == "20261207父任务 2"
      && projectTask["attrs"]["headingLevel"].int == 1 && !projectTask["attrs"]["calendarDiaryOwned"].bool
      && !projectTask["attrs"]["calendar"]["diaryOwned"].bool
      && DocumentTodo.entries(in: output.originalDocument).map(\.id) == ["parent","child"], "dated project name, same-name suffix and detached hierarchy")
    let projectRefs = try DocumentAssets.references(in: [projectTask])
    try check(projectRefs.count == 1 && (try Data(contentsOf: BundleStore.safeURL(projectRefs.first!, in: project))) == bytes
      && DocumentTodo.entries(in: try BundleStore(url: next).originalDocument).isEmpty
      && (try BundleStore(url: duplicate.url).originalDocument) == duplicateDocument, "published project assets, source cleanup and collision preservation")
    scratch.document = document([task("reserved", "CON"), task("left", "保留")])
    render()
    let scratchDisk = scratch.store.originalDocument
    let converted = try convertTodoToProject(item(scratch.store.url, scratch.document))
    try check(converted.lastPathComponent == "_CON.kangaroo" && DocumentTodo.entries(in: scratch.document).map(\.id) == ["left"]
      && (try BundleStore(url: scratch.store.url).originalDocument) == scratchDisk, "untitled conversion leaves source changes unsaved")
    let legacy = try BundleStore.create(at: workspace.appendingPathComponent("历史资源.kangaroo"))
    var legacyItem = task("legacy", String(repeating: "a", count: 119) + "e\u{0301}")
    let image: JSONValue = .object(["type": .string("image"), "attrs": .object(["src": .string("images/旧图.png"), "alt": .string("原图")])])
    legacyItem["content"] = .array(legacyItem.children + [image])
    try legacy.save(document([legacyItem]))
    for name in ["images/旧图.png", "assets/旧附件.pdf", "attachments/保留/其他.txt"] {
      let url = try BundleStore.safeURL(name, in: legacy.url)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try bytes.write(to: url)
    }
    try legacy.updateWorkspaceMetadata(protectedAttachments: [.string("保留")])
    let legacyProject = try convertTodoToProject(item(legacy.url, legacy.originalDocument))
    let reopened = try BundleStore(url: legacyProject)
    try check(legacyProject.deletingPathExtension().lastPathComponent == String(repeating: "a", count: 119) + "e"
      && reopened.originalDocument.node(at: [0,0,1])["attrs"]["src"].string == "attachments/images/旧图.png"
      && reopened.manifest["protectedAttachments"] == .array([.string("保留")]) && reopened.manifest["rootBlockId"].string == "root",
      "v3 UTF-16 filename limits, normalized legacy image and protected manifest")
    for name in ["images/旧图.png", "assets/旧附件.pdf", "attachments/保留/其他.txt", "attachments/images/旧图.png"] {
      try check(try Data(contentsOf: BundleStore.safeURL(name, in: legacyProject)) == bytes, "legacy or protected project resource " + name)
    }
    let nested = try BundleStore.create(at: workspace.appendingPathComponent("含子待办.kangaroo"))
    var simple = task("root", "原项目")
    simple["content"] = .array(simple.children + [list([task("nested", "子任务")])])
    try nested.save(document([simple]))
    let nestedTarget = try convertTodoToProject(item(nested.url, nested.originalDocument))
    try check(try String(contentsOf: nestedTarget.appendingPathComponent("text.md"), encoding: .utf8) == "- [ ] # 原项目\n  - [ ] 子任务\n\n",
      "project Markdown uses the v3 task indentation and final newlines")
    print("PASS native todo projects: dated and reserved names, collisions, hierarchy, source preservation and readable attachments.")
    print("PASS native todo schedules: context dialog, field validation, normalized files, marked titles, untitled selections, diary transfer, assets and collision protection.")
  }
}
