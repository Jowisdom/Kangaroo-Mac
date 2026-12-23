import AppKit
import KangarooCore

extension NativeApp {
  func inlineTodoDateChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("inline-date-" + UUID().uuidString)
    let previous = sessions, index = activeIndex, caret = selection(), auto = automaticSavingEnabled
    let clock = dateTodoClock, oldRoot = workspace
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    defer {
      formatPopover?.close()
      dateTodoClock = clock
      sessions = previous
      activeIndex = index
      setWorkspaceRoot(oldRoot)
      render()
      restoreSelection(caret)
      automaticSavingEnabled = auto
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ condition: Bool, _ reason: String) throws {
      if !condition { throw BundleFailure("Inline todo date: " + reason) }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    setWorkspaceRoot(root)
    let today = Calendar(identifier: .gregorian).date(from: .init(year: 2026, month: 1, day: 31, hour: 12))!
    dateTodoClock = { today }
    func task(_ contents: [JSONValue], calendar: JSONValue = .null, id: String = "") -> JSONValue {
      .object(["type": .string("taskItem"), "attrs": .object(["id": .string(id), "calendar": calendar]), "content": .array(contents)])
    }
    func doc(_ items: [JSONValue]) -> JSONValue {
      .object(["type": .string("doc"), "content": .array([.object(["type": .string("taskList"), "content": .array(items)]), .paragraph("正文")])])
    }
    let store = try BundleStore.create(at: self.workspace!.appendingPathComponent("正文.kangaroo"))
    let diskOriginal = doc([task([.paragraph("待办🐾"), .paragraph("补充")])])
    try store.save(diskOriginal)
    let session = Session(store)
    let original = session.document
    let openedID = original.node(at: [0,0])["attrs"]["id"].string
    try check(openedID.hasPrefix("task-") && !session.dirty && !session.undo.canUndo && store.originalDocument == diskOriginal,
      "opening gives a legacy task an editing identity without saving or creating history")
    let duplicates = doc([task([.paragraph("一")], id: "kept"), task([.paragraph("二")], id: "kept"), task([.paragraph("三")], id: "  ")])
    let fixed = DocumentTodo.assigningMissingIdentities(in: duplicates) ?? duplicates
    let ids = DocumentTodo.entries(in: fixed).map(\.id)
    try check(ids.count == 3 && ids.first == "kept" && Set(ids).count == 3 && ids.dropFirst().allSatisfy { $0.hasPrefix("task-") },
      "only missing and later duplicate identities are replaced")
    sessions = [session]
    activeIndex = 0
    render()
    func view(_ path: [Int]) throws -> BlockTextView {
      guard let v = textViews.first(where: { $0.nodePath == path }) else { throw BundleFailure("Missing test block") }
      return v
    }
    let typeAt: (BlockTextView, NSRange) -> Void = { text, range in
      self.window.makeFirstResponder(text)
      text.setSelectedRange(range)
      text.insertText("@", replacementRange: .init(location: NSNotFound, length: 0))
    }
    func picker() throws -> InlineTodoDatePicker {
      guard let panel = formatPopover as? InlineTodoDatePicker, panel.isShown else { throw BundleFailure("Missing inline date picker") }
      return panel
    }
    func key(_ code: UInt16, _ panel: InlineTodoDatePicker, type: NSEvent.EventType = .keyDown, modifiers: NSEvent.ModifierFlags = []) {
      let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
      _ = panel.handle(e)
    }
    let path = [0,0,0]
    var title = try view(path)
    typeAt(title, .init(location: 1, length: 0))
    try check(formatPopover?.isShown != true, "middle of a task title uses a literal @")
    let note = try view([0,0,1])
    typeAt(note, .init(location: note.string.utf16.count, length: 0))
    try check(formatPopover?.isShown != true, "second paragraph has no trigger")
    session.document = original
    session.undo.removeAllActions()
    render()
    title = try view(path)
    typeAt(title, .init(location: title.string.utf16.count, length: 0))
    var form = try picker()
    let insertedID = session.document.node(at: [0,0])["attrs"]["id"].string
    try check(insertedID == openedID && title.string == "待办🐾@" && (window.firstResponder as? NSButton)?.accessibilityLabel() == "2026-01-31", "typed trigger, new ID and selected date")
    key(53, form)
    try check(!form.isShown && window.firstResponder === title && title.string.hasSuffix("@"), "Escape retains the trigger and restores text focus")
    session.undo.undo()
    try check(session.document == original, "one undo removes the trigger and keeps the legacy task identity")
    title = try view(path)
    typeAt(title, .init(location: title.string.utf16.count, length: 0))
    form = try picker()
    key(48, form)
    try check(window.firstResponder === currentTabButton && form.isShown, "Tab at the end of the month leaves the picker open")
    key(124, form)
    try check(window.firstResponder === currentTabButton, "calendar does not intercept keys outside it")
    let lastDay = form.contentViewController?.view.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "2026-01-31" }
    key(48, form, modifiers: [.shift])
    try check(window.firstResponder === lastDay, "backward Tab from the active tab returns to the last date")
    let arrows = form.contentViewController?.view.subviews.compactMap { $0 as? NSButton }.filter { ["‹","›"].contains($0.title) } ?? []
    window.makeFirstResponder(arrows.first)
    key(48, form, modifiers: [.shift])
    try check(window.firstResponder === detailToggleButton && form.isShown, "backward Tab from the first control reaches the details sidebar toggle")
    key(48, form)
    try check(window.firstResponder === arrows.first, "forward Tab from the sidebar returns to month navigation")
    window.makeFirstResponder(lastDay)
    key(124, form)
    try check((window.firstResponder as? NSButton)?.accessibilityLabel() == "2026-02-01", "arrow navigation crosses the month")
    key(36, form)
    let stored = try BundleStore(url: store.url).originalDocument
    let attrs = stored.node(at: [0,0])["attrs"]
    try check(stored == session.document && attrs["calendar"]["startDate"].string == "2026-02-01" && attrs["calendar"]["allDay"].bool
      && stored.node(at: path).children == original.node(at: path).children, "Enter saves only the date and consumes its @")
    session.undo.undo()
    try check(session.document == original && selection()?.range.location == "待办🐾".utf16.count
      && (try BundleStore(url: store.url).originalDocument) == stored, "quick choice is one undo and leaves the saved bundle intact")
    session.undo.redo()
    try check(session.document == stored, "redo restores the confirmed schedule")
    title = try view(path)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let badge = title.inlineDateButton else { throw BundleFailure("Missing inline date badge") }
    try check(badge.title == "📅 2026-02-01" && badge.bounds.height > 1 && !title.string.contains("📅"), "visible widget does not enter text storage")
    let short = badge.labelSize(maxWidth: 478)
    try check(abs(short.width-109.77) < 1.1 && abs(short.height-22.63) < 0.8, "short date uses the v3 inline metrics")
    badge.performClick(nil)
    form = try picker()
    let clear = form.contentViewController?.view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "清除日期" }
    try check(clear != nil, "normal note may clear date")
    window.makeFirstResponder(clear)
    key(49, form)
    try check(form.isShown && session.document == stored, "holding Space leaves the calendar and note intact")
    key(49, form, type: .keyUp)
    try check(try BundleStore(url: store.url).originalDocument.node(at: [0,0])["attrs"]["calendar"] == .null
      && (try view(path)).inlineDateButton == nil, "clear writes disk and removes widget")

    let timed: JSONValue = .object(["allDay": .bool(false), "startDate": .string("2026-03-07"), "endDate": .string("2026-03-09"),
      "startTime": .string("23:45"), "endTime": .string("00:15"), "dueDate": .string("2026-03-15"), "reminderMinutes": .number(17), "color": .string("#123456")])
    let diary = try BundleStore.create(at: self.workspace!.appendingPathComponent("Dairy/2026/03/2026-03-07日记.kangaroo"))
    try diary.save(doc([task([.paragraph("跨日")], calendar: timed, id: "fixed")]))
    let diarySession = Session(diary)
    sessions.append(diarySession)
    activateSession(diarySession)
    title = try view(path)
    try check(title.inlineDateButton?.title == "📅 2026-03-07 23:45–2026-03-09 00:15", "cross-midnight label")
    if let badge = title.inlineDateButton {
      let wide = badge.labelSize(maxWidth: 478), narrow = badge.labelSize(maxWidth: 260)
      try check(abs(wide.width-287.02) < 1.1 && abs(narrow.height-39.27) < 0.8 && narrow.width == 260,
        "cross-day label wraps as a unit, then wraps its text inside a narrow column")
    }
    title.inlineDateButton?.performClick(nil)
    form = try picker()
    try check(form.contentViewController?.view.subviews.compactMap { $0 as? NSButton }.contains { $0.title == "清除日期" } != true, "dated diary hides clear")
    form.choose(TodoDay("2026-03-08"))
    let target = try BundleStore(url: self.workspace!.appendingPathComponent("Dairy/2026/03/2026-03-08日记.kangaroo"))
    let entry = DocumentTodo.entries(in: target.originalDocument).first
    try check(entry?.id == "fixed" && entry?.schedule?.end == "2026-03-10" && entry?.schedule?.startTime == "23:45"
      && entry?.schedule?.endTime == "00:15" && entry?.schedule?.due == "2026-03-15" && entry?.schedule?.color == "#123456"
      && entry?.schedule?.reminderMinutes == 17 && DocumentTodo.entries(in: diarySession.document).isEmpty, "diary move preserves full civil-day interval and metadata")
    let scratch = try newUntitledDocument()
    scratch.document = original
    render()
    title = try view(path)
    typeAt(title, .init(location: title.string.utf16.count, length: 0))
    form = try picker()
    let previousDisk = scratch.store.originalDocument
    let placeholder = scratch.document
    activateSession(session)
    form.choose(TodoDay("2026-04-01"))
    try check(scratch.document == placeholder && scratch.store.originalDocument == previousDisk && !form.isShown, "stale picker cannot mutate a different tab")
    activateSession(scratch)
    title = try view(path)
    typeAt(title, .init(location: title.string.utf16.count, length: 0))
    let beforeChoice = scratch.document
    RunLoop.current.run(until: Date().addingTimeInterval(0.65))
    try picker().choose(TodoDay("2026-04-01"))
    try check(scratch.document.node(at: path).children.first?["text"].string == "待办🐾@" && scratch.store.originalDocument == previousDisk,
      "unsaved note consumes only the latest trigger")
    scratch.undo.undo()
    try check(scratch.document == beforeChoice && selection()?.range.location == "待办🐾@@".utf16.count, "settled draft choice undoes to its literal trigger and previous date")
    print("PASS native inline task dates: first-block typing, literal @, keyboard and focus, calendar badges, disk writes, unsaved tabs and cross-diary interval moves.")
  }
}
