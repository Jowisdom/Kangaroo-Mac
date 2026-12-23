import AppKit
import KangarooCore

/// The disk reader and copy writer never own live editor objects.
struct ConflictInput {
  let tab: String
  let revision: UInt64
  let source: BundleStore
  let document: JSONValue
  let assets: AssetTree
  let dirty: Bool
  let alreadyConflicted: Bool
  let english: Bool
  let reserved: Set<String>
  let drafts: URL?
  let copyFolder: URL

  init(_ session: Session, in app: NativeApp) {
    tab = session.tabID
    revision = session.searchRevision
    source = session.store.detachedSaveCopy()
    document = session.document
    assets = session.stagedTree
    dirty = session.dirty
    alreadyConflicted = session.saveConflict
    english = NativeLanguage.current == "en"
    reserved = Set(app.sessions.map { $0.store.url.path.lowercased() })
    drafts = app.draftRecoveryRoot
    let url = session.store.url
    if let workspace = app.workspace, app.isWorkspaceDiary(url) || app.isWorkspaceTrash(url) {
      copyFolder = workspace
    } else { copyFolder = url.deletingLastPathComponent() }
  }

  func matches(_ session: Session) -> Bool {
    session.tabID == tab && session.searchRevision == revision && session.store.sameDiskGeneration(as: source)
      && session.stagedTree == assets && session.dirty == dirty
  }

  private func newCopyURL() throws -> URL {
    let url = source.url
    let parent = copyFolder
    guard !parent.pathComponents.contains(where: { [".Trash", ".Trashes", WorkspaceFiles.trash].contains($0) })
    else { throw ConflictFailure.destination }
    let ext = source.isMarkdownFile ? url.pathExtension : "kangaroo"
    let suffix = english ? " (local copy)" : "（本地副本）"
    var stem = ""
    for character in url.deletingPathExtension().lastPathComponent {
      guard stem.utf8.count + String(character).utf8.count + suffix.utf8.count + ext.utf8.count + 10 <= 255 else { break }
      stem.append(character)
    }
    for index in 1...1000 {
      let number = index == 1 ? "" : " \(index)"
      let target = parent.appendingPathComponent(stem + suffix + number + "." + ext)
      if reserved.contains(target.path.lowercased()) || FileManager.default.fileExists(atPath: target.path) { continue }
      guard !DraftRecovery.contains(target, in: drafts) else { break }
      return target
    }
    throw ConflictFailure.destination
  }

  func read() throws -> ConflictReview {
    let disk: BundleStore
    do { disk = try source.readOnlyDiskVersion() }
    catch { throw ConflictFailure.unavailable }
    let changed = !disk.sameDiskGeneration(as: source)
    let copy = dirty && (changed || alreadyConflicted) ? try newCopyURL() : nil
    let local = dirty ? document : source.originalDocument
    let before = try source.comparisonText(for: local)
    let after = try disk.comparisonText(for: disk.originalDocument)
    return ConflictReview(input: self, disk: disk, changed: changed, copyURL: copy,
      preview: ConflictPreview(before, after, displayAttachmentNames: !source.isMarkdownFile))
  }
}

enum ConflictFailure: Error {
  case unavailable, stale, destination, copied(URL)
  func message(_ en: Bool) -> String {
    switch self {
    case .unavailable:
      return en ? "Cannot verify this file. Reconnect the drive or wait for sync to finish, then refresh."
        : "无法验证磁盘版本。请检查磁盘连接，等待同步完成后再刷新。"
    case .stale:
      return en ? "The note changed again. Your edits are still in this tab. Refresh to compare again."
        : "笔记又有变化，当前标签的修改已保留。请刷新后重新比较。"
    case .destination:
      return en ? "Could not save a verified copy. Check the location and attachments or use Save As."
        : "无法保存并验证副本，请检查文件夹和附件，或使用“另存为”。"
    case .copied(let url):
      return en ? "The files changed during verification. Your tab is unchanged. Check “\(url.lastPathComponent)” before retrying."
        : "校验期间文件发生变化，当前标签已保留。重试前请检查“\(url.lastPathComponent)”。"
    }
  }
}

