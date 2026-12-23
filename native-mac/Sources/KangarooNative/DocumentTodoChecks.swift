import AppKit
import KangarooCore

extension NativeApp {
  func documentTodoChecks() throws {
    guard let session = current else { throw BundleFailure("Missing todo test document") }
    let saved = session.document, caret = selection(), prefs = todoPreferences
    let originalSessions = sessions, originalIndex = activeIndex
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".kangaroo")
    defer { try? FileManager.default.removeItem(at: directory) }
    let lastTodo = lastDetailPanel, hadTodo = todoPane.superview != nil, hadFiles = attachmentPane.superview != nil
    let suite = UUID().uuidString
    todoPreferences = UserDefaults(suiteName: suite)!
    defer {
      if todoPane.superview != nil { toggleTodoPane() }
      if attachmentPane.superview != nil { toggleAttachmentPane() }
      todoPreferences.removePersistentDomain(forName: suite)
      todoPreferences = prefs
      lastDetailPanel = lastTodo
      sessions = originalSessions
      activeIndex = originalIndex
      session.document = saved
      session.undo.removeAllActions()
      render()
      if hadTodo { toggleTodoPane() }
      if hadFiles { toggleAttachmentPane() }
      restoreSelection(caret)
    }
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw BundleFailure("Document todos: " + message) }
    }
    func task(_ id: String, _ label: String, done: Bool = false, nested: [JSONValue] = []) -> JSONValue {
      .object(["type": .string("taskItem"), "attrs": .object(["id": .string(id), "checked": .bool(done)]),
        "content": .array([.paragraph(label)] + nested)])
    }
    func list(_ tasks: [JSONValue]) -> JSONValue { .object(["type": .string("taskList"), "content": .array(tasks)]) }
    session.document = .object(["type": .string("doc"), "content": .array([list([
      task("a", "相同", nested: [list([task("child", "已完成@+2026-12-03", done: true)])]),
      task("b", "相同"), task("empty", "")]), .paragraph()])])
    render()
    if !hadTodo { todoPaneButton?.performClick(nil) }
    func rows() -> [DocumentTodoRow] { todoRows.arrangedSubviews.compactMap { $0 as? DocumentTodoRow } }
    window.contentView?.layoutSubtreeIfNeeded()
    guard rows().count == 4 else { throw BundleFailure("Missing document todo rows") }
    try check(displayedTodos?.map(\.text) == ["相同","已完成","相同",""], "document order, nested, legacy suffix and blank title")
    let initial = session.document
    session.document["content"] = .array([.paragraph("标题")] + initial.children)
    render()
    let unchanged = rows()[2]
    restoreSelection(.init(path: [0], range: .init(location: 0, length: 0)))
    focused?.insertText("新增😀", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(displayedTodos == DocumentTodo.entries(in: session.document) && rows()[2] === unchanged
      && unchanged.dateSource?.entry == displayedTodos?[2], "update task anchors without rebuilding rows")
    restoreSelection(.init(path: [1,0,0], range: .init(location: 0, length: 0)))
    focused?.insertText("改", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(rows()[2] === unchanged && rows()[0].todoLabel?.stringValue.contains("改") == true
      && displayedTodos == DocumentTodo.entries(in: session.document), "only changed task rows are rebuilt")
    session.document = initial
    session.undo.removeAllActions()
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    guard let action = rows()[2].deleteButton else { throw BundleFailure("Missing row delete button") }
    let row = rows()[2]
    try check(abs(row.convert(action.bounds, from: action).maxX - (row.bounds.maxX - 6)) < 1, "short todo delete action stays at row trailing edge")
    rows()[0].onOpen?()
    window.contentView?.layoutSubtreeIfNeeded()
    guard let parentFlash = todoJumpHighlight, let child = textViews.first(where: { $0.nodePath == [0,0,1,0,0] }) else {
      throw BundleFailure("Missing nested task or parent highlight")
    }
    try check(!child.convert(child.bounds, to: parentFlash).intersects(parentFlash.bounds),
      "highlighting the parent excludes its children")
    let twin = Session(try BundleStore.create(at: directory))
    twin.document = session.document
    sessions.append(twin)
    activateSession(twin)
    rows()[2].onOpen?()
    try check(focused?.nodePath == [0, 1, 0] && current === twin, "identical tasks in a new tab bind to that tab")
    (rows()[2].arrangedSubviews.first as? NSButton)?.performClick(nil)
    try check(twin.document.node(at: [0, 1])["attrs"]["checked"].bool && !session.document.node(at: [0, 1])["attrs"]["checked"].bool,
      "checking the identical second tab leaves the first unchanged")
    activateSession(session)
    rows()[2].onOpen?()
    try check(focused?.nodePath == [0, 1, 0] && focused?.selectedRange().location == 0, "jump to second duplicate")
    guard let checkbox = rows()[2].arrangedSubviews.first as? NSButton else { throw BundleFailure("Missing checkbox") }
    checkbox.performClick(nil)
    try check(session.document.node(at: [0, 1])["attrs"]["checked"].bool && !session.document.node(at: [0, 0])["attrs"]["checked"].bool,
      "checkbox changed only its task")
    session.undo.undo()
    try check(displayedTodos?[2].checked == false, "sidebar follows undo")
    let tree = session.document
    guard let parent = displayedTodos?.first else { throw BundleFailure("Missing parent") }
    try deleteDocumentTodo(parent, in: session)
    try check(displayedTodos?.map(\.id) == ["b", "empty"], "delete the selected task and descendants")
    session.undo.undo()
    try check(session.document == tree, "undo parent and nested task deletion")
    restoreSelection(EditorSelection(path: [1], range: .init(location: 0, length: 0)))
    guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false,
      keyCode: 17), NSApp.mainMenu?.performKeyEquivalent(with: key) == true else { throw BundleFailure("Cmd+T was not handled") }
    try check(displayedTodos?.count == 5, "Cmd+T creates a task from the editor")
    session.undo.undo()
    todoSortButton?.performClick(nil)
    try check(displayedTodos?.map(\.id) == ["a","b","empty","child"], "stable status sort")
    todoHideButton?.performClick(nil)
    try check(displayedTodos?.map(\.id) == ["a","b","empty"], "hide completed")
    func hint() -> String { (todoRows.arrangedSubviews.first as? NSTextField)?.stringValue ?? "" }
    let actions = [#selector(importAttachments), #selector(bold), #selector(italic), #selector(underline),
      #selector(strike), #selector(showToolbarLink(_:)), #selector(insertInlineMath), #selector(insertBlockMath),
      #selector(headingShortcut(_:)), #selector(toggleTodoShortcut)]
    func enabled(_ action: Selector) -> Bool {
      validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }
    try check(enabled(#selector(closeWorkspace)) == (workspace != nil), "workspace menu follows open state")
    session.document["content"] = .array([list([task("done", "完成", done: true)]), .paragraph()])
    refreshDocumentTodos()
    try check(hint().contains("已隐藏"), "filtered empty list")
    session.document["content"] = .array([.paragraph("可编辑")])
    refreshDocumentTodos()
    try check(hint().contains("Cmd+T"), "empty hint changes without a change to visible rows")
    sessions = []
    render()
    try check(hint().contains("打开或新建") && !actions.contains(where: enabled), "welcome state")
    var future = twin.store.manifest
    future["formatVersion"] = .number(99)
    try future.encoded().write(to: directory.appendingPathComponent("manifest.json"))
    twin.store = try BundleStore(url: directory)
    twin.document = session.document
    sessions = [twin]
    activeIndex = 0
    render()
    try check(hint().contains("只读") && !actions.contains(where: enabled), "read-only state")
    sessions = [session]
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 1)))
    refreshFormatTools()
    try check(actions.prefix(6).allSatisfy(enabled), "editable menus recover after closing read-only document")
    let italicKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "i", charactersIgnoringModifiers: "i",
      isARepeat: false, keyCode: 34)!
    try check(NSApp.mainMenu?.performKeyEquivalent(with: italicKey) == true &&
      session.document.node(at: [0, 0])["marks"].array.contains { $0.type == "italic" },
      "Cmd+I applies italic to selected text")
    session.undo.undo()
    var marked = task("color", "")
    let red = DocumentModel.settingMark(.text("red "), name: "textColor", attributes: .object(["color": .string("#d94949")]))
    let hot = DocumentModel.settingMark(.text("hot"), name: "textHighlight", attributes: .object(["color": .string("#e9bb32")]))
    marked["content"] = .array([.object(["type": .string("paragraph"), "content": .array([red, .object(["type": .string("hardBreak")]), hot])])])
    guard let broken = DocumentTodo.entries(in: list([marked])).first else { throw BundleFailure("Missing colored todo") }
    try check(broken.title.string == "red hot" && broken.title.attribute(.backgroundColor, at: 5, effectiveRange: nil) == nil,
      "hard break falls back to plain title")
    todoPreferences.set(false, forKey: "todo.hideCompleted")
    todoPreferences.set(false, forKey: "todo.sortByStatus")
    var blocks = (0..<320).map { JSONValue.paragraph("正文第 \($0 + 1) 段") }
    blocks[0] = list([task("start", "整理资料")])
    blocks[160] = list([task("middle", "核对课程计划", done: true)])
    blocks[319] = list([task("end", "提交报告")])
    session.document["content"] = .array(blocks)
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    guard rows().count == 3, let canvas = editorScroll.documentView else { throw BundleFailure("Missing long todo list") }
    let middle = rows()[1]
    let point = middle.convert(.init(x: middle.bounds.midX, y: middle.bounds.midY), to: nil)
    let doubleClick = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 2, pressure: 1)!
    middle.mouseEntered(with: doubleClick)
    let beforeJump = session.document
    for edge in [0, 2] {
      rows()[edge].onOpen?()
      refreshViewport()
      try check(focused?.visibleRect.isEmpty == false, "first and last tasks stay visible")
      let previous = todoJumpHighlight
      window.sendEvent(doubleClick)
      refreshViewport()
      window.contentView?.layoutSubtreeIfNeeded()
      guard let text = focused, text.nodePath == [160, 0, 0], let first = text.visualLines().first else {
        throw BundleFailure("Double click missed task")
      }
      let delta = text.convert(first.rect, to: canvas).midY - editorScroll.contentView.bounds.midY
      try check(abs(delta) <= 1, "center task from either direction, offset \(delta)")
      guard let flash = todoJumpHighlight, let checkbox = text.listMarkerLane?.marker else {
        throw BundleFailure("Missing jump highlight")
      }
      try check(previous?.superview == nil && flash.hitTest(.zero) == nil && window.firstResponder === text,
        "new jump removes the previous highlight without intercepting input")
      let body = text.convert(text.bounds, to: flash), marker = checkbox.convert(checkbox.bounds, to: flash)
      try check(flash.bounds.contains(body) && flash.bounds.contains(marker),
        "highlight \(flash.bounds) covers task \(body) and checkbox \(marker)")
    }
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-todo-jump.png")
    middle.mouseExited(with: doubleClick)
    let deadline = Date(timeIntervalSinceNow: 2)
    while todoJumpHighlight?.superview != nil && Date() < deadline {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    try check(todoJumpHighlight?.superview == nil && session.document == beforeJump && focused?.nodePath == [160,0,0],
      "jump highlight fades without changing document or caret")
    attachmentPaneButton?.performClick(nil)
    try check(attachmentPane.superview != nil && todoPane.superview == nil, "switch panel")
    detailToggleButton?.performClick(nil)
    try check(attachmentPane.superview == nil, "collapse rail")
    detailToggleButton?.performClick(nil)
    try check(attachmentPane.superview != nil, "reopen last panel")
    print("PASS native document todo list: nested and duplicate tasks, editable document state, checkbox/undo, stable sorting, hiding and detail rail navigation.")
  }
}
