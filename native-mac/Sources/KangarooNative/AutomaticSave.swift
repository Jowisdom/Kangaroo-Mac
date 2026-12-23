import AppKit
import KangarooCore

final class AutomaticSaveJob {
  let session: Session
  let source: BundleStore
  let snapshot: BundleStore
  let document: JSONValue
  let assets: [String: Data]
  let directories: Set<String>
  init(_ session: Session) {
    self.session = session
    source = session.store
    snapshot = session.store.detachedSaveCopy()
    document = session.document
    let staged = session.stagedTree
    assets = staged.files
    directories = staged.directories
  }
}

extension NativeApp {
  @objc func revealPreservedCopy() {
    guard !NativeRuntime.checking, let url = current?.preservedConflictURL else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  var documentSaveStatus: String {
    let english = NativeLanguage.current == "en"
    guard let session = current else { return english ? "Open a document to start editing" : "打开文档开始编辑" }
    if automaticSaveJobs[session.tabID] != nil { return english ? "Saving…" : "正在自动保存…" }
    if let error = session.automaticSaveError {
      if session.preservedConflictURL != nil {
        return english ? "Another version arrived during save. Both files were retained."
          : "保存期间检测到另一个版本，两份文件均已保留。"
      }
      if session.saveConflict {
        let prefix = session.autoWriteConflict ? (english ? "Autosave failed. " : "自动保存失败 · ") : ""
        return prefix + (english ? "File changed on disk. Compare versions or save a copy." : "文件已在其他位置更改。请比较版本或另存为副本。")
      }
      return english ? "Save failed. Your edits are still in this tab. \(error)" : "自动保存失败：\(error) · 修改保留在当前标签"
    }
    if session.isUntitled { return english ? "Unsaved document" : "未保存文档" }
    return session.dirty ? (english ? "Unsaved changes" : "有未保存修改") : (english ? "Saved" : "已保存")
  }

  func cancelAutomaticSaveTimer(for session: Session? = nil) {
    if let session {
      automaticSaveTimers.removeValue(forKey: session.tabID)?.invalidate()
      suspendedSaveTabs.remove(session.tabID)
    } else {
      automaticSaveTimers.values.forEach { $0.invalidate() }
      automaticSaveTimers.removeAll()
      suspendedSaveTabs.removeAll()
    }
  }

  // A tab owns its debounce, even after focus moves. A save panel can run a
  // nested event loop, so pause timers for the entire transaction, then only
  // resume still-open notes with outstanding edits.
  private func pauseAutomaticSaveTimers() {
    suspendedSaveTabs.formUnion(automaticSaveTimers.keys)
    automaticSaveTimers.values.forEach { $0.invalidate() }
    automaticSaveTimers.removeAll()
  }

  private func resumeAutomaticSaveTimers() {
    guard !saveActionInProgress, automaticSaveSuspension == 0, !suspendedSaveTabs.isEmpty else { return }
    let pending = suspendedSaveTabs
    suspendedSaveTabs.removeAll()
    for session in sessions where pending.contains(session.tabID) && session.automaticSaveError == nil {
      scheduleAutomaticSave(session)
    }
  }

  func scheduleAutomaticSave(_ session: Session) {
    cancelAutomaticSaveTimer(for: session)
    guard automaticSavingEnabled, !terminationApproved, !session.isUntitled, !session.saveConflict,
      session.store.warning == nil, session.dirty, sessions.contains(where: { $0 === session }),
      pendingComposition?.session !== session, current !== session || focused?.hasMarkedText() != true
    else { return }
    if saveActionInProgress || automaticSaveSuspension > 0 {
      suspendedSaveTabs.insert(session.tabID)
      return
    }
    let id = session.tabID
    automaticSaveTimers[id] = Timer.scheduledTimer(withTimeInterval: automaticSaveDelay, repeats: false)
    { [weak self, weak session] _ in
      self?.automaticSaveTimers.removeValue(forKey: id)
      guard let session else { return }
      self?.beginAutomaticSave(session)
    }
  }

  func beginAutomaticSave(_ session: Session) {
    guard automaticSavingEnabled, !terminationApproved, !saveActionInProgress,
      automaticSaveSuspension == 0, !session.saveConflict,
      sessions.contains(where: { $0 === session }), !session.isUntitled,
      session.dirty, session.store.warning == nil, automaticSaveJobs[session.tabID] == nil,
      pendingComposition?.session !== session, current !== session || focused?.hasMarkedText() != true
    else { return }
    let job = AutomaticSaveJob(session)
    automaticSaveJobs[session.tabID] = job
    // Keep the error bar in place until a retry succeeds. Hiding and showing
    // it around each write changes the height of the editor at the caret.
    refreshTitle()
    let beforeWrite = automaticSaveBeforeWrite
    automaticSaveQueue.async { [weak self] in
      let result = Result {
        try job.snapshot.save(
          job.document, assets: job.assets, directories: job.directories, beforeWrite: beforeWrite)
      }
      DispatchQueue.main.async {
        guard let self else { return }
        // A newer edit (especially Undo) may already need the deleted image.
        // Keep this job active until its filesystem work has completed.
        guard case .success = result, self.automaticSaveJobs[session.tabID] === job,
          session.store === job.source, session.document == job.document,
          session.attachmentLocations.blocked.isEmpty, !job.snapshot.isMarkdownFile else {
          self.finishAutomaticSave(job, result: result)
          return
        }
        let workspace = self.workspace
        let observed = session.attachmentLocations.files
        self.automaticSaveQueue.async {
          let moved = ManagedImages.recycle(in: job.snapshot, workspace: workspace, observed: observed)
          DispatchQueue.main.async { self.finishAutomaticSave(job, result: result, recycled: moved) }
        }
      }
    }
  }

  func finishAutomaticSave(_ job: AutomaticSaveJob, result: Result<Void, Error>,
    recycled: [String: TrashItem] = [:]) {
    let session = job.session
    guard automaticSaveJobs[session.tabID] === job else { return }
    automaticSaveJobs.removeValue(forKey: session.tabID)
    if sessions.contains(where: { $0 === session }), session.store === job.source {
      switch result {
      case .success:
        session.store = job.snapshot
        session.markAssetsCommitted(
          AssetTree(files: job.assets, directories: job.directories), document: job.document,
          rendered: current === session ? mediaViews : [])
        recordRecycledImages(recycled, session: session)
        session.automaticSaveError = nil
        if !hasCommittedDraftEdits(session) { session.discardSavedCheckpoint() }
        // Only the saved baseline changes. Newer edits, IME composition, text
        // views, selection, scroll position, attachments and undo stay intact.
        scheduleAutomaticSave(session)
      case .failure(let error):
        session.automaticSaveError = error.localizedDescription
        session.saveConflict = error is BundleFileConflict
        session.autoWriteConflict = session.saveConflict
        session.preservedConflictURL = (error as? BundleFileConflict)?.preservedAt
        cancelAutomaticSaveTimer(for: session)
        scheduleDraftCheckpoint(session)
        flushDraftCheckpoint(session)
      }
    }
    refreshTitle()
    finishPendingSaveActionIfReady()
  }

  /// User actions wait asynchronously for background writes, then run with new
  /// automatic saves suspended. No main-thread semaphore or run-loop pumping.
  @discardableResult func performAfterAutomaticSaves(_ action: @escaping () -> Void) -> Bool {
    guard !terminationApproved else { return false }
    if saveActionInProgress {
      queuedSaveActions.append(action)
      return true
    }
    saveActionInProgress = true
    pauseAutomaticSaveTimers()
    pendingSaveAction = action
    finishPendingSaveActionIfReady()
    return true
  }

  private func finishPendingSaveActionIfReady() {
    guard automaticSaveJobs.isEmpty, pendingSaveAction != nil else { return }
    while let action = pendingSaveAction {
      pendingSaveAction = nil
      withAutomaticSavingSuspended(action)
      if terminationApproved {
        queuedSaveActions.removeAll()
        windowCloseRequestPending = false
        // A close-window request may precede a Quit request in the queue. Even
        // when closing approves termination, AppKit still needs its deferred
        // Quit reply; dropping that queued reply would leave an invisible app.
        if terminationRequestPending {
          terminationRequestPending = false
          NSApp.reply(toApplicationShouldTerminate: true)
        }
      } else if !queuedSaveActions.isEmpty {
        pendingSaveAction = queuedSaveActions.removeFirst()
      }
    }
    saveActionInProgress = false
    let deferred = deferredAutomaticSaveSession
    deferredAutomaticSaveSession = nil
    if let deferred, current === deferred { scheduleAutomaticSave(deferred) }
    resumeAutomaticSaveTimers()
  }

  func withAutomaticSavingSuspended<T>(_ action: () throws -> T) rethrows -> T {
    automaticSaveSuspension += 1
    pauseAutomaticSaveTimers()
    defer {
      automaticSaveSuspension -= 1
      resumeAutomaticSaveTimers()
    }
    return try action()
  }

  func requireAutomaticSaveFinished(_ session: Session) throws {
    guard automaticSaveJobs[session.tabID] == nil else {
      throw BundleFailure("此文档正在自动保存，请等待写入完成。")
    }
  }
}