struct ConflictResolution {
  let disk: BundleStore
  let copy: BundleStore?
  fileprivate let files: SavedFileStates
}

struct ConflictReview {
  let input: ConflictInput
  let disk: BundleStore
  let changed: Bool
  let copyURL: URL?
  let preview: ConflictPreview

  /// Never write the original. Even “Use Disk” must publish and verify
  /// unsaved local edits first. New files use exclusive publication.
  func resolve(request: SearchRequest, afterCopy: ((URL) throws -> Void)? = nil) throws -> ConflictResolution {
    func validate() throws -> BundleStore {
      guard let fresh = try? input.source.readOnlyDiskVersion(), fresh.sameDiskGeneration(as: disk)
      else { throw ConflictFailure.stale }
      return fresh
    }
    try request.checkCancellation()
    var files = SavedFileStates()
    try files.observe(disk)
    let fresh = try validate()
    guard let copyURL else {
      guard !input.dirty && changed else { throw ConflictFailure.stale }
      return ConflictResolution(disk: fresh, copy: nil, files: files)
    }
    guard !DraftRecovery.contains(copyURL, in: input.drafts),
      !FileManager.default.fileExists(atPath: copyURL.path) else { throw ConflictFailure.destination }
    let saved: BundleStore
    try request.checkCancellation()
    if input.source.isMarkdownFile {
      saved = try input.source.saveMarkdownAs(input.document, to: copyURL, resources: input.assets, replacing: nil)
    } else {
      // Use the exact reviewed generation as the attachment source. Letting
      // Save As discover another generation here could mix two syncs.
      saved = try fresh.saveAs(input.document, to: copyURL, assets: input.assets.files,
        directories: input.assets.directories, restoringSnapshot: true,
        checkpoint: { _ in try request.checkCancellation() })
    }
    do {
      try afterCopy?(copyURL)
      try files.observe(saved)
      let copy = try saved.readOnlyDiskVersion()
      guard copy.sameDiskGeneration(as: saved) else { throw ConflictFailure.stale }
      // A synchronizer can replace an attachment without touching the
      // manifest. Check every staged resource before retiring the draft.
      if !input.assets.files.isEmpty || !input.assets.directories.isEmpty {
        let paths = try DocumentAssets.references(in: input.document.children, allowExternal: true)
        let tree = try input.assets.selecting(paths)
        for (path, bytes) in tree.files {
          try request.checkCancellation()
          let file = try BundleStore.safeURL(path, in: copy.resourceRoot)
          try files.observe(file)
          guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular,
            try Data(contentsOf: file) == bytes else { throw ConflictFailure.stale }
        }
        for path in tree.directories {
          let folder = try BundleStore.safeURL(path, in: copy.resourceRoot)
          try files.observe(folder)
          guard try FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
          else { throw ConflictFailure.stale }
        }
      }
      return ConflictResolution(disk: try validate(), copy: copy, files: files)
    } catch {
      // A new sibling may already have synced. Never delete it on failure.
      throw ConflictFailure.copied(copyURL)
    }
  }
}

extension NativeApp {
  var canReviewSaveConflict: Bool {
    guard let session = current else { return false }
    return !session.isUntitled && session.store.warning == nil && calendarWorkspace == nil
      && !rendererClosed && window?.attachedSheet == nil && !terminationApproved
      && !terminationRequestPending && !windowCloseRequestPending && !helpIsKeyWindow && NSApp.modalWindow == nil
  }

  func updateConflictButton(_ button: NSButton) {
    let en = NativeLanguage.current == "en"
    button.title = en ? "Compare…" : "比较版本…"
    button.toolTip = en ? "Compare local edits with the version on disk" : "比较本地修改和磁盘版本"
    button.setAccessibilityLabel(button.toolTip)
    button.isHidden = current?.saveConflict != true || current?.isUntitled != false
  }

