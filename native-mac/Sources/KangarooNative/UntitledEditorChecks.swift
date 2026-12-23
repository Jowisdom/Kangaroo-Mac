import AppKit
import KangarooCore

extension NativeApp {
  func untitledEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousProvider = saveDestinationProvider
    let previousPreferences = tabPreferences
    let suite = "kangaroo.untitled.checks." + UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-untitled-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    tabPreferences = UserDefaults(suiteName: suite)!
    sessions = []
    activeIndex = 0
    render()
    defer {
      sessions.forEach {
        $0.undo.removeAllActions()
        $0.removeUntitledBackingStore()
      }
      sessions = previous
      activeIndex = previousIndex
      saveDestinationProvider = previousProvider
      tabPreferences.removePersistentDomain(forName: suite)
      tabPreferences = previousPreferences
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Untitled: " + label) }
    }
    func findAddButton(_ view: NSView) -> NSButton? {
      if view.identifier?.rawValue == "new-tab" { return view as? NSButton }
      return view.subviews.lazy.compactMap(findAddButton).first
    }
    let launching = NativeApp()
    let launchURL = root.appendingPathComponent("启动文档.kangaroo")
    _ = launching.application(NSApp, openFile: launchURL.path)
    try check(
      launching.window == nil && launching.sessions.isEmpty
        && launching.pendingOpenURLs == [launchURL],
      "cold-launch file event waits for window creation")
    var panelRequests = 0
    saveDestinationProvider = { _, _ in
      panelRequests += 1
      return nil
    }
    guard let addButton = findAddButton(window.contentView!) else {
      throw BundleFailure("Missing new tab button")
    }
    addButton.performClick(nil)
    let blank = current!
    window.contentView?.layoutSubtreeIfNeeded()
    let buttonCenter = addButton.convert(addButton.bounds, to: nil).midY
    let stripCenter = tabScroll.convert(tabScroll.bounds, to: nil).midY
    try check(
      abs(buttonCenter - stripCenter) < 1,
      "new-tab control is centered on tab strip (\(buttonCenter), \(stripCenter))")
    let blankRoot = blank.untitledDirectory!
    try check(
      blank.isUntitled && !blank.dirty && blank.document == .emptyDocument,
      "blank tab matches original empty content")
    try check(blank.title == "未命名" && panelRequests == 0, "new tab requires no destination")
    try check(
      focused?.nodePath == [0] && window.firstResponder === focused, "new tab focuses editor")
    try check(status.stringValue.contains("未保存文档"), "blank tab is not presented as saved")
    try check(tabs.arrangedSubviews.first?.toolTip == "未命名\n未保存文档", "temporary path is hidden")
    try check(
      !tabMenu(for: blank).items.contains { $0.identifier?.rawValue == "reveal" },
      "no Finder reveal for scratch bundle")
    try check(
      try closeSessions(
        [blank],
        decision: { _ in
          panelRequests += 1
          return .cancel
        }), "clean blank closes without prompt")
    try check(
      panelRequests == 0 && !FileManager.default.fileExists(atPath: blankRoot.path),
      "blank close cleans scratch data")

