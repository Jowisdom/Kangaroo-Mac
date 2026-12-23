import AppKit
import KangarooCore

extension NativeApp {
  func markdownFileChecks() throws {
    let fm = FileManager.default
    let suite = "KangarooMarkdownFile." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let root = fm.temporaryDirectory.appendingPathComponent(suite)
    let space = root.appendingPathComponent("资料")
    let folder = root.appendingPathComponent("来稿")
    for url in [space,folder] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    let host = NativeApp()
    host.todoPreferences = defaults
    host.outlinePreferences = defaults
    host.trashPreferences = defaults
    host.tabPreferences = defaults
    host.automaticSavingEnabled = false
    host.buildWindow()
    host.window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
    defer {
      host.workspaceTodos.stop()
      host.stopCalendarReminders()
      host.stopPomodoroTicker()
      host.cancelAutomaticSaveTimer()
      host.window.orderOut(nil)
      defaults.removePersistentDomain(forName: suite)
      try? fm.removeItem(at: root)
    }
    func check(_ result: Bool, _ name: String) throws {
      if !result { throw BundleFailure("Standalone Markdown: " + name) }
    }
    func rejects(_ name: String, _ operation: () throws -> Void) throws {
      do { try operation() } catch { return }
      throw BundleFailure("Standalone Markdown should reject " + name)
    }
    let source = folder.appendingPathComponent("原稿.MD")
    let raw = "\u{feff}# 标题\r\n\r\n* __强调__\r\n* 第二行\r\n\r\n正文 abc\r\n\r\n[参考](guide%20one.txt?q=1#x)\r\n\r\n`[原样](file.txt)`\r\n"
    let linked = folder.appendingPathComponent("guide one.txt")
    try Data("reference".utf8).write(to: linked)
    try Data(raw.utf8).write(to: source)
    try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
    host.setWorkspaceRoot(space)
    host.open(folder)
    guard let session = host.current else { throw BundleFailure("Standalone Markdown did not open") }
    host.open(source)
    try check(host.sessions.count == 1 && session.store.isMarkdownFile && session.store.url.path == source.path
      && !session.dirty && !fm.fileExists(atPath: folder.appendingPathComponent("原稿.kangaroo").path),
      "single-file directory, no conversion or duplicate")
    try check(try host.saveSession(session) && Data(contentsOf: source) == Data(raw.utf8), "unchanged bytes")
    func edit(_ old: String, _ replacement: String) throws {
      guard let view = host.textViews.first(where: { $0.string.contains(old) }) else {
        throw BundleFailure("Standalone Markdown: missing text \(old)")
      }
      host.restoreSelection(EditorSelection(path: view.nodePath, range: (view.string as NSString).range(of: old)))
      view.insertText(replacement, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    try edit("abc", "中文😀")
    try check(session.dirty, "dirty")
    try check(try host.saveSession(session) && !session.dirty, "save in place")
    let expected = raw.replacingOccurrences(of: "abc", with: "中文😀")
    try check(try Data(contentsOf: source) == Data(expected.utf8), "BOM, CRLF, original list and emphasis")
    try check(try (fm.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber)?.intValue == 0o640,
      "file permissions")
    session.undo.undo()
    try check(session.dirty, "undo past manual save")
    session.undo.redo()
    try check(!session.dirty, "redo to baseline")
    try edit("第二行","更新")
    host.automaticSavingEnabled = true
    host.beginAutomaticSave(session)
    let deadline = Date().addingTimeInterval(8)
    while !host.automaticSaveJobs.isEmpty && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    host.automaticSavingEnabled = false
    let afterAuto = expected.replacingOccurrences(of: "第二行", with: "更新")
    try check(try !session.dirty && Data(contentsOf: source) == Data(afterAuto.utf8), "automatic save")
    host.setPinned(session, true)
    let copy = space.appendingPathComponent("副本.markdown")
    try host.saveSessionAs(session, to: copy)
    // String(contentsOf:encoding:) strips the BOM, but the copy must retain it.
    let moved = String(decoding: try Data(contentsOf: copy), as: UTF8.self)
    try check(moved.utf8.starts(with: [0xef, 0xbb, 0xbf]), "Save As preserves BOM")
    try check(moved.contains("../%E6%9D%A5%E7%A8%BF/guide%20one.txt?q=1#x")
      && moved.contains("`[原样](file.txt)`") && !session.dirty && !session.undo.canUndo,
      "Save As rebases real links only: \(moved)")
    try check(defaults.stringArray(forKey: Self.pinnedTabsKey) == [copy.path], "pin follows Save As")
    host.sessions = []
    host.restorePinnedTabs()
    try check(host.current?.store.url.path == copy.path && host.current?.pinned == true, "restore pinned Markdown")
    let restored = host.current!
    try edit("更新", "本地")
    let external = moved.replacingOccurrences(of: "更新", with: "外部")
    try Data(external.utf8).write(to: copy)
    try rejects("same-size external changes") { _ = try host.saveSession(restored) }
    try check(try Data(contentsOf: copy) == Data(external.utf8) && restored.dirty
      && restored.saveConflict && !host.conflictSaveAs.isHidden, "preserve both revisions and offer Save As")
    restored.automaticSaveError = nil
    host.automaticSavingEnabled = true
    host.beginAutomaticSave(restored)
    let conflictDeadline = Date().addingTimeInterval(8)
    while !host.automaticSaveJobs.isEmpty && Date() < conflictDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    host.automaticSavingEnabled = false
    try check(restored.dirty && restored.saveConflict && !host.conflictSaveAs.isHidden
      && host.automaticSaveTimers.isEmpty, "automatic conflict exposes Save As without a retry loop")
    try rejects("Save As over other tab") {
      host.open(source)
      try host.saveSessionAs(host.current!, to: copy)
    }
    let local = space.appendingPathComponent("保留本地.markdown")
    try host.saveSessionAs(restored, to: local)
    try check(try !restored.dirty && !restored.saveConflict && Data(contentsOf: copy) == Data(external.utf8)
      && Data(contentsOf: local) == Data(moved.replacingOccurrences(of: "更新", with: "本地").utf8),
      "conflict copy preserves both files and the original formatting")
    guard let current = host.current else { throw BundleFailure("Standalone Markdown: missing reopened source") }
    let other = try BundleStore.create(at: space.appendingPathComponent("原稿.kangaroo"))
    try edit("更新","导入草稿")
    try check(host.tabMenu(for: current).items.contains(where: { $0.identifier?.rawValue == "importMarkdown" }),
      "import context action")
    try host.importMarkdownTab(current)
    let imported = host.current!
    try check(try imported !== current && !imported.store.isMarkdownFile && imported.store.url != other.url
      && Markdown.render(imported.document).contains("导入草稿")
      && Data(contentsOf: imported.store.url.appendingPathComponent("attachments/guide one.txt")) == Data("reference".utf8)
      && Data(contentsOf: source) == Data(afterAuto.utf8) && current.dirty,
      "workspace copy of dirty tab with attachment, no overwrite")
    let file = folder.appendingPathComponent("附件.mkD")
    try Data("文字".utf8).write(to: file)
    host.open(file)
    let attachments = host.current!
    let bytes = Data([0, 255, 34, 67])
    try host.insertAssets([("测试.txt",bytes)], at: DocumentModel.contentSize(attachments.document))
    try check(try host.saveSession(attachments), "save inserted attachment")
    let saved = folder.appendingPathComponent("attachments/测试.txt")
    try check(try Data(contentsOf: saved) == bytes && !attachments.dirty && attachments.stagedTree.files.isEmpty,
      "committed standalone attachment")
    let reopened = try BundleStore.openMarkdown(file)
    try check(try Markdown.render(reopened.originalDocument).contains("attachments/"), "reopen attachment link")
    print("PASS native Markdown files: open, lossless edits, autosave, Save As, link rebasing, pins, conflicts and workspace import.")
  }
}
