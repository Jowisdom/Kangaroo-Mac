import AppKit
import KangarooCore

extension NativeApp {
  @objc func saveDocumentAs() {
    guard let session = current, session.store.warning == nil else { return }
    performAfterAutomaticSaves {
      do { _ = try self.presentSaveAs(for: session) } catch { self.show(error) }
    }
  }

  func saveFromEditor(_ session: Session) throws -> Bool {
    try session.saveConflict ? presentSaveAs(for: session) : saveSession(session)
  }

  private func presentSaveAs(for session: Session) throws -> Bool {
    guard sessions.contains(where: { $0 === session }), session.store.warning == nil else { return false }
    if current === session {
      focused?.unmarkText()
      window.makeFirstResponder(nil)
    }
    let caret = current === session ? selection() : session.editorSelection
    guard let destination = try chooseSaveDestination(for: session, copy: true) else {
      if current === session { restoreSelection(caret) }
      return false
    }
    let saved = try saveChosenDestination(session, destination)
    if !saved && current === session { restoreSelection(caret) }
    return saved
  }

  /// A partial copy is never an implicit fallback for a failed write. Only
  /// source failures qualify, and only a new file may hold the result.
  func saveChosenDestination(
    _ session: Session, _ destination: NativeSaveDestination,
    confirmRecovery: (() -> Bool)? = nil
  ) throws -> Bool {
    do {
      try saveSessionAs(session, to: destination.url, replacing: destination.replacing)
    } catch let error as CocoaError where error.code == .userCancelled {
      return false
    } catch let unavailable as BundleCopyUnavailable {
      let english = NativeLanguage.current == "en"
      guard !FileManager.default.fileExists(atPath: destination.url.path) else {
        throw BundleFailure(english ? "Choose a new filename for the recovery copy." : "请为恢复副本选择未使用的文件名。")
      }
      let missing = unavailable.missingReferences
      if session.isUntitled && missing.isEmpty {
        // This private package may be the only copy of sidebar-only files.
        // A partial save must not retire its backing directory.
        throw BundleFailure(english
          ? "The draft's attachments could not be verified. The draft is still open. Check the files or export a separate text copy."
          : "无法核对草稿中的附件，草稿仍保留在原标签页。请检查附件或单独导出正文副本。")
      }
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = english ? "Save the available contents of “\(session.title)”?" : "保存“\(session.title)”中可恢复的内容？"
      if missing.isEmpty {
        alert.informativeText = english
          ? "The original could not be verified. The copy will include your text and attachments held in memory. Other files from the original will be missing. Their links will be kept."
          : "无法确认原文档。副本将包含当前正文和内存中的附件。仅在原文件中的附件无法复制，正文中的链接会保留。"
      } else {
        let names = missing.prefix(3).joined(separator: "\n")
        alert.informativeText = english
          ? "The copy will keep your text and available files. \(missing.count) attachments are missing. Their links will be kept.\n\n\(names)"
          : "副本将保留当前正文和可读取的文件。缺少 \(missing.count) 个附件，正文中的链接会保留。\n\n\(names)"
      }
      alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\r"
      alert.addButton(withTitle: english ? "Save Copy" : "保存副本").keyEquivalent = ""
      guard confirmRecovery?() ?? (alert.runModal() == .alertSecondButtonReturn) else { return false }
      try requireAutomaticSaveFinished(session)
      do {
        try withAutomaticSavingSuspended {
          try saveSessionAsNow(session, to: destination.url, replacing: nil, recovery: unavailable)
        }
      } catch let error as CocoaError where error.code == .userCancelled { return false }
    }
    return true
  }

  func saveCurrentDocumentAs(to target: URL, replacing destination: BundleDestination? = nil) throws
  {
    focused?.unmarkText()
    guard let session = current, session.store.warning == nil else {
      throw BundleFailure("没有可另存为的文档。")
    }
    try saveSessionAs(session, to: target, replacing: destination)
  }