  func focusOpenConflictReview() -> Bool {
    guard let panel = window?.attachedSheet as? SaveConflictPanel else { return false }
    window.makeKeyAndOrderFront(nil)
    panel.returnToReview()
    return true
  }

  @objc func reviewSaveConflict() {
    guard canReviewSaveConflict, let session = current else { return }
    performAfterAutomaticSaves { [self, session] in
      guard self.canReviewSaveConflict, self.current === session else { return }
      self.focused?.unmarkText()
      guard self.pendingComposition == nil else { return }
      self.cancelAutomaticSaveTimer(for: session)
      self.flushDraftCheckpoint(session)
      let panel = SaveConflictPanel(app: self, session: session)
      self.window.beginSheet(panel) { [weak self, weak session] _ in
        guard let self, let session else { return }
        defer {
          if session.automaticSaveError == nil { self.scheduleAutomaticSave(session) }
        }
        guard self.current === session, !self.terminationApproved, !self.terminationRequestPending,
          !self.windowCloseRequestPending, !self.rendererClosed else { return }
        if let resolution = panel.resolution {
          self.applyConflictResolution(resolution, input: panel.input, openBoth: panel.openBoth)
        } else if panel.saveAsRequested {
          self.saveDocumentAs()
        }
      }
      panel.refreshComparison()
    }
  }

  @discardableResult
  func applyConflictResolution(_ result: ConflictResolution, input: ConflictInput, openBoth: Bool) -> Bool {
    guard let local = current, input.matches(local), pendingComposition == nil,
      automaticSaveJobs[local.tabID] == nil, !rendererClosed, calendarWorkspace == nil,
      !terminationApproved, !terminationRequestPending, !windowCloseRequestPending,
      !input.dirty || result.copy != nil,
      !sessions.contains(where: { $0 !== local && $0.store.url.path == result.copy?.url.path })
    else { return false }
    let caret = selection(), scroll = editorScroll.contentView.bounds.origin
    let disk = Session(result.disk)
    let saved = result.copy.map(Session.init)
    disk.pinned = local.pinned
    disk.searchQuery = local.searchQuery
    window.makeFirstResponder(nil)
    guard current === local, input.matches(local), pendingComposition == nil else { return false }
    guard result.files.unchanged else {
      let message = input.english
        ? "The file or its copy changed again. This tab is intact. Compare again before loading."
        : "原文件或副本再次变化，当前标签已保留。请重新比较后再载入。"
      if local.dirty {
        cancelAutomaticSaveTimer(for: local)
        local.automaticSaveError = message
        local.saveConflict = true
        scheduleDraftCheckpoint(local)
        flushDraftCheckpoint(local)
        refreshTitle()
      }
      restoreSelection(caret)
      updateDocumentStatus(message)
      return false
    }
    cancelAutomaticSaveTimer(for: local)
    documentFind.dismiss()
    sessions[activeIndex] = disk
    if let saved {
      noteRecentDocument(saved)
      if openBoth {
        saved.editorSelection = caret ?? saved.editorSelection
        saved.scrollPosition = scroll
        sessions.insert(saved, at: activeIndex + 1)
        activeIndex += 1
      }
    }
    // Snapshots in Undo (especially attachment operations) still refer to
    // the old path. Do not replay them against either new generation.
    local.releaseEditorResources()
    render()
    restoreTabState()
    syncWorkspaceEntry(to: current)
    if workspace != nil { reloadWorkspaceTree() }
    if let copy = result.copy, !openBoth {
      updateDocumentStatus(input.english ? "Local copy saved · \(copy.url.lastPathComponent)"
        : "本地副本已保存 · \(copy.url.lastPathComponent)")
    }
    return true
  }
}
