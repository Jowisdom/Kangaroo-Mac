import AppKit
import KangarooCore

extension NativeApp {
  func attachmentTrashEditorChecks() throws {
    let hadAttachments = attachmentPane.superview != nil
    if !hadAttachments { toggleDetailPanel(.attachment, persist: false) }
    defer { if !hadAttachments { toggleDetailPanel(.attachment, persist: false) } }
    let previous = sessions
    let previousIndex = activeIndex
    let previousWorkspace = workspace
    let previousPreferences = trashPreferences
    let preferenceSuite = "native-trash-check-" + UUID().uuidString
    trashPreferences = UserDefaults(suiteName: preferenceSuite)!
    let previousAuto = automaticSavingEnabled
    let previousDestination = saveDestinationProvider
    let previousConfirmation = attachmentDeleteConfirmation
    let previousErrors = attachmentTrashErrorHandler
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-trash-" + UUID().uuidString)
    let fm = FileManager.default
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    var errors: [Error] = []
    attachmentTrashErrorHandler = { errors.append($0) }
    defer {
      trashPreferences.removePersistentDomain(forName: preferenceSuite)
      trashPreferences = previousPreferences
      trashPanel?.close()
      trashPanel = nil
      sessions.forEach { $0.undo.removeAllActions() }
      sessions = previous
      activeIndex = previousIndex
      workspace = previousWorkspace
      automaticSavingEnabled = previousAuto
      saveDestinationProvider = previousDestination
      attachmentDeleteConfirmation = previousConfirmation
      attachmentTrashErrorHandler = previousErrors
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
      guard try condition() else { throw BundleFailure("Trash UI: " + name) }
    }
    let session = Session(try BundleStore.create(at: root.appendingPathComponent("trash.kangaroo")))
    sessions = [session]
    activeIndex = 0
    workspace = root
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try insertAssets([("中文 #%.bin", Data([0, 255, 10]))])
    let document = session.document
    let path = try DocumentAssets.references(in: document.children).first!
    let source = session.store.url.appendingPathComponent(path)
    let row = attachments.arrangedSubviews.compactMap { $0 as? AttachmentSidebarButton }.first!
    attachmentDeleteConfirmation = { _ in false }
    row.deleteAttachmentFile()
    try check(session.stagedTree.files[path] == Data([0, 255, 10]), "cancel retains unsaved bytes")
    attachmentDeleteConfirmation = { _ in true }
    row.deleteAttachmentFile()
    let trash = TrashStore(root: root)
    try check(
      errors.isEmpty && trash.items().count == 1, "sidebar deletion reaches compatible recycle bin")
    try check(
      session.document == document && !fm.fileExists(atPath: source.path),
      "delete keeps document references")
    try check(
      attachmentRows.count == 1 && attachmentRows.first?.entry?.exists == false,
      "deleted attachment appears only as a missing reference")
    try check(
      saveSession(session) && !fm.fileExists(atPath: source.path),
      "later save does not resurrect deleted bytes")
    undoEdit()
    try check(
      Data(contentsOf: source) == Data([0, 255, 10]) && trash.items().isEmpty,
      "menu undo restores original bytes")
    redoEdit()
    try check(
      !fm.fileExists(atPath: source.path) && trash.items().count == 1,
      "menu redo deletes actual file")
    // Legacy restore semantics preserve a new same-name file and restore to a sibling.
    try Data("other".utf8).write(to: source)
    undoEdit()
    try check(Data(contentsOf: source) == Data("other".utf8), "undo never overwrites a new file")
    let restored = source.deletingPathExtension().path + " restored 1." + source.pathExtension
    try check(
      Data(contentsOf: URL(fileURLWithPath: restored)) == Data([0, 255, 10]),
      "undo collision chooses restored suffix")
    redoEdit()
    try check(
      !fm.fileExists(atPath: restored) && Data(contentsOf: source) == Data("other".utf8),
      "redo follows the actual restored path")
    showTrash()
    try check(trashPanel?.items.count == 1, "native recycle bin lists deleted item")
    let panel = trashPanel!
    let language = NativeLanguage.current
    NativeLanguage.current = "en"
    panel.updateLanguage()
    try check(panel.window?.title.hasPrefix("Recycle Bin") == true &&
      panel.table.tableColumns.map(\.title) == ["Name", "Deleted", "Original location"] &&
      panel.message.stringValue == "1 item" && panel.retentionPicker.itemArray.last?.title.contains("days") == true,
      "English recycle bin, columns, retention and count")
    try mediaScreenshot(panel.window!.contentView!, path: "/private/tmp/kangaroo-native-trash-en.png")
    NativeLanguage.current = language
    panel.updateLanguage()
    panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    panel.window?.contentView?.layoutSubtreeIfNeeded()
    let view = panel.window!.contentView!
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
      view.cacheDisplay(in: view.bounds, to: image)
    }
    try image.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-trash.png"))
    panel.restoreSelected()
    try check(panel.table.selectedRowIndexes.isEmpty && !panel.deleteButton.isEnabled &&
      !panel.restoreButton.isEnabled, "restoring an item clears its selection")
    try check(
      panel.items.isEmpty && fm.fileExists(atPath: restored),
      "panel restore updates list and filesystem")
    // Restoring through the bin already completed the old deletion step.
    undoEdit()
    try check(
      errors.isEmpty && session.undo.canUndo,
      "already restored item does not trap earlier undo history")
    session.undo.removeAllActions()
    try newUntitledDocument()
    let draft = current!
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try insertAssets([("draft.bin", Data([7, 8]))])
    let draftDocument = draft.document
    let draftPath = try DocumentAssets.references(in: draftDocument.children).first!
    saveDestinationProvider = { _, _ in nil }
    let canceled = try deleteAttachmentFile(draftPath, session: draft)
    try check(
      canceled == nil && draft.isUntitled && draft.document == draftDocument && draft.dirty,
      "cancel first-save leaves draft editable and dirty")
    try check(draft.stagedTree.files[draftPath] == Data([7, 8]), "cancel keeps draft attachment")
    saveDestinationProvider = { _, _ in
      NativeSaveDestination(url: root.appendingPathComponent("published.kangaroo"))
    }
    _ = try deleteAttachmentFile(draftPath, session: draft)
    try check(
      !draft.isUntitled && trash.items().count == 1,
      "first-save places recycle bin outside disposable draft")
    undoEdit()
    try check(
      Data(contentsOf: draft.store.url.appendingPathComponent(draftPath)) == Data([7, 8]),
      "draft deletion undo restores published attachment")
    _ = try deleteAttachmentFile(draftPath, session: draft)
    let inherited = try trash.items()[0]
    var inheritedMetadata = inherited.metadata
    inheritedMetadata["deletedAt"] = .string("2000-01-01T00:00:00.000Z")
    try inheritedMetadata.encoded().write(to: URL(fileURLWithPath: inherited.metadataPath))
    for invalid in [[:], ["retentionDays": -1]] {
      trashPreferences.set(invalid, forKey: Self.trashSettingsKey)
      cleanupKnownTrashRoots()
      try check(configuredTrashRetention == nil && trash.items().count == 1,
        "damaged retention settings must not activate the legacy 30-day fallback")
    }
    trashPreferences.removeObject(forKey: Self.trashSettingsKey)
    cleanupKnownTrashRoots()
    try check(trash.items().count == 1, "unmigrated preference never expires an inherited bin")
    showTrash()
    let removalPanel = trashPanel!
    try check(
      removalPanel.configuredRetention == nil
        && removalPanel.retentionPicker.selectedItem?.tag == 0,
      "the initial picker must reflect that cleanup is disabled")
    removalPanel.retentionPicker.selectItem(withTag: 0)
    removalPanel.applyRetention()
    try check(
      configuredTrashRetention == 0 && removalPanel.configuredRetention == 0,
      "save never-clean preference")
    let item = try trash.items()[0]
    removalPanel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    removalPanel.confirmation = { _ in false }
    removalPanel.deleteSelected()
    try check(trash.items().count == 1, "cancel permanent deletion")
    removalPanel.confirmation = { _ in true }
    removalPanel.deleteSelected()
    try check(
      trash.items().isEmpty && !fm.fileExists(atPath: item.metadata["payloadPath"].string),
      "confirmed permanent deletion removes payload and metadata")
    let beforeExpiredUndo = draft.document
    undoEdit()
    try check(
      errors.isEmpty && draft.document == beforeExpiredUndo && draft.undo.canUndo,
      "permanent deletion consumes impossible filesystem undo and leaves earlier edits accessible")
    let orphan = root.appendingPathComponent("回收站/orphan/.hidden")
    try fm.createDirectory(
      at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([9]).write(to: orphan)
    removalPanel.confirmation = { _ in false }
    removalPanel.emptyTrash()
    try check(fm.fileExists(atPath: orphan.path), "cancel empty bin keeps orphan files")
    removalPanel.confirmation = { _ in true }
    removalPanel.emptyTrash()
    try check(!fm.fileExists(atPath: orphan.path), "empty bin removes orphan files too")
    try Data([11]).write(to: draft.store.url.appendingPathComponent("attachments/expired.bin"))
    let expired = try trash.trashAttachment("attachments/expired.bin", bundle: draft.store)
    var meta = expired.metadata
    meta["deletedAt"] = .string("2000-01-01T00:00:00.000Z")
    try meta.encoded().write(to: URL(fileURLWithPath: expired.metadataPath))
    removalPanel.reload()
    try check(removalPanel.items.count == 1, "never-clean retains old item")
    removalPanel.retentionPicker.selectItem(withTag: 7)
    var warning = ""
    removalPanel.confirmation = { warning = $0; return false }
    removalPanel.applyRetention()
    try check(warning.contains("7") && configuredTrashRetention == 0 && removalPanel.configuredRetention == 0
      && removalPanel.retentionPicker.selectedTag() == 0
      && trash.items().count == 1, "cancelling cleanup preserves both the policy and the expired item")
    removalPanel.confirmation = { _ in true }
    removalPanel.retentionPicker.selectItem(withTag: 7)
    removalPanel.applyRetention()
    try check(
      configuredTrashRetention == 7 && removalPanel.items.isEmpty,
      "saving seven-day policy cleans expired item")
    // A new window reads persisted choices rather than resetting to the default.
    showTrash()
    try check(trashPanel?.retentionPicker.selectedItem?.tag == 7, "reopened panel keeps settings")
    let removalView = trashPanel!.window!.contentView!
    removalView.layoutSubtreeIfNeeded()
    let removalImage = removalView.bitmapImageRepForCachingDisplay(in: removalView.bounds)!
    removalView.effectiveAppearance.performAsCurrentDrawingAppearance {
      removalView.cacheDisplay(in: removalView.bounds, to: removalImage)
    }
    try removalImage.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-trash-settings.png"))
    try attachmentCleanupChecks(in: root, trash: trash)
    print(
      "PASS native trash management: permanent delete/empty confirmation and cancellation, orphan cleanup, never/7-day preference, expiry and persistence"
    )
    print(
      "PASS native trash: sidebar cancel/delete, saved snapshots, menu undo/redo, same-name restore, panel restore, already-restored undo handling, draft first-save/cancel"
    )
  }

