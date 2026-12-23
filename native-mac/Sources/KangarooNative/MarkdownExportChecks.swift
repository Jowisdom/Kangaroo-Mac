import AppKit
import KangarooCore

extension NativeApp {
  func markdownExportChecks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("kangaroo-markdown-export-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let previous = sessions, index = activeIndex, provider = exportDestinationProvider
    let drafts = draftRecoveryRoot, auto = automaticSavingEnabled
    defer {
      documentFind.dismiss()
      exportDestinationProvider = provider
      sessions.forEach { $0.releaseEditorResources() }
      sessions = previous
      activeIndex = index
      draftRecoveryRoot = drafts
      automaticSavingEnabled = auto
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
      guard try value() else { throw BundleFailure("Markdown export: " + reason) }
    }
    automaticSavingEnabled = false
    draftRecoveryRoot = root.appendingPathComponent("Drafts")
    sessions = []
    activeIndex = 0
    let draft = try newUntitledDocument()
    let bytes = Data([9, 8, 7, 6])
    let attachment = "attachments/中文 附件.bin"
    var document = draft.document
    document["content"] = .array([
      .object(["type": .string("heading"), "attrs": .object(["level": .number(2)]),
        "content": .array([.text("旅行记录")])]),
      .paragraph("未保存的正文"),
      .object(["type": .string("kangarooAttachment"), "attrs": .object([
        "href": .string(DocumentAssets.encodedPath(attachment)), "label": .string("中文附件")])]), .paragraph()
    ])
    change(document, session: draft, rerender: true, assets: [attachment: bytes])
    let caret = EditorSelection(path: [1], range: NSRange(location: 1, length: 2))
    restoreSelection(caret)
    let original = try BundleDestination.inspect(draft.store.url)
    let menu = NSApp.mainMenu?.items.compactMap { $0.submenu?.items.first(where: {
      $0.action == #selector(exportMarkdown)
    }) }.first
    try check(menu.map { validateMenuItem($0) } == true, "File menu action is enabled")
    let target = root.appendingPathComponent("旅行记录 Markdown/旅行记录.md")
    exportDestinationProvider = { _, _ in nil }
    exportMarkdown()
    try check(!fm.fileExists(atPath: target.path) && selection()?.range == caret.range, "cancel leaves selection unchanged")
    showDocumentReplace()
    let query = documentFind.query, replacement = documentFind.replacement
    replacement.stringValue = "替换内容"
    let fieldRange = NSRange(location: 1, length: 1)
    try check(query.currentEditor() != nil && query.stringValue.utf16.count >= 2, "query focused")
    query.currentEditor()?.selectedRange = fieldRange
    exportDestinationProvider = { [weak self] _, _ in
      self?.window.makeFirstResponder(replacement)
      return nil
    }
    exportMarkdown()
    try check(query.currentEditor()?.selectedRange == fieldRange && !fm.fileExists(atPath: target.path),
      "cancel restores the search field and its selection after field editor reuse")
    window.makeFirstResponder(replacement)
    replacement.currentEditor()?.selectedRange = fieldRange
    exportDestinationProvider = { session, format in
      try check(session === draft && format == .markdown, "correct tab and format")
      if replacement.currentEditor() != nil { replacement.window?.makeFirstResponder(query) }
      return root
    }
    exportMarkdown()
    try check(replacement.currentEditor()?.selectedRange == fieldRange,
      "successful export restores the replacement field and its selection")
    documentFind.dismiss()
    let text = try String(contentsOf: target, encoding: .utf8)
    try check(text.contains("## 旅行记录") && text.contains("未保存的正文")
      && text.contains(DocumentAssets.encodedPath(attachment)), "editable snapshot and local reference")
    try check(try Data(contentsOf: target.deletingLastPathComponent().appendingPathComponent(attachment)) == bytes,
      "staged bytes exported")
    try check(try draft.isUntitled && draft.dirty && draft.undo.canUndo && draft.document == document
      && draft.stagedAssets[attachment] == bytes && selection()?.range == caret.range
      && BundleDestination.inspect(draft.store.url) == original, "source, undo, caret and title were not changed")
    do {
      try writeExport(NativeExportSnapshot(draft), format: .markdown, to: draft.untitledDirectory!)
      throw BundleFailure("Markdown export entered private storage")
    } catch let error as BundleFailure {
      try check(error.message.contains("草稿") || error.message.contains("draft"), "private draft boundary")
    }
    let other = try newUntitledDocument()
    guard let action = tabMenu(for: draft).items.first(where: { $0.identifier?.rawValue == "exportMarkdown" })
    else { throw BundleFailure("No Markdown export action in the tab menu") }
    tabMenuAction(action)
    let second = root.appendingPathComponent("旅行记录 Markdown 2/旅行记录.md")
    try check(try current === other && String(contentsOf: second, encoding: .utf8) == text,
      "background tab export and numbered collision")
    activateSession(draft)
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
    focused?.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    exportMarkdown()
    let third = root.appendingPathComponent("旅行记录 Markdown 3/旅行记录.md")
    try check(try pendingComposition == nil && String(contentsOf: third, encoding: .utf8).contains("拼音未保存的正文"),
      "commit IME before taking the export snapshot")
    print("PASS native Markdown export: File and tab menus, cancellation, numbered folders, staged attachments, source isolation and IME.")
  }
}
