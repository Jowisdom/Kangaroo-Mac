import AppKit
import KangarooCore

extension NativeApp {
  func editorTypingChecks() throws {
    let previousSessions = sessions, previousIndex = activeIndex
    let previousSelection = selection(), previousTheme = NativeTheme.current.id
    let previousAuto = automaticSavingEnabled, previousDelay = automaticSaveDelay
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kangaroo-typing-\(UUID().uuidString)")
    let session = Session(try BundleStore.create(at: directory.appendingPathComponent("输入.kangaroo")))
    let windowFrame = window.frame
    defer {
      cancelAutomaticSaveTimer()
      session.undo.removeAllActions()
      sessions = previousSessions
      activeIndex = previousIndex
      automaticSavingEnabled = previousAuto
      automaticSaveDelay = previousDelay
      window.setFrame(windowFrame, display: false)
      applyTheme(previousTheme, persist: false)
      restoreSelection(previousSelection)
      try? FileManager.default.removeItem(at: directory)
    }
    automaticSavingEnabled = false
    sessions = [session]
    activeIndex = 0
    applyTheme("light-snow", persist: false)
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw BundleFailure("Editor typing: " + message) }
    }
    func layout() {
      window.contentView?.layoutSubtreeIfNeeded()
      editorScroll.layoutSubtreeIfNeeded()
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
      layout()
    }
    func caret(_ path: [Int], _ location: Int) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: location, length: 0)))
      layout()
    }
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode) else { throw BundleFailure("Cannot create native keystroke") }
      window.sendEvent(event)
      layout()
    }
    func list(_ type: String, _ values: [String]) -> JSONValue {
      let isTask = type == "taskList"
      let items = values.enumerated().map { index, value in
        var item = JSONValue.object(["type": .string(isTask ? "taskItem" : "listItem"), "content": .array([.paragraph(value)])])
        if isTask { item["attrs"] = .object(["id": .string("task-\(index)"), "checked": .bool(index == 2)]) }
        return item
      }
      return .object(["type": .string(type), "content": .array(items)])
    }
    func shortcut(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) throws -> Bool {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
        isARepeat: false, keyCode: code) else { throw BundleFailure("Cannot create shortcut") }
      let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) == true
      layout()
      return handled
    }
    func settleEdit() {
      RunLoop.current.run(until: Date().addingTimeInterval(0.09))
      layout()
    }
    func lineY() throws -> CGFloat {
      guard let line = focused, let rect = line.insertionRect(at: line.selectedRange().location) else {
        throw BundleFailure("Missing focused line after shortcut")
      }
      return line.convert(rect, to: editorScroll.contentView).minY - editorScroll.contentView.bounds.minY
    }
    func undoFromBlankLine(count: Int, index: Int, edit: String) throws {
      var nodes = (0..<count).map { i in
        JSONValue.paragraph("第\(i)段 " + String(repeating: "正文 abcdef ", count: i % 3 == 0 ? 24 : 1))
      }
      let title = "提交RAL审稿"
      let nestedBlank = edit == "nested"
      var task = list("taskList", nestedBlank ? [title, ""] : [title])
      var item = task.children[0]
      item["attrs"]["headingLevel"] = .number(2)
      item["attrs"]["calendar"] = .object(["startDate": .string("2026-12-21"),
        "endDate": .string("2026-12-21"), "allDay": .bool(true)])
      task.replace(at: [0], with: item)
      nodes[index] = task
      nodes[index + 1] = .paragraph()
      load(nodes)
      let path = [index, 0, 0]
      caret(path, title.utf16.count)
      settleEdit()
      let original = session.document
      switch edit {
      case "heading", "nested": try check(try shortcut("1", 18), "format dated task")
      case "text": focused?.insertText("！", replacementRange: focused!.selectedRange())
      case "wrap": focused?.insertText(String(repeating: "新增内容 ", count: 18), replacementRange: focused!.selectedRange())
      default: try check(try shortcut("t", 17), "unwrap dated task")
      }
      let changed = session.document
      try check(changed != original, "edit previous row")
      let blank = nestedBlank ? [index, 1, 0] : [index + 1]
      caret(blank, 0)
      settleEdit()
      func rowTop() throws -> CGFloat {
        guard let row = textViews.first(where: { $0.nodePath.first == index }) else {
          throw BundleFailure("Missing edited row")
        }
        return row.convert(row.bounds, to: editorScroll.contentView).minY - editorScroll.contentView.bounds.minY
      }
      scrollDocument(to: editorScroll.contentView.bounds.minY + (try rowTop()) - 160)
      settleEdit()
      let top = try rowTop()
      try check(focused?.nodePath == blank && focused?.string.isEmpty == true && top > 0, "empty row focused")
      for redo in [false, true, false] {
        try check(try shortcut(redo ? "Z" : "z", 6, redo ? [.command, .shift] : .command), "history command")
        let immediate = try rowTop()
        settleEdit()
        let final = try rowTop()
        try check(session.document == (redo ? changed : original) && focused?.nodePath == (redo ? blank : path),
          "history restores the document and caret for \(edit)")
        try check(abs(immediate - top) < 1 && abs(final - top) < 1,
          "\(edit) redo=\(redo) \(index)/\(count) shifted from \(top) to \(immediate), then \(final)")
      }
      scrollDocument(to: 0)
    }
    try undoFromBlankLine(count: 360, index: 181, edit: "text")
    try undoFromBlankLine(count: 360, index: 181, edit: "heading")
    try undoFromBlankLine(count: 360, index: 181, edit: "unwrap")
    try undoFromBlankLine(count: 120, index: 118, edit: "wrap")
    try undoFromBlankLine(count: 120, index: 82, edit: "nested")
    print("PASS undo from blank line after dated task editing")
    func checkFormatting(_ count: Int, _ index: Int, mixed: Bool) throws {
      var lines = (0..<count).map {
        JSONValue.paragraph("第\($0)行 " + String(repeating: "中英文 abcdefg ", count: $0 % 4 == 2 ? 22 : 1))
      }
      if mixed {
        for i in stride(from: 7, to: count, by: 8) where i != index {
          lines[i] = .object(["type": .string("kangarooAttachment"),
            "attrs": .object(["href": .string("attachments/test.txt")])])
        }
      }
      lines[index] = .paragraph("需要转换的文本")
      load(lines)
      caret([index], 3)
      settleEdit()
      scrollDocument(to: editorScroll.contentView.bounds.minY + (try lineY()) - 240)
      settleEdit()
      let initial = try lineY()
      func stable(_ name: String) throws {
        let first = try lineY()
        settleEdit()
        let last = try lineY()
        try check(abs(first - initial) < 1 && abs(last - initial) < 1,
          "\(name) at \(index)/\(count) moved from \(initial) to \(first), then \(last)")
        try check(focused?.string == "需要转换的文本" && focused?.selectedRange().location == 3, "\(name) caret")
      }
      try check(try shortcut("t", 17) && session.document.children[index].type == "taskList", "Cmd-T")
      try stable("Cmd-T")
      try check(try shortcut("z", 6) && session.document.children[index].type == "paragraph", "Cmd-Z")
      try stable("Undo task")
      try check(try shortcut("Z", 6, [.command, .shift]) && session.document.children[index].type == "taskList", "Shift-Cmd-Z")
      try stable("Redo task")
      try check(try shortcut("t", 17) && session.document.children[index].type == "paragraph", "remove task")
      try stable("Remove task")
      for (level, code) in [UInt16(29), 18, 19, 20, 21, 23, 22].enumerated().dropFirst() {
        try check(try shortcut(String(level), code) && selectedHeadingLevel() == level, "Cmd-\(level) heading")
        try stable("Cmd-\(level)")
      }
      try check(try shortcut("t", 17) && selectedHeadingLevel() == 6, "heading becomes a task")
      try stable("Heading task")
      try check(try shortcut("t", 17) && selectedHeadingLevel() == 6, "task becomes a heading")
      try stable("Restore heading")
      try check(try shortcut("0", 29) && selectedHeadingLevel() == 0, "Cmd-0 body")
      try stable("Body")
      if mixed {
        for (key, code, kind) in [("7", UInt16(26), "orderedList"), ("8", 28, "bulletList"),
          ("9", 25, "taskList"), ("B", 11, "blockquote")] {
          let card = mediaViews.first
          try check(try shortcut(key, code, [.command, .shift]) && session.document.children[index].type == kind,
            "Cmd-Shift-\(key)")
          try stable(kind)
          try check(card === mediaViews.first, "formatting rebuilt unrelated attachments")
          let shifted = ["7": "&", "8": "*", "9": "("][key] ?? key
          try check(try shortcut(shifted, code, [.command, .shift]) && session.document.children[index].type == "paragraph",
            "remove \(kind)")
          try stable("Remove \(kind)")
        }
        try check(try shortcut("2", 19) && shortcut("2", 19) && selectedHeadingLevel() == 0,
          "pressing the same heading key twice restores body text")
        try stable("Toggle heading")
        try check(try shortcut("c", 8, [.command, .option]) && session.document.children[index].type == "codeBlock",
          "Cmd-Option-C creates code")
        try stable("Code")
        try check(try shortcut("c", 8, [.command, .option]) && session.document.children[index].type == "paragraph",
          "Cmd-Option-C removes code")
        try stable("Remove code")
        let range = NSRange(location: 3, length: 2)
        focused?.setSelectedRange(range)
        for (key, code, mark) in [("b", UInt16(11), "bold"), ("i", 34, "italic"), ("u", 32, "underline")] {
          try check(try shortcut(key, code) && focused?.selectedRange() == range &&
            session.document.children[index].children.contains { $0["marks"].array.contains { $0.type == mark } },
            "Cmd-\(key) preserves local selection")
          try stable(mark)
        }
      }
      scrollDocument(to: 0)
    }
    try checkFormatting(360, 181, mixed: false)
    try checkFormatting(128, 67, mixed: true)
    try checkFormatting(90, 89, mixed: false)
    print("PASS editor shortcuts and viewport stability")
    func checkBlankLine(_ count: Int, _ index: Int, mixed: Bool, forward: Bool) throws {
      var lines = (0..<count).map {
        JSONValue.paragraph("第\($0)行 " + String(repeating: "abcdefg", count: $0 % 5 == 2 ? 20 : 1))
      }
      if mixed {
        for i in stride(from: 7, to: count, by: 8) {
          lines[i] = .object(["type": .string("kangarooAttachment"),
            "attrs": .object(["href": .string("attachments/test.txt")])])
        }
      }
      lines[index - 1] = .paragraph("previous")
      lines[index] = .paragraph()
      load(lines)
      let survivor = [index - 1]
      caret(forward ? survivor : [index], forward ? 8 : 0)
      func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.10))
        layout()
      }
      settle()
      let clip = editorScroll.contentView
      guard let cursor = focused else { throw BundleFailure("No caret for deletion") }
      scrollDocument(to: cursor.convert(cursor.bounds, to: clip).minY - 280)
      settle()
      guard let line = textViews.first(where: { $0.nodePath == survivor }) else {
        throw BundleFailure("Missing line before deletion at \(index)")
      }
      let y = line.convert(line.bounds, to: nil).minY
      func checkPosition(_ step: String) throws {
        let text = textViews.first(where: { $0.nodePath == survivor })
        let currentY = text.map { $0.convert($0.bounds, to: nil).minY } ?? -1
        try check(abs(currentY - y) < 1, "\(step) moved paragraph \(index) in \(count) rows from \(y) to \(currentY)")
      }
      try press(forward ? "\u{f728}" : "\u{7f}", keyCode: forward ? 117 : 51)
      try checkPosition("Delete")
      if mixed && index == count - 1 {
        // Reproduce a clip bounds notification trimming the reserved space
        // before the next display pass, without relying on AppKit timing.
        editorPage.trimVisibleBottom(clip.bounds.maxY - 15)
        layout()
      }
      settle()
      try checkPosition("Deferred layout")
      try check(session.document.children.count == count - 1 && focused?.nodePath == survivor &&
        focused?.selectedRange() == NSRange(location: 8, length: 0), "delete only the empty paragraph")
      for _ in 0..<3 {
        session.undo.undo()
        settle()
        try check(session.document.children == lines, "restore deleted line")
        try checkPosition("Undo")
        session.undo.redo()
        settle()
        try checkPosition("Redo")
      }
      scrollDocument(to: 0)
    }
    try checkBlankLine(140, 139, mixed: false, forward: false)
    try checkBlankLine(140, 139, mixed: false, forward: true)
    try checkBlankLine(300, 299, mixed: true, forward: false)
    try checkBlankLine(300, 162, mixed: false, forward: false)
    try checkBlankLine(300, 163, mixed: true, forward: false)
    try checkBlankLine(140, 72, mixed: true, forward: true)
    print("PASS blank paragraph deletion: bottom, page boundary, attachments, undo and redo")

    let tasks = list("taskList", ["asdasdfa", "1", "2", "3", "4"])
    let task = [0, 4, 0]
    load([tasks])
    caret(task, 1)
    let originalView = focused
    let originalOffset = editorScroll.contentView.bounds.origin
    try press(" ", keyCode: 49)
    try check(focused === originalView && window.firstResponder === originalView && selection()?.path == task
      && selection()?.range == NSRange(location: 2, length: 0)
      && session.document.node(at: task).children.first?["text"].string == "4 ", "Space after 4 in the screenshot's five-task document")
    try check(editorScroll.contentView.bounds.origin == originalOffset, "Space in a visible task does not move the viewport")
    try press("5", keyCode: 23)
    try check(session.document.node(at: task).children.first?["text"].string == "4 5", "typing after the space continues in the same task")

    load([list("taskList", ["asdasdfa", "1", "2", "3", ""])])
    caret(task, 0)
    try press("4", keyCode: 21)
    try press(" ", keyCode: 49)
    try check(focused?.string == "4 " && focused?.nodePath == task,
      "typing the digit and space in a new task also leaves the caret in the task")

    // AppKit can notify its delegate about an inactive view's selection as the
    // document is being laid out. It must not replace the active editor caret.
    let inactive = textViews.first!
    textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: inactive))
    try check(focused?.nodePath == task && window.firstResponder === focused,
      "an inactive block's selection notification cannot change the active caret")

    let filler = (0..<28).map { JSONValue.paragraph("上文\($0)") }
    let below = (0..<12).map { JSONValue.paragraph("下文\($0)") }
    let nearBottom = [filler.count, 4, 0]
    load(filler + [tasks] + below)
    caret(nearBottom, 1)
    let visibleBefore = editorScroll.contentView.bounds.origin
    let frameBefore = focused!.convert(focused!.bounds, to: nil)
    try press(" ", keyCode: 49)
    let spaceViewport = editorScroll.contentView.bounds.origin
    try check(abs(spaceViewport.y - visibleBefore.y) <= 1 && abs(focused!.convert(focused!.bounds, to: nil).minY - frameBefore.minY) <= 1,
      "Space does not scroll a long document (\(visibleBefore) → \(spaceViewport))")
    try check(try saveSession(session) && window.firstResponder === focused && selection()?.path == nearBottom,
      "saving a named document leaves keyboard focus and caret inside the task")
    try press(" ", keyCode: 49)
    try check(session.document.node(at: nearBottom).children.first?["text"].string == "4  " && selection()?.path == nearBottom,
      "Space after Save continues typing in the same task")

    // Saving in the background must leave the actual first responder, not just
    // the separately tracked editor selection, at the same position.
    automaticSavingEnabled = true
    automaticSaveDelay = 0.04
    try press("5", keyCode: 23)
    let autosaveDeadline = Date().addingTimeInterval(5)
    while session.dirty && Date() < autosaveDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.025))
    }
    try check(!session.dirty && window.firstResponder === focused && selection()?.path == nearBottom,
      "background save retains the editing responder and caret")
    // Start a separate v3 history group after the automatic save.
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    try press(" ", keyCode: 49)
    try check(focused?.string == "4  5 ", "Space after background saving remains literal")
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()

    let initialTop = editorScroll.contentView.bounds.origin.y
    session.undo.undo()
    layout()
    try check(focused?.nodePath == nearBottom && focused?.string == "4  5"
      && abs(editorScroll.contentView.bounds.origin.y - initialTop) <= 1,
      "undoing a space preserves both task and viewport (text \(focused?.string ?? "nil"), y \(initialTop) → \(editorScroll.contentView.bounds.origin.y))")

    load([.paragraph("甲乙丙"), list("bulletList", ["1", "2"]), list("orderedList", ["3", "4"])])
    caret([0], 2)
    focused!.moveLeftAndModifySelection(nil)
    let backwards = activeDocumentRange()
    try check((backwards?.head ?? 0) < (backwards?.anchor ?? 0), "make a backward local selection")
    try press(" ", keyCode: 49)
    try check(focused?.string == "甲 丙", "Space replaces the selected text without a block jump")
    session.undo.undo()
    try check(focused?.string == "甲乙丙" && activeDocumentRange() == backwards, "undo restores the direction of a local selection")
    for path in [[1, 1, 0], [2, 1, 0]] {
      caret(path, 1)
      let before = focused!.string
      try press(" ", keyCode: 49)
      try check(focused?.nodePath == path && focused?.string == before + " ", "Space in ordinary and numbered lists stays literal")
      focused?.deleteBackward(nil)
      try check(focused?.string == before && focused?.nodePath == path, "Backspace removes the space without leaving the list item")
    }

    load([tasks])
    caret(task, 1)
    let beforeComposition = session.document
    focused!.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(session.document == beforeComposition && focused?.hasMarkedText() == true,
      "marked input remains in the active task until committed")
    focused!.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
    try press(" ", keyCode: 49)
    try check(focused?.string == "4你 " && focused?.nodePath == task && pendingComposition == nil,
      "space after a Chinese input commit stays at the caret")
    try press("\r", keyCode: 36)
    let newTask = [0, 5, 0]
    try check(focused?.nodePath == newTask && focused?.string == ""
      && session.document.node(at: [0, 5])["attrs"]["id"] != session.document.node(at: [0, 4])["attrs"]["id"],
      "Return creates a separate task and moves the caret to the new row")
    focused?.deleteBackward(nil)
    try check(focused?.nodePath == task && focused?.string == "4你 "
      && selection()?.range == NSRange(location: 3, length: 0),
      "Backspace at the new empty task returns to the real end of the previous task")

    let pdfPath = "attachments/测试预览.pdf"
    let pdfURL = try BundleStore.safeURL(pdfPath, in: session.store.url)
    try FileManager.default.createDirectory(at: pdfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    var pageBox = CGRect(x: 0, y: 0, width: 520, height: 320)
    guard let pdfContext = CGContext(pdfURL as CFURL, mediaBox: &pageBox, nil) else {
      throw BundleFailure("Could not make preview test PDF")
    }
    pdfContext.beginPDFPage(nil)
    pdfContext.setFillColor(NSColor.systemGreen.cgColor)
    pdfContext.fill(pageBox)
    pdfContext.endPDFPage()
    pdfContext.closePDF()
    let pdf: JSONValue = .object(["type": .string("kangarooPdf"), "attrs": .object([
      "href": .string(DocumentAssets.encodedPath(pdfPath)), "label": .string("测试预览.pdf"), "width": .number(420),
    ])])
    load([pdf, .paragraph()])
    caret([1], 0)
    guard let card = mediaViews.first else { throw BundleFailure("Missing PDF card") }
    let thumbnailDeadline = Date().addingTimeInterval(5)
    while !card.thumbnailLoaded && Date() < thumbnailDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    layout()
    let thumbnail = card.imageView.image
    let cardFrame = card.frame
    try press(" ", keyCode: 49)
    try check(thumbnail != nil && mediaViews.first === card && card.imageView.image === thumbnail
      && card.frame == cardFrame && selection()?.path == [1] && focused?.string == " " && mediaPreview == nil,
      "Space below a PDF keeps its loaded thumbnail, layout and text focus")

    for _ in 0..<3 { try press(" ", keyCode: 49) }
    try check(focused?.string == "    ", "four successive spaces below the PDF")
    session.undo.undo()
    try check(focused?.string == "" && selection()?.range.location == 0 && mediaViews.first === card
      && card.imageView.image === thumbnail, "one Undo removes the spaces without replacing the PDF")
    session.undo.redo()
    try check(focused?.string == "    " && mediaViews.first === card, "Redo keeps the PDF view and restores the spaces")

    load([pdf])
    guard let lastCard = mediaViews.first, let canvas = editorScroll.documentView as? EditorCanvasView else {
      throw BundleFailure("Missing PDF canvas")
    }
    try check(lastCard.thumbnailLoaded && lastCard.imageView.image === thumbnail
      && lastCard.messageLabel.stringValue.isEmpty, "a rebuilt PDF card uses the cached page before displaying")
    selectMedia(lastCard.path)
    let rect = lastCard.convert(lastCard.bounds, to: canvas)
    let belowPDF = canvas.convert(NSPoint(x: rect.minX + 12, y: rect.maxY + 12), to: nil)
    guard let click = NSEvent.mouseEvent(with: .leftMouseDown, location: belowPDF, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
      throw BundleFailure("Could not make a click below the PDF")
    }
    guard let release = NSEvent.mouseEvent(with: .leftMouseUp, location: belowPDF, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0) else {
      throw BundleFailure("Could not release mouse below PDF")
    }
    NSApp.postEvent(release, atStart: true)
    window.sendEvent(click)
    _ = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
    layout()
    try check(focused?.nodePath == [1] && mediaViews.first === lastCard,
      "click below a terminal PDF creates a caret without rebuilding the card")
    try press(" ", keyCode: 49)
    try check(focused?.string == " " && mediaPreview == nil && mediaViews.first === lastCard,
      "Space goes into the new paragraph instead of opening the selected PDF")

    load([pdf, .paragraph(), .paragraph("后文")])
    caret([1], 0)
    try press("\u{7f}", keyCode: 51)
    try check(selectedMediaPath == [0] && session.document.children == [pdf, .paragraph("后文")],
      "Backspace removes the middle blank paragraph and selects the PDF")
    try press("\u{7f}", keyCode: 51)
    try check(session.document.children == [.paragraph("后文")], "a second Backspace removes the selected PDF")
    session.undo.undo()
    try check(session.document.children == [pdf, .paragraph(), .paragraph("后文")] && focused?.nodePath == [1],
      "one Undo restores both the PDF and the blank paragraph")

    let screenshotTasks = list("taskList", ["asdasdfa", "1", "2", "3", "4", "3"])
    load([screenshotTasks, .paragraph()])
    caret([1], 0)
    try press("\u{7f}", keyCode: 51)
    try check(focused?.nodePath == [0, 5, 0] && selection()?.range == NSRange(location: 1, length: 0)
      && session.document.children == [screenshotTasks, .paragraph()],
      "Backspace on the blank paragraph outside the list reaches the last task's end")
    try press("\u{7f}", keyCode: 51)
    try check(focused?.nodePath == [0, 5, 0] && focused?.string == "", "the following Backspace deletes the last character")
    session.undo.undo()
    try check(session.document.children == [screenshotTasks, .paragraph()] && focused?.nodePath == [1],
      "undo restores both the task content and the separate blank paragraph")
    let unicodeTask = list("taskList", ["中文👨‍👩‍👦e\u{301}"])
    load([unicodeTask, .paragraph()])
    caret([1], 0)
    try press("\u{7f}", keyCode: 51)
    for expected in ["中文👨‍👩‍👦e", "中文👨‍👩‍👦", "中文"] {
      try press("\u{7f}", keyCode: 51)
      try check(focused?.string == expected, "v3 backward deletion at \(expected)")
    }
    session.undo.undo()
    try check(focused?.nodePath == [1] && session.document.children == [unicodeTask, .paragraph()],
      "one Undo restores the original blank-line caret and all rapid deletions")
    for (input, remaining) in [("木\u{180B}", ""), ("🇨🇳️", ""), ("🇨🇳🇺️", "🇨🇳"),
      ("👍🏽", ""), ("a🏽", "a"), ("1️⃣", ""), ("e\u{301}️", "e\u{301}"), ("שָׁ", "שָ")] {
      load([.paragraph("Q" + input)])
      caret([0], 1 + input.utf16.count)
      try press("\u{7f}", keyCode: 51)
      try check(focused?.string == "Q" + remaining, "Backspace preserves the preceding text in \(input)")
    }
    for type in ["bulletList", "orderedList"] {
      load([list(type, ["前项", "末项"]), .paragraph(), .paragraph("下文")])
      caret([1], 0)
      try press("\u{7f}", keyCode: 51)
      try check(focused?.nodePath == [0, 1, 0] && selection()?.range == NSRange(location: 2, length: 0)
        && session.document.children.last == .paragraph("下文"), "Backspace after a \(type) keeps following content")
    }

    print("PASS native editor typing: Space, PDF thumbnail continuity, Backspace after lists, scrolled tasks, save focus, undo, and IME.")
  }
}