    let first = try newUntitledDocument()
    let firstRoot = first.untitledDirectory!
    focused!.insertText("中文 😀 草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
    let typed = first.document
    try check(first.dirty && first.undo.canUndo, "typing marks draft dirty")
    first.undo.undo()
    try check(!first.dirty, "undo to empty draft clears dirty flag")
    first.undo.redo()
    let asset = "attachments/草稿.bin"
    let bytes = Data([0, 1, 255, 10])
    var document = first.document
    document["futureDraft"] = .object(["keep": .bool(true)])
    document["content"] = .array(
      document.children + [
        .object([
          "type": .string("kangarooAttachment"),
          "attrs": .object([
            "href": .string(DocumentAssets.encodedPath(asset)), "label": .string("草稿附件"),
            "id": .string("untitled-asset"),
          ]),
        ])
      ])
    change(document, session: first, rerender: true, assets: [asset: bytes])
    document["content"] = .array(document.children + [.paragraph()])
    try check(first.document == document, "a terminal attachment adds one editable paragraph")
    let caret = EditorSelection(path: [0], range: NSRange(location: 3, length: 2))
    restoreSelection(caret)
    setPinned(first, true)
    try check(
      tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [],
      "scratch path is not persisted as pinned file")
    try check(
      makeSavePanel(for: first, copy: false).nameFieldStringValue == "未命名文档.kangaroo",
      "default first save filename")
    let prompt = closePrompt(first, action: "关闭标签页")
    try check(prompt.buttons.map(\.title) == ["保存", "不保存", "取消"] &&
      prompt.buttons.map(\.keyEquivalent) == ["\r", "", "\u{1b}"] && prompt.buttons[1].hasDestructiveAction,
      "Return saves, Escape cancels, discard requires an explicit choice")
    try check(try !closeSessions([first], decision: { _ in .save }) && current === first,
      "canceling the first save keeps the tab open")
    try check(try !saveSession(first), "cancel first save")
    try check(
      first.isUntitled && first.document == document && first.stagedAssets[asset] == bytes
        && first.undo.canUndo, "cancel retains document, attachments and undo")
    try check(
      focused?.selectedRange() == caret.range && current === first,
      "cancel restores current selection")
    try mediaScreenshot(
      window.contentView!, path: "/private/tmp/kangaroo-native-untitled-draft.png")

    let second = try newUntitledDocument()
    try check(first.title == "未命名" && second.title == "未命名 2"
      && makeSavePanel(for: second, copy: false).nameFieldStringValue == "未命名文档 2.kangaroo",
      "concurrent drafts have distinct tab and file names")
    focused!.insertText("另一份草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
    let secondCaret = EditorSelection(path: [0], range: NSRange(location: 1, length: 2))
    restoreSelection(secondCaret)
    let target =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_UNTITLED_FIXTURE"].map {
        URL(fileURLWithPath: $0)
      }
      ?? root.appendingPathComponent("首次保存.kangaroo")
    saveDestinationProvider = { session, copy in
      try check(!copy, "close uses first save")
      return session === first ? NativeSaveDestination(url: target) : nil
    }
    try check(
      try !closeSessions([first, second], decision: { _ in .save }),
      "cancel second save in batch close")
    try check(
      sessions.count == 2 && current === second && second.isUntitled && second.dirty,
      "batch cancel retains every tab and active draft")
    try check(
      focused?.selectedRange() == secondCaret.range,
      "inactive first save does not move active caret")
    try check(
      !first.isUntitled && !first.dirty && first.store.url.path == target.standardizedFileURL.path,
      "inactive first save adopts complete bundle")
    try check(
      !FileManager.default.fileExists(atPath: firstRoot.path),
      "first save releases temporary bundle")
    try check(
      tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [target.path],
      "pinned path published only after first save")
    try check(
      try Data(contentsOf: target.appendingPathComponent(asset)) == bytes,
      "first save publishes staged attachment")
    try check(
      try BundleStore(url: target).originalDocument == first.document
        && first.document["futureDraft"] == document["futureDraft"],
      "rich document and metadata survive first save")
    activateSession(first)
    try check(
      focused?.nodePath == [1] && focused?.selectedRange() == caret.range,
      "inactive first-save caret follows inserted title")
    first.undo.undo()
    try check(
      first.document == document && first.dirty && !first.isUntitled,
      "undo title preserves saved destination")
    first.undo.redo()
    try check(!first.dirty, "redo returns to first-save baseline")
    let savedID = first.store.manifest["documentId"]
    saveDestinationProvider = { _, _ in throw BundleFailure("Unexpected repeated save panel") }
    try check(try saveSession(first), "subsequent save bypasses destination panel")
    try check(first.store.manifest["documentId"] == savedID, "subsequent save retains identity")

    activateSession(second)
    let secondBefore = second.document
    let existing = try BundleStore.create(at: root.appendingPathComponent("已存在.kangaroo"))
    saveDestinationProvider = { _, _ in NativeSaveDestination(url: existing.url) }
    var rejected = false
    do { _ = try closeSessions([second], decision: { _ in .save }) } catch { rejected = true }
    try check(
      rejected && current === second && second.isUntitled && second.document == secondBefore,
      "failed first save keeps draft open")
    try check(
      try BundleStore(url: existing.url).originalDocument == .emptyDocument,
      "unconfirmed destination is not overwritten")
    saveDestinationProvider = { _, _ in NativeSaveDestination(url: first.store.url) }
    rejected = false
    do { _ = try saveSession(second) } catch { rejected = true }
    try check(rejected && second.isUntitled, "first save rejects another open document")
    saveDestinationProvider = { _, _ in
      NativeSaveDestination(url: second.untitledDirectory!.appendingPathComponent("临时目录.kangaroo"))
    }
    rejected = false
    do { _ = try saveSession(second) } catch { rejected = true }
    try check(
      rejected && second.isUntitled && second.document == secondBefore,
      "first save cannot publish into temporary storage that will be removed")

    let secondTarget = root.appendingPathComponent("中文输入.kangaroo")
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    focused!.setMarkedText(
      "输入法", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    saveDestinationProvider = { session, copy in
      try check(
        session === second && !copy && self.pendingComposition == nil,
        "save commits input method before showing panel")
      return NativeSaveDestination(url: secondTarget)
    }
    saveDocument()
    try check(
      !second.isUntitled && !second.dirty
        && second.document.children[1].children[0]["text"].string.hasPrefix("输入法"),
      "Command-S first save includes marked text")

    let third = try newUntitledDocument()
    var heading = JSONValue.paragraph("标题 / 中文...")
    heading["type"] = .string("heading")
    heading["attrs"] = .object(["level": .number(2)])
    change(
      .object(["type": .string("doc"), "content": .array([heading, .paragraph("")])]),
      session: third, rerender: true)
    try check(
      third.suggestedSaveTitle == "标题 _ 中文", "heading suggestion uses original sanitization")
    try check(
      makeSavePanel(for: third, copy: true).nameFieldStringValue == "标题 _ 中文.kangaroo",
      "Save As on untitled has no copy suffix")
    let original = third.document
    let thirdRoot = third.untitledDirectory!
    setPinned(third, true)
    try check(
      sessions.last === third && current === third,
      "pinning an untitled tab does not move it ahead of saved files")
    saveDestinationProvider = { session, copy in
      try check(session === third && copy, "Save As routes correct draft")
      return NativeSaveDestination(url: root.appendingPathComponent("标题.kangaroo"))
    }
    saveDocumentAs()
    try check(
      sessions[0] === first && sessions[1] === third && current === third,
      "first save moves pinned draft into saved pinned group without changing active tab")
    try check(
      !third.isUntitled && !third.dirty && !FileManager.default.fileExists(atPath: thirdRoot.path),
      "Save As publishes draft and cleans backing store")
    try check(
      try BundleStore(url: third.store.url).originalDocument == original,
      "a custom filename leaves the original heading, punctuation and level intact")
    let discarded = try newUntitledDocument()
    let discardedRoot = discarded.untitledDirectory!
    setPinned(discarded, true)
    try check(sessions.last === discarded, "later pinned draft stays in unpinned-order group")
    focused!.insertText("不保存", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(try closeSessions([discarded], decision: { _ in .discard }), "discard draft")
    try check(
      !FileManager.default.fileExists(atPath: discardedRoot.path) && !discarded.undo.canUndo,
      "discard releases temporary files and undo")
    activateSession(first)
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-untitled.png")
    try check(
      typed.children.first?.children.first?["text"].string == "中文 😀 草稿", "typed source fixture")

    let longDraft = try newUntitledDocument()
    let longHeading = String(repeating: "中文👩🏽‍💻", count: 80)
    var ending = JSONValue.text("保留富文本结尾")
    ending["marks"] = .array([.object(["type": .string("bold")])])
    let longDocument: JSONValue = .object(["type": .string("doc"), "content": .array([
      .object(["type": .string("heading"), "attrs": .object(["level": .number(1)]),
        "content": .array([.text(longHeading), ending])]),
      .paragraph("正文")
    ])])
    change(longDocument, session: longDraft, rerender: true)
    let suggested = makeSavePanel(for: longDraft, copy: false).nameFieldStringValue
    try check(suggested.utf8.count <= 255 && suggested.hasSuffix(".kangaroo")
      && longHeading.hasPrefix(String(suggested.dropLast(".kangaroo".count))), "long emoji heading fits destination")
    let longTarget = root.appendingPathComponent(suggested)
    saveDestinationProvider = { _, _ in NativeSaveDestination(url: longTarget) }
    try check(try saveSession(longDraft), "accept the shortened default filename")
    let reopened = try BundleStore(url: longTarget)
    try check(!longDraft.isUntitled && !longDraft.dirty && longDraft.document == longDocument
      && reopened.warning == nil && reopened.originalDocument == longDocument,
      "first save and reopen keep the entire rich heading when only the filename is shortened")
    print(
      "PASS native untitled tabs: new-tab button, blank/dirty/undo, first save, title/caret, attachments, IME, batch cancellation, failed destination, pinned paths, scratch cleanup and reopen."
    )
  }
}
