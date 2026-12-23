import AppKit
import KangarooCore

extension NativeApp {
  func documentFindChecks() throws {
    try documentFindModelChecks()
    let old = sessions, oldIndex = activeIndex, originalSize = window.frame, language = NativeLanguage.current
    let oldPercent = documentSplit.workspacePercent, detail = visibleDetailPanel, theme = NativeTheme.current.id
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kangaroo-find-" + UUID().uuidString)
    let bar = documentFind
    defer {
      bar.dismiss()
      pendingComposition = nil
      NativeLanguage.current = language
      documentSplit.workspacePercent = oldPercent
      if detail == nil, let pane = visibleDetailPanel { toggleDetailPanel(pane, persist: false) }
      if NativeTheme.current.id != theme { applyTheme(theme, persist: false) }
      window.setFrame(originalSize, display: true)
      sessions = old
      activeIndex = oldIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: Bool, _ label: String) throws {
      guard value else { throw BundleFailure("Document find editor: " + label) }
    }
    func waitForHits(_ count: Int) throws {
      let deadline = Date().addingTimeInterval(4)
      while bar.hitCount != count && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.015))
      }
      try check(bar.hitCount == count, "expected \(count) hits, got \(bar.hitCount)")
    }
    func key(_ code: UInt16, _ shift: Bool = false) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: code == 53 ? "\u{1b}" : code == 48 ? "\t" : "\r",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw BundleFailure("Missing find keyboard event") }
      window.sendEvent(event)
    }
    let first = try Session.untitled(), second = try Session.untitled()
    let note = JSONValue.object(["type": .string("doc"),
      "content": .array([.paragraph("😀 蓝天 蓝天"), .paragraph("蓝天在窗外")])])
    first.document = note
    second.document = note
    sessions = [first, second]
    activeIndex = 0
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    let fullHeight = editorScroll.frame.height
    restoreSelection(.init(path: [0], range: .init(location: 3, length: 2)))
    findNextInDocument()
    try check(bar.hitCount == 3 && focused?.nodePath == [0] && focused?.selectedRange().location == 6,
      "next match is in the same paragraph")
    findNextInDocument()
    try check(focused?.nodePath == [1] && focused?.selectedRange().location == 0, "next paragraph")
    findNextInDocument()
    try check(focused?.nodePath == [0] && focused?.selectedRange().location == 3, "next wraps")
    findPreviousInDocument()
    try check(focused?.nodePath == [1] && bar.index == 2, "previous wraps")
    showDocumentReplace()
    try check(bar.query.stringValue == "蓝天" && bar.query.currentEditor() != nil && bar.count.stringValue == "3 / 3",
      "selected text populates the focused find field")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-find-edit.png")
    try key(36)
    try check(bar.index == 0 && bar.query.currentEditor() != nil, "Return advances without losing focus")
    try key(36, true)
    try check(bar.index == 2, "Shift Return goes backwards")
    try key(48)
    try check(bar.replacement.currentEditor() != nil, "Tab to replacement")
    try key(48, true)
    try check(bar.query.currentEditor() != nil, "Shift Tab to query")
    try key(48, true)
    try check(window.firstResponder === focused && !bar.ownsField, "Shift Tab leaves the find bar")
    window.makeFirstResponder(bar.replacement)
    try key(48)
    try check(window.firstResponder === focused && !bar.ownsField, "Tab leaves the replacement field")
    window.makeFirstResponder(bar.replacement)
    bar.replacement.stringValue = "白云"
    try key(36)
    try check(first.document.node(at: [1,0])["text"].string == "白云在窗外" && bar.hitCount == 2
      && focused?.nodePath == [0] && window.firstResponder === focused, "replace and reveal next")
    let once = first.document
    bar.replaceAll.performClick(nil)
    try check(DocumentSearch.text(first.document) == "😀 白云 白云白云在窗外"
      && second.document == note && bar.count.stringValue.contains("2"), "replace all is scoped to this note")
    first.undo.undo()
    try check(first.document == once, "one undo for all replacements")
    first.undo.undo()
    try check(first.document == note, "second undo restores single replacement")
    first.undo.redo()
    try check(first.document == once, "redo single replacement")
    try waitForHits(2)
    pendingComposition = InputComposition(session: first, original: once, selection: selection())
    bar.apply(all: true)
    try check(!canFindInDocument && first.document == once, "marked text blocks replacement")
    pendingComposition = nil
    first.document = note
    bar.apply(all: true)
    try check(first.document == note, "stale ranges cannot write")
    render()
    bar.query.stringValue = "窗外"
    bar.refreshQuery()
    activateSession(second)
    bar.apply(all: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.16))
    try check(bar.isHidden && bar.hitCount == 0 && first.document == note && second.document == note,
      "queued find work and stale actions cannot follow the tab")
    window.contentView?.layoutSubtreeIfNeeded()
    try check(abs(editorScroll.frame.height - fullHeight) <= 1, "closing restores full editor height")
    restoreSelection(.init(path: [0], range: .init(location: 3, length: 2)))
    showDocumentReplace()
    bar.replacement.stringValue = "白云"
    restoreSelection(.init(path: [1], range: .init(location: 0, length: 2)))
    bar.apply(all: false)
    try check(second.document == once, "explicit selection wins over the prior match")
    bar.dismiss()
    let repeated = String(repeating: "蓝天 ", count: 2100)
    let many = JSONValue.object(["type": .string("doc"), "content": .array([.paragraph(repeated)])])
    second.document = many
    render()
    restoreSelection(.init(path: [0], range: .init(location: 0, length: 2)))
    showDocumentReplace()
    bar.replacement.stringValue = "白云"
    bar.apply(all: true)
    activateSession(first)
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    try check(first.document == note && second.document == many && bar.isHidden,
      "background replacement cannot commit after switching tabs")
    activateSession(second)
    restoreSelection(.init(path: [0], range: .init(location: 0, length: 2)))
    showDocumentReplace()
    bar.replacement.stringValue = "白云"
    bar.apply(all: true)
    try waitForHits(0)
    try check(DocumentSearch.text(second.document) == String(repeating: "白云 ", count: 2100),
      "background replacement commits exactly once")
    second.undo.undo()
    try check(second.document == many, "background replacement is one undo")
    bar.dismiss()
    applyTheme(NativeTheme.current.isDark ? "light-snow" : "dark-ocean", persist: false)
    let url = root.appendingPathComponent("只读.kangaroo")
    let store = try BundleStore.create(at: url)
    try store.save(note)
    var manifest = store.manifest
    manifest["formatVersion"] = .number(999)
    try manifest.encoded().write(to: url.appendingPathComponent("manifest.json"))
    let readOnly = try Session(BundleStore(url: url))
    sessions.append(readOnly)
    activateSession(readOnly)
    restoreSelection(.init(path: [0], range: .init(location: 3, length: 2)))
    showDocumentReplace()
    bar.replacement.stringValue = "不能写"
    bar.apply(all: true)
    try check(readOnly.store.warning != nil && readOnly.document == note && !bar.replaceAll.isEnabled
      && !bar.replace.isEnabled && bar.hitCount == 3, "find still works in read-only documents")
    try key(48)
    try check(window.firstResponder === focused && !bar.ownsField, "Tab skips disabled replacement")
    window.makeFirstResponder(bar.query)
    bar.replacement.stringValue = ""
    NativeLanguage.current = "en"
    bar.refreshLanguage()
    window.setContentSize(.init(width: 850, height: 550))
    if visibleDetailPanel == nil { toggleDetailPanel(.attachment, persist: false) }
    documentSplit.workspacePercent = 60
    documentSplit.layoutPanes()
    window.contentView?.layoutSubtreeIfNeeded()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-find.png")
    try check(bar.replaceAll.title == "Replace All" && bar.query.frame.width > 110 && bar.replacement.frame.width > 110
      && bar.bounds.contains(bar.replaceAll.frame) && !bar.replace.frame.intersects(bar.replacement.frame),
      "English controls fit narrow windows: \(bar.bounds), find \(bar.query.frame), replacement \(bar.replacement.frame), buttons \(bar.replace.frame) \(bar.replaceAll.frame)")
    try key(53)
    try check(bar.isHidden && window.firstResponder === focused, "Escape closes and restores editor focus")
    print("PASS native document find: navigation, focus, replacement, undo, stale tabs, IME, read-only and layout.")
  }
}
