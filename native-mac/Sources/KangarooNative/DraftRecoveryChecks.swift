import AppKit
import KangarooCore

extension NativeApp {
  // Run only through scripts/draft-recovery-check.js with a disposable fixture.
  func draftRecoveryChecks(seed: Bool) throws {
    guard let parent = current?.store.url.deletingLastPathComponent(),
      parent.lastPathComponent.hasPrefix("kangaroo-recovery-") else {
      throw BundleFailure("Missing isolated draft test directory")
    }
    let root = parent.appendingPathComponent("Drafts", isDirectory: true)
    draftRecoveryRoot = root
    let suite = "kangaroo.recovery." + UUID().uuidString
    tabPreferences = UserDefaults(suiteName: suite)!
    defer { tabPreferences.removePersistentDomain(forName: suite) }
    let fm = FileManager.default
    let bytes = Data([1, 2, 0, 253])
    let path = "attachments/草稿.bin"
    let sidebar = "attachments/只有附件.txt"
    let renamed = "attachments/已改名.txt"
    func check(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
      guard try value() else { throw BundleFailure("Draft recovery: " + reason) }
    }
    func waitFor(_ reason: String, _ condition: () -> Bool) throws {
      let deadline = Date().addingTimeInterval(8)
      while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
      try check(condition(), reason)
    }
    if seed {
      try seedSavedDocumentRecovery(parent)
      let first = try newUntitledDocument()
      guard let recovery = first.draftRecovery else { throw BundleFailure("No draft recovery") }
      focused?.insertText("中文 😀", replacementRange: .init(location: NSNotFound, length: 0))
      var next = first.document
      next["future"] = .bool(true)
      next["content"] = .array(next.children + [.object([
        "type": .string("kangarooAttachment"),
        "attrs": .object(["href": .string(DocumentAssets.encodedPath(path)), "label": .string("草稿.bin")])
      ])])
      change(next, session: first, rerender: true, assets: [path: bytes])
      let index = recovery.directory.appendingPathComponent("draft.json")
      try waitFor("first checkpoint") { fm.fileExists(atPath: index.path) && !recovery.writing }
      try check(first.dirty && first.store.originalDocument == .emptyDocument, "checkpoint keeps dirty baseline")
      let before = try Data(contentsOf: index)
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      focused?.insertText("最新 ", replacementRange: .init(location: NSNotFound, length: 0))
      focused?.setMarkedText("不应恢复", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      try waitFor("checkpoint during IME") { (try? Data(contentsOf: index)) != before && !recovery.writing }
      try check(cancelComposition(), "IME candidate held outside checkpoint")
      // A background reminder window hides without closing its sessions. Use
      // a temporary invisible status item and leave the user's preference alone.
      let statusItem = NSStatusBar.system.statusItem(withLength: 0)
      statusItem.isVisible = false
      calendarStatusItem = statusItem
      let mayClose = windowShouldClose(window)
      calendarStatusItem = nil
      NSStatusBar.system.removeStatusItem(statusItem)
      try check(!mayClose && !window.isVisible && first.dirty && current === first
        && fm.fileExists(atPath: index.path), "background hiding keeps the draft and its checkpoint")
      showFromStatusItem()
      try check(window.isVisible && current === first, "background reopening keeps the same document")
      let second = try newUntitledDocument()
      try publishUnreferencedAttachments([sidebar], tree: AssetTree(files: [sidebar: bytes]), session: second)
      let blank = try newUntitledDocument()
      let abandoned = try newUntitledDocument()
      focused?.insertText("主动放弃", replacementRange: .init(location: NSNotFound, length: 0))
      abandoned.draftRecovery?.flush(abandoned, in: self)
      try check(try closeSessions([abandoned], decision: { _ in .discard }), "discard while writing")
      try waitFor("tab switch drains checkpoint") { !recovery.writing }
      let active = DraftRecovery.recover(in: root)
      try check(active.sessions.isEmpty && active.failures == 0 && blank.isUntitled, "no duplicate live recovery")
      let third = try newUntitledDocument()
      try publishUnreferencedAttachments([sidebar], tree: AssetTree(files: [sidebar: bytes]), session: third)
      var linked = third.document
      linked["content"] = .array([.paragraph("改名前"), .object([
        "type": .string("kangarooAttachment"),
        "attrs": .object(["href": .string(DocumentAssets.encodedPath(sidebar)), "label": .string("只有附件.txt")])
      ])])
      change(linked, session: third, rerender: true)
      guard let newer = third.draftRecovery else { throw BundleFailure("Missing rename checkpoint") }
      newer.flush(third, in: self)
      try waitFor("rename baseline") { !newer.writing && newer.error == nil }
      try renameAttachment(sidebar, to: "已改名.txt", session: third)
      // Reproduce interruption before the next timer after a synchronous rename.
      try check(third.dirty && third.document == third.store.originalDocument, "scratch commit still prompts")
      try Data().write(to: parent.appendingPathComponent("ready"))
      // The parent kills only this isolated helper, skipping all normal cleanup.
      return
    }
    restoreInterruptedDrafts()
    try verifySavedDocumentRecovery(parent)
    let drafts = sessions.filter(\.isUntitled)
    guard drafts.count == 3, let first = drafts.first(where: { $0.document["future"].bool }),
      let second = drafts.first(where: { $0.document == .emptyDocument }),
      let third = drafts.first(where: { $0 !== first && $0 !== second }) else { throw BundleFailure("Unexpected recovered drafts") }
    try check(try Set(drafts.map(\.title)).count == 3 && third.dirty
      && Data(contentsOf: third.store.url.appendingPathComponent(renamed)) == bytes
      && DocumentAssets.references(in: third.document.children).contains(renamed), "newer renamed attachment wins")
    try check(try closeSessions([third], decision: { _ in .discard }), "close rename fixture")
    try check(first.dirty && second.dirty && second.document == .emptyDocument, "restored close prompts")
    try check(DocumentModel.plainText(first.document.children).contains("最新 中文 😀")
      && !DocumentModel.plainText(first.document.children).contains("不应恢复"), "latest committed input")
    try check(try first.stagedAssets[path] == bytes && Data(contentsOf: second.store.url.appendingPathComponent(sidebar)) == bytes,
      "staged bytes and attachment-only draft")
    activateSession(first)
    try check(status.stringValue.contains("已恢复") && !status.superview!.isHidden, "recovery notice")
    try check(try !closeSessions([first], decision: { _ in .cancel }), "cancelled close")
    try check(fm.fileExists(atPath: first.untitledDirectory!.path), "cancel preserves recovery checkpoint")
    let target = parent.appendingPathComponent("恢复.kangaroo")
    // A second app or a damaged draft can own a folder outside the open
    // session list. It must not receive user files, even through a Finder alias.
    let separate = try DraftRecovery.create(in: root)
    let alias = parent.appendingPathComponent("临时位置")
    try fm.createSymbolicLink(at: alias, withDestinationURL: separate.directory)
    let invalid = alias.appendingPathComponent("副本.kangaroo")
    let exported = separate.directory.appendingPathComponent("导出.html")
    var blockedSave = false, blockedExport = false
    do { try saveSessionAs(first, to: invalid) } catch { blockedSave = true }
    do { try writeExport(NativeExportSnapshot(first), format: .html, to: exported) } catch { blockedExport = true }
    try check(blockedSave && blockedExport && first.isUntitled
      && !fm.fileExists(atPath: invalid.path) && !fm.fileExists(atPath: exported.path), "private draft path isolation")
    try fm.removeItem(at: alias)
    separate.discard()
    try saveSessionAs(first, to: target)
    try check(try BundleStore(url: target).originalDocument["future"].bool
      && Data(contentsOf: target.appendingPathComponent(path)) == bytes, "first save publishes recovered data")
    try check(!fm.fileExists(atPath: target.appendingPathComponent("draft.json").path), "private checkpoint excluded")
    try check(try closeSessions([second], decision: { _ in .discard }), "explicit discard")
    try check(try fm.contentsOfDirectory(atPath: root.path).isEmpty, "save, discard and blank cleanup")
    // Simulate an exit between marking a draft as discarded and removing its
    // private files. A still-live writer owns the lock until it finishes.
    var retiring: DraftRecovery? = try DraftRecovery.create(in: root)
    let old = retiring!.directory
    let retired = root.appendingPathComponent(".closed-" + old.lastPathComponent)
    try Data([1]).write(to: old.appendingPathComponent("draft.json"))
    try fm.moveItem(at: old, to: retired)
    _ = DraftRecovery.recover(in: root)
    try check(fm.fileExists(atPath: retired.path), "do not clean a live writer")
    retiring = nil
    let unknown = root.appendingPathComponent(".closed-" + UUID().uuidString)
    try fm.createDirectory(at: unknown, withIntermediateDirectories: false)
    _ = DraftRecovery.recover(in: root)
    try check(!fm.fileExists(atPath: retired.path) && fm.fileExists(atPath: unknown.path),
      "finish interrupted cleanup only for marked drafts")
    // A damaged record cannot make the app discard the source or an independent draft.
    let corrupt = try newUntitledDocument()
    let corruptURL = corrupt.untitledDirectory!
    let broken = corruptURL.appendingPathComponent("draft.json")
    try Data([0xff, 0x01]).write(to: broken)
    corrupt.draftRecovery = nil
    corrupt.untitledDirectory = nil
    let result = DraftRecovery.recover(in: root)
    try check(try result.failures == 1 && result.sessions.isEmpty && Data(contentsOf: broken) == Data([0xff, 0x01]),
      "corrupt checkpoint retained")
    print("PASS native crash recovery, live locks, IME, background hiding, three drafts, renamed, staged and sidebar attachments, close cancellation, first save, private path isolation, cleanup and corrupt data retention.")
  }

  private func seedSavedDocumentRecovery(_ parent: URL) throws {
    let fm = FileManager.default
    guard let known = current else { throw BundleFailure("Missing clean fixture") }
    automaticSavingEnabled = false
    func edit(_ session: Session, _ text: String) {
      var next = session.document
      next["content"] = .array([.paragraph(text)])
      change(next, session: session, rerender: session === current)
    }
    func checkpoint(_ session: Session) throws -> URL {
      let deadline = Date().addingTimeInterval(6)
      while Date() < deadline {
        if let recovery = session.draftRecovery, !recovery.writing,
          fm.fileExists(atPath: recovery.directory.appendingPathComponent("draft.json").path) {
          guard recovery.error == nil, recovery.origin != nil else { break }
          return recovery.directory
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      throw BundleFailure("Missing saved-note checkpoint: " + session.title)
    }
    edit(known, "撤销到干净")
    let undo = try checkpoint(known)
    // Multi-block composition can temporarily make the editing surface look
    // clean while the last committed input is still dirty.
    let pending = known.document
    pendingComposition = InputComposition(session: known, original: pending, selection: nil)
    known.document = known.store.originalDocument
    scheduleDraftCheckpoint(known)
    flushDraftCheckpoint(known)
    _ = try checkpoint(known)
    known.document = pending
    pendingComposition = nil
    let state = try JSONDecoder().decode(DraftRecovery.Checkpoint.self,
      from: Data(contentsOf: undo.appendingPathComponent("draft.json")))
    guard state.document == pending else { throw BundleFailure("IME removed the committed draft") }
    known.undo.undo()
    guard !known.dirty && !fm.fileExists(atPath: undo.path) else { throw BundleFailure("Undo retained a backup") }
    edit(known, "手动保存后清理")
    flushDraftCheckpoint(known)
    let manual = try checkpoint(known)
    guard try saveSession(known), !fm.fileExists(atPath: manual.path) else { throw BundleFailure("Stale manual save") }
    edit(known, "同一份数据")
    flushDraftCheckpoint(known)
    _ = try checkpoint(known)
    // Simulate a kill after publication but before retiring the checkpoint.
    try known.store.save(known.document)

    let emptyURL = parent.appendingPathComponent("草稿.md")
    try Data("磁盘上的段落\n".utf8).write(to: emptyURL)
    let emptied = Session(try BundleStore.openMarkdown(emptyURL))
    sessions.append(emptied)
    change(.emptyDocument, session: emptied, rerender: false)
    _ = try checkpoint(emptied)

    let path = "attachments/新文件.bin"
    let source = parent.appendingPathComponent("已发布.kangaroo")
    let saved = Session(try BundleStore.create(at: source))
    sessions.append(saved)
    activateSession(saved)
    edit(saved, "自动保存并清理")
    flushDraftCheckpoint(saved)
    let automatic = try checkpoint(saved)
    automaticSavingEnabled = true
    beginAutomaticSave(saved)
    let deadline = Date().addingTimeInterval(6)
    while !automaticSaveJobs.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    guard !saved.dirty && !fm.fileExists(atPath: automatic.path) else { throw BundleFailure("Stale automatic save") }
    try fm.moveItem(at: source, to: parent.appendingPathComponent("原始位置备份.kangaroo"))
    func attachment(_ name: String) -> JSONValue {
      .object(["type": .string("kangarooAttachment"),
        "attrs": .object(["href": .string(DocumentAssets.encodedPath(name)), "label": .string("文件")])])
    }
    var body = saved.document
    body["content"] = .array([.paragraph("保存失败仍可找回"), attachment("attachments/旧文件.bin"),
      attachment(path), .paragraph()])
    change(body, session: saved, rerender: true, assets: [path: Data([9, 8, 7]), "attachments/undo.bin": Data([8])])
    beginAutomaticSave(saved)
    let folder = try checkpoint(saved)
    guard saved.saveConflict && saved.dirty && automaticSaveJobs.isEmpty
      && !fm.fileExists(atPath: source.path) else { throw BundleFailure("Lost source was not protected") }
    let names = try fm.contentsOfDirectory(atPath: folder.path)
    guard names.filter({ $0.hasSuffix(".blob") }).count == 1,
      !names.contains("未命名.kangaroo") else { throw BundleFailure("Unexpected recovery payload") }
    let other = try BundleStore.create(at: source)
    try other.save(.object(["type": .string("doc"), "content": .array([.paragraph("外部新文档")])]))
    try Data([1]).write(to: source.appendingPathComponent("attachments/旧文件.bin"))
    automaticSavingEnabled = false
  }

  private func verifySavedDocumentRecovery(_ parent: URL) throws {
    let fm = FileManager.default
    let restored = sessions.filter { $0.isUntitled && $0.draftRecovery?.origin != nil }
    guard restored.count == 2,
      let saved = restored.first(where: { $0.draftRecovery?.origin?.name == "已发布.kangaroo" }),
      let emptied = restored.first(where: { $0.draftRecovery?.origin?.markdown == true }),
      saved.dirty && emptied.dirty && emptied.document == .emptyDocument,
      let emptyRoot = emptied.untitledDirectory, let savedRoot = saved.untitledDirectory
    else { throw BundleFailure("Expected two independent recovered edits and no duplicate published snapshot") }
    let source = parent.appendingPathComponent("已发布.kangaroo")
    let before = try BundleDestination.inspect(source)
    let markdown = parent.appendingPathComponent("草稿.md")
    for (draft, existing) in [(saved, source), (emptied, markdown)] {
      let existingDestination = NativeSaveDestination(url: existing, replacing: existing == source ? before : nil)
      var rejected = false
      do { _ = try saveChosenDestination(draft, existingDestination, confirmRecovery: { true }) }
      catch is BundleFailure { rejected = true }
      guard rejected, draft.dirty, draft.isRecoveredDraft,
        try BundleDestination.inspect(source) == before, fm.fileExists(atPath: savedRoot.path),
        fm.fileExists(atPath: emptyRoot.path)
      else { throw BundleFailure("A recovered draft could replace an existing document") }
    }
    guard try closeSessions([emptied], decision: { _ in .discard }),
      !fm.fileExists(atPath: emptyRoot.path),
      try Data(contentsOf: parent.appendingPathComponent("草稿.md")) == Data("磁盘上的段落\n".utf8)
    else { throw BundleFailure("Discard of an emptied Markdown backup changed its source") }
    activateSession(saved)
    let body = saved.document
    let target = NativeSaveDestination(url: parent.appendingPathComponent("抢救副本.kangaroo"))
    guard status.stringValue.contains("独立草稿"), saved.title.contains("已发布"),
      DocumentModel.plainText(body.children).contains("保存失败仍可找回"),
      try !saveChosenDestination(saved, target, confirmRecovery: { false }),
      !fm.fileExists(atPath: target.url.path), saved.dirty,
      fm.fileExists(atPath: savedRoot.path)
    else { throw BundleFailure("Declining missing attachments lost the saved-note backup") }
    guard try saveChosenDestination(saved, target, confirmRecovery: { true }),
      !fm.fileExists(atPath: savedRoot.path), !saved.isUntitled, !saved.dirty,
      try BundleStore(url: target.url).originalDocument == body,
      try Data(contentsOf: target.url.appendingPathComponent("attachments/新文件.bin")) == Data([9, 8, 7]),
      !fm.fileExists(atPath: target.url.appendingPathComponent("attachments/旧文件.bin").path),
      try BundleDestination.inspect(source) == before
    else { throw BundleFailure("Recovery copy touched an unrelated replacement or lost local data") }
    print("PASS saved-note crash recovery, disabled and failed autosave, stale checkpoint cleanup, empty edits, original overwrite prevention, source replacement isolation and explicit missing attachment confirmation.")
  }
}