  private func attachmentCleanupChecks(in root: URL, trash: TrashStore) throws {
    let language = NativeLanguage.current, drafts = draftRecoveryRoot
    defer { NativeLanguage.current = language; draftRecoveryRoot = drafts }
    draftRecoveryRoot = root.appendingPathComponent("private-drafts")
    for locale in ["zh", "en"] {
      NativeLanguage.current = locale
      let actions: [RecycleBinAction] = [.move("notes.txt", references: 1), .cleanup(2),
        .purge("notes.txt"), .purge(nil), .empty]
      for action in actions {
        let alert = action.alert()
        let text = ([alert.messageText, alert.informativeText] + alert.buttons.map(\.title)).joined()
        guard alert.alertStyle == .warning, alert.buttons.count == 2,
          alert.buttons[0].title == (locale == "en" ? "Cancel" : "取消"),
          alert.buttons[0].keyEquivalent == "\r", alert.buttons[1].keyEquivalent.isEmpty,
          alert.buttons[1].hasDestructiveAction,
          (text.range(of: "[一-龥]", options: .regularExpression) != nil) == (locale == "zh")
        else { throw BundleFailure("Trash UI: destructive actions must be localized and default to cancel") }
      }
    }
    let draft = try newUntitledDocument()
    let file = "attachments/cleanup.txt"
    let data = Data([12, 28, 95])
    try publishUnreferencedAttachments([file], tree: AssetTree(files: [file: data]), session: draft)
    saveDestinationProvider = { _, _ in nil }
    var prompts = 0
    try confirmAttachmentCleanup(draft) { _ in prompts += 1; return true }
    guard prompts == 0, draft.isUntitled,
      try Data(contentsOf: draft.store.url.appendingPathComponent(file)) == data else {
      throw BundleFailure("Trash UI: cancelling first save must not clean draft files")
    }
    let target = root.appendingPathComponent("cleanup.kangaroo")
    saveDestinationProvider = { _, _ in NativeSaveDestination(url: target) }
    try confirmAttachmentCleanup(draft) { alert in
      prompts += 1
      return !draft.isUntitled && alert.messageText.contains("1 unreferenced attachment")
    }
    guard prompts == 1, !FileManager.default.fileExists(atPath: target.appendingPathComponent(file).path),
      try trash.items().count == 1 else {
      throw BundleFailure("Trash UI: first save should clean the published attachment after confirmation")
    }
    undoEdit()
    let published = target.appendingPathComponent(file)
    guard try Data(contentsOf: published) == data, try trash.items().isEmpty else {
      throw BundleFailure("Trash UI: undo after first save must restore the attachment")
    }
    let replacement = Data([14, 32, 102])
    try confirmAttachmentCleanup(draft) { _ in
      (try? replacement.write(to: published, options: .atomic)) != nil
    }
    guard try Data(contentsOf: published) == replacement, try trash.items().isEmpty else {
      throw BundleFailure("Trash UI: replacing a file during confirmation must protect it from cleanup")
    }
    print("PASS native draft cleanup: cancel first save, confirm published bytes, undo and external replacement.")
  }
}