  func saveSessionAs(
    _ session: Session, to target: URL, replacing destination: BundleDestination? = nil
  ) throws {
    try requireAutomaticSaveFinished(session)
    try withAutomaticSavingSuspended {
      do {
        try saveSessionAsNow(session, to: target, replacing: destination)
      } catch let unavailable as BundleCopyUnavailable
        where !session.isUntitled && !session.saveConflict && unavailable.missingReferences.isEmpty {
        // Save As may be the first operation to discover a competing write.
        // Try the identity-checked attachment source before offering a partial copy.
        session.automaticSaveError = unavailable.localizedDescription
        session.saveConflict = true
        cancelAutomaticSaveTimer(for: session)
        scheduleDraftCheckpoint(session)
        flushDraftCheckpoint(session)
        if current === session { refreshTitle() }
        try saveSessionAsNow(session, to: target, replacing: destination)
      }
    }
  }

  private func saveSessionAsNow(
    _ session: Session, to target: URL, replacing destination: BundleDestination?,
    recovery: BundleCopyUnavailable? = nil
  ) throws {
    guard sessions.contains(where: { $0 === session }), session.store.warning == nil else {
      throw BundleFailure("没有可另存为的文档。")
    }
    if current === session {
      focused?.unmarkText()
      window.makeFirstResponder(nil)
    }
    let target = target.standardizedFileURL
    try requireOutsideDrafts(target)
    try session.requireNewRecoveryDestination(target)
    let resolvedTarget = target.resolvingSymlinksInPath().path
    guard
      !sessions.contains(where: {
        guard let scratch = $0.untitledDirectory?.resolvingSymlinksInPath().path else {
          return false
        }
        return resolvedTarget == scratch || resolvedTarget.hasPrefix(scratch + "/")
      })
    else {
      throw BundleFailure("请选择临时草稿目录之外的保存位置。")
    }
    if resolvedTarget == session.store.url.resolvingSymlinksInPath().path {
      guard !session.saveConflict, recovery == nil else {
        throw BundleFailure(NativeLanguage.current == "en" ? "Choose a different location for the copy." : "请为副本选择其他保存位置。")
      }
      try writeNoteInPlace(session)
      return
    }
    guard
      !sessions.contains(where: {
        $0 !== session && $0.store.url.resolvingSymlinksInPath() == target.resolvingSymlinksInPath()
      })
    else {
      throw BundleFailure("目标文档已在另一个标签页打开，请先关闭该标签页。")
    }
    let caret = current === session ? selection() : session.editorSelection
    let original = session.document
    let assets = session.stagedTree
    let copy: BundleStore
    let originalStore = session.store
    let source = originalStore.detachedSaveCopy()
    let revision = session.searchRevision
    func confirmUnchangedTab() throws {
      guard sessions.contains(where: { $0 === session }), session.store === originalStore,
        source.sameDiskGeneration(as: session.store), session.searchRevision == revision,
        session.stagedTree == assets, pendingComposition?.session !== session else {
        // The verified copy is already published. A later edit must stay in
        // its own tab, including the original untitled attachment directory.
        if sessions.contains(where: { $0 === session }) { flushDraftCheckpoint(session) }
        let en = NativeLanguage.current == "en"
        throw BundleFailure((en ? "The copy was saved. Newer changes remain in the original tab."
          : "副本已经写入，后续修改仍保留在原标签页中。") + "\n" + target.path)
      }
    }
    let approved = session.saveConflict || session.isRecoveredDraft ? nil : destination
    let retiringDraft = session.isUntitled
    func publish(cancellable: Bool, _ work: @escaping (SaveWorkToken) throws -> BundleStore) throws -> BundleStore {
      do {
        let result = try ManualSaveWork(cancellable: cancellable).run(name: target.lastPathComponent, owner: window) { token in
          try PublishedNote(work(token), retiringDraft: retiringDraft)
        }
        return try result.accept()
      } catch let failure as BundleFileConflict {
        scheduleDraftCheckpoint(session)
        flushDraftCheckpoint(session)
        throw failure
      }
    }
    if let recovery, recovery.missingReferences.isEmpty {
      let resources = AssetTree(files: session.stagedAssets, directories: session.stagedDirectories)
      copy = try publish(cancellable: true) { token in
        try source.saveLocalRecoveryCopy(original, to: target, resources: resources,
          checkpoint: { try token.checkpoint("commit") })
      }
    } else if source.isMarkdownFile {
      let asBundle = target.pathExtension.lowercased() == "kangaroo"
      if !asBundle && isWorkspaceDiary(target) { throw BundleFailure("Dairy 是日记专用文件夹。") }
      copy = try publish(cancellable: false) { _ in
        if asBundle { return try source.importMarkdownCopy(original, to: target, resources: assets) }
        return try source.saveMarkdownAs(original, to: target, resources: assets, replacing: approved)
      }
      try confirmUnchangedTab()
      // Cross-folder link targets and imported assets belong to the new file.
      // Never replay undo snapshots captured against the previous resource root.
      session.undo.removeAllActions()
      session.stagedAssets.removeAll()
      session.stagedDirectories.removeAll()
      session.store = copy
      session.document = copy.originalDocument
      session.editorSelection = caret
      session.automaticSaveError = nil
      session.discardSavedCheckpoint()
      noteRecentDocument(session)
      if session.pinned { persistPinnedTabs() }
      if current === session { render(); restoreSelection(caret) } else { renderTabs() }
      if workspace != nil { reloadWorkspaceTree() }
      refreshTitle()
      return
    } else {
      // Verify the original even when the user allows specific missing
      // attachments. A different or further damaged source still fails.
      let conflict = session.saveConflict, first = session.isUntitled
      let restoredDraft = first && session.draftRecovery?.origin != nil
      let allowed = Set(recovery?.missingReferences ?? [])
      copy = try publish(cancellable: true) { token in
        try source.saveAs(
          original, to: target, assets: assets.files, directories: assets.directories,
          replacing: approved, resolvingConflict: conflict, preservingExistingHeading: first,
          restoringSnapshot: restoredDraft, allowedMissingReferences: allowed, checkpoint: token.checkpoint)
      }
    }
    try confirmUnchangedTab()
    let addedHeading = copy.originalDocument.children.count == original.children.count + 1
    var restored = caret
    // A new title is inserted before the body; caret positions in the body retain
    // their original text offset. Existing title selections are clamped by render.
    if addedHeading, var next = restored {
      if !next.path.isEmpty { next.path[0] += 1 }
      if var media = next.mediaPath {
        media[0] += 1
        next.mediaPath = media
      }
      if let cells = next.tableCells {
        var path = cells.path
        path[0] += 1
        next.tableCells = TableCellSelection(
          path: path, rows: cells.rows, columns: cells.columns, anchor: cells.anchor,
          head: cells.head)
      }
      if let range = next.documentRange {
        let delta = DocumentModel.nodeSize(copy.originalDocument.children[0])
        next.documentRange = DocumentSelection(
          anchor: range.anchor + delta, head: range.head + delta)
      }
      restored = next
    } else if restored?.documentRange != nil {
      // Title length changes shift all later global positions. Text-local selections
      // already retain their path and offset without conversion.
      let oldSize = original.children.first.map(DocumentModel.nodeSize) ?? 0
      let newSize = copy.originalDocument.children.first.map(DocumentModel.nodeSize) ?? 0
      func mapped(_ position: Int) -> Int {
        position >= oldSize ? position + newSize - oldSize : min(position, max(1, newSize - 1))
      }
      if let range = restored?.documentRange {
        restored?.documentRange = DocumentSelection(
          anchor: mapped(range.anchor), head: mapped(range.head))
      }
    }
    session.store = copy
    session.markAssetsCommitted(assets, document: original)
    session.automaticSaveError = nil
    session.discardSavedCheckpoint()
    session.removeUntitledBackingStore()
    noteRecentDocument(session)
    if session.pinned {
      normalizeTabOrder()
      persistPinnedTabs()
    }
    change(
      copy.originalDocument, session: session, rerender: false, afterSelection: restored,
      undoSelection: caret)
    session.editorSelection = restored
    if current === session {
      render()
      restoreSelection(restored)
    } else {
      renderTabs()
    }
    if workspace != nil { reloadWorkspaceTree() }
    refreshTitle()
  }
}
