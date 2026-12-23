import AppKit
import KangarooCore

extension NativeApp {
  func automaticSaveChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousEnabled = automaticSavingEnabled
    let previousDelay = automaticSaveDelay
    let previousHook = automaticSaveBeforeWrite
    let previousSaveProvider = saveDestinationProvider
    let previousApproval = terminationApproved
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-autosave-" + UUID().uuidString)
    var gates: [DispatchSemaphore] = []
    cancelAutomaticSaveTimer()
    automaticSavingEnabled = true
    automaticSaveDelay = 0.08
    sessions = []
    activeIndex = 0
    defer {
      automaticSavingEnabled = false
      cancelAutomaticSaveTimer()
      gates.forEach { $0.signal() }
      let deadline = Date().addingTimeInterval(5)
      while !automaticSaveJobs.isEmpty && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      sessions.forEach {
        $0.undo.removeAllActions()
        $0.removeUntitledBackingStore()
      }
      sessions = previous
      activeIndex = previousIndex
      automaticSaveBeforeWrite = previousHook
      saveDestinationProvider = previousSaveProvider
      automaticSavingEnabled = previousEnabled
      automaticSaveDelay = previousDelay
      deferredAutomaticSaveSession = nil
      terminationApproved = previousApproval
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Automatic save: " + label) }
    }
    func pump(_ duration: TimeInterval) {
      RunLoop.current.run(until: Date().addingTimeInterval(duration))
    }
    func wait(_ label: String, until condition: () -> Bool) throws {
      let deadline = Date().addingTimeInterval(5)
      var satisfied = condition()
      while !satisfied && Date() < deadline {
        pump(0.01)
        satisfied = condition()
      }
      try check(satisfied, label)
    }
    func make(_ name: String, at destination: URL? = nil) throws -> Session {
      let store = try BundleStore.create(
        at: destination ?? root.appendingPathComponent(name + ".kangaroo"))
      try store.save(
        .object([
          "type": .string("doc"), "futureAutosave": .object(["keep": .bool(true)]),
          "content": .array([.paragraph(name)]),
        ]))
      let session = Session(store)
      sessions.append(session)
      activateSession(session)
      render()
      restoreSelection(
        EditorSelection(path: [0], range: NSRange(location: name.utf16.count, length: 0)))
      return session
    }
    func type(_ value: String) {
      focused!.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    func blockNextWrite() -> (started: DispatchSemaphore, release: DispatchSemaphore) {
      let started = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
      gates.append(release)
      automaticSaveBeforeWrite = { index in
        if index == 0 {
          guard !Thread.isMainThread else { throw BundleFailure("Writer ran on main thread") }
          started.signal()
          guard release.wait(timeout: .now() + 4) == .success else {
            throw BundleFailure("Test write gate timed out")
          }
        }
      }
      return (started, release)
    }
    func waitForStart(_ gate: (started: DispatchSemaphore, release: DispatchSemaphore)) throws {
      try wait("background writer starts") { gate.started.wait(timeout: .now()) == .success }
    }
    let export = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_AUTOSAVE_FIXTURE"].map {
      URL(fileURLWithPath: $0)
    }
    let a = try make("自动保存", at: export)
    let baseline = a.store.originalDocument
    let initialID = a.store.manifest["documentId"]
    let initialRevision = a.store.manifest["revision"].int
    type(" 中文")
    pump(0.04)
    try check(
      try BundleStore(url: a.store.url).originalDocument == baseline,
      "debounce does not write immediately")
    type(" 😀")
    pump(0.04)
    try check(
      try BundleStore(url: a.store.url).originalDocument == baseline, "new input restarts debounce")
    let view = focused!
    let caret = view.selectedRange()
    let document = a.document
    try wait("debounced save completes") { !a.dirty && automaticSaveJobs.isEmpty }
    try check(
      a.store.originalDocument == document
        && a.store.manifest["revision"].int == initialRevision + 1,
      "one revision for burst of input")
    try check(
      focused === view && window.firstResponder === view && view.selectedRange() == caret,
      "saving does not rebuild editor or move focus/caret")
    try check(
      a.undo.canUndo && a.store.manifest["documentId"] == initialID,
      "undo and document identity retained")
    a.undo.undo()
    try wait("undo autosaves") { !a.dirty && automaticSaveJobs.isEmpty }
    a.undo.redo()
    try wait("redo autosaves") { !a.dirty && automaticSaveJobs.isEmpty }
    try check(a.document == document, "redo returns to edited document")

    let gate = blockNextWrite()
    type(" 旧快照")
    let firstSnapshot = a.document
    try waitForStart(gate)
    let sourceStore = a.store
    type(" 新输入")
    let latest = a.document
    let liveView = focused!
    let liveRange = focused!.selectedRange()
    try check(
      a.store === sourceStore && a.store.originalDocument == document && a.dirty,
      "in-flight save does not change editor baseline prematurely")
    pump(0.12)
    try check(
      a.document == latest && focused === liveView,
      "main loop stays editable while write is blocked")
    automaticSaveBeforeWrite = nil
    gate.release.signal()
    try wait("first snapshot completes") { a.store.originalDocument == firstSnapshot }
    try check(
      a.document == latest && a.dirty && focused === liveView
        && focused?.selectedRange() == liveRange, "older save cannot erase newer input")
    try wait("newer input is saved next") { !a.dirty && automaticSaveJobs.isEmpty }
    try check(
      try BundleStore(url: a.store.url).originalDocument == latest, "latest contents reach disk")

    type(" 组合前")
    let beforeComposition = a.document
    let beforeIMEOnDisk = a.store.originalDocument
    focused!.setMarkedText(
      "候选", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    pump(0.18)
    try check(
      pendingComposition != nil && focused!.hasMarkedText() && automaticSaveJobs.isEmpty,
      "IME holds automatic save without committing candidate")
    try check(
      try BundleStore(url: a.store.url).originalDocument == beforeIMEOnDisk,
      "candidate and earlier pending edit stay unsaved during composition")
    focused!.unmarkText()
    try wait("committed IME saves") { !a.dirty && automaticSaveJobs.isEmpty }
    try check(
      a.document.children[0].children.map { $0["text"].string }.joined().hasSuffix("候选"),
      "IME commit persists whole candidate")
    type(" 取消前")
    let beforeCancel = a.document
    focused!.setMarkedText(
      "取消候选", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(cancelComposition(), "cancel IME")
    try wait("earlier edit saves after IME cancellation") { !a.dirty && automaticSaveJobs.isEmpty }
    try check(
      a.document == beforeCancel && a.document != beforeComposition,
      "cancelled candidate is never saved")

    let b = try make("另一个标签")
    activateSession(a)
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    type("切换前 ")
    let latestA = a.document
    activateSession(b)
    type("另一个标签也有输入 ")
    let latestB = b.document
    performAfterAutomaticSaves {}
    try wait("both tab timers survive a serialized command") {
      !a.dirty && !b.dirty && automaticSaveJobs.isEmpty
    }
    try check(try BundleStore(url: a.store.url).originalDocument == latestA
      && BundleStore(url: b.store.url).originalDocument == latestB && current === b,
      "switching tabs persists each note independently")
    activateSession(a)
    type("再次编辑 ")
    try wait("editing reactivated tab saves") { !a.dirty && automaticSaveJobs.isEmpty }

    let switching = blockNextWrite()
    type("后台完成 ")
    try waitForStart(switching)
    type("后台写入时的新输入 ")
    let secondA = a.document
    activateSession(b)
    focused!.setMarkedText("候选", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let bView = focused
    let bSelection = selection()
    automaticSaveBeforeWrite = nil
    switching.release.signal()
    try wait("inactive tab persists edits made during its first write") {
      !a.dirty && automaticSaveJobs.isEmpty
    }
    try check(try BundleStore(url: a.store.url).originalDocument == secondA
      && focused?.hasMarkedText() == true, "inactive save respects composition in the new tab")
    try check(
      !a.dirty && current === b && focused === bView && selection()?.range == bSelection?.range,
      "inactive completion cannot switch current tab or selection")

    _ = cancelComposition()
    activateSession(a)
    let manual = blockNextWrite()
    type(" 手动保存前")
    try waitForStart(manual)
    type(" 手动最新")
    let manualDocument = a.document
    saveDocument()
    try check(
      saveActionInProgress && pendingSaveAction != nil,
      "Command-S waits for automatic write asynchronously")
    automaticSaveBeforeWrite = nil
    manual.release.signal()
    try wait("manual save drains writer and saves latest") {
      !saveActionInProgress && automaticSaveJobs.isEmpty
    }
    try check(
      !a.dirty && a.store.originalDocument == manualDocument,
      "manual save includes edits made during write")

    let saveAs = blockNextWrite()
    type(" 另存前")
    try waitForStart(saveAs)
    type(" 副本独有")
    let copyDocument = a.document
    let sourceURL = a.store.url
    let copyURL = root.appendingPathComponent("自动保存副本.kangaroo")
    var panelRequests = 0
    let oldProvider = saveDestinationProvider
    saveDestinationProvider = { session, copy in
      panelRequests += 1
      try check(
        session === a && copy && self.automaticSaveJobs.isEmpty,
        "Save As panel opens after background commit")
      return NativeSaveDestination(url: copyURL)
    }
    saveDocumentAs()
    try check(panelRequests == 0 && saveActionInProgress, "Save As is deferred while writing")
    automaticSaveBeforeWrite = nil
    saveAs.release.signal()
    try wait("Save As finishes after writer") { !saveActionInProgress && automaticSaveJobs.isEmpty }
    saveDestinationProvider = oldProvider
    try check(
      panelRequests == 1 && a.store.url.path == copyURL.path && !a.dirty,
      "Save As adopts copied file")
    try check(
      a.document.children.dropFirst().map { $0 } == copyDocument.children,
      "Save As keeps latest unsaved body")
    try check(
      try BundleStore(url: sourceURL).originalDocument != copyDocument,
      "pending newer edits are not accidentally written into original by Save As")

    let closing = try make("关闭中的标签")
    let closeGate = blockNextWrite()
    type(" 写入完成后关闭")
    let closingURL = closing.store.url
    let closingDocument = closing.document
    try waitForStart(closeGate)
    closeTab(closing)
    try check(
      sessions.contains { $0 === closing } && saveActionInProgress,
      "close waits while background write owns bundle")
    automaticSaveBeforeWrite = nil
    closeGate.release.signal()
    try wait("close completes after commit") {
      !saveActionInProgress && !sessions.contains { $0 === closing }
    }
    try check(
      try BundleStore(url: closingURL).originalDocument == closingDocument,
      "closed document has complete committed data")

    let failed = try make("外部冲突")
    let external = try BundleStore(url: failed.store.url)
    var outside = external.originalDocument
    outside["content"] = .array([.paragraph("外部权威内容")])
    try external.save(outside)
    let externalBytes = try BundleDestination.inspect(failed.store.url)
    type(" 本地输入")
    let localDocument = failed.document
    try wait("external conflict reported without modal alert") {
      failed.automaticSaveError != nil && automaticSaveJobs.isEmpty
    }
    try check(
      failed.document == localDocument && failed.dirty && failed.undo.canUndo,
      "failed save preserves editable contents and undo")
    try check(
      try BundleDestination.inspect(failed.store.url) == externalBytes,
      "external data never overwritten")
    try check(
      status.stringValue.contains("自动保存失败") && status.stringValue.contains("比较版本") &&
      !reviewConflictButton.isHidden && !conflictSaveAs.isHidden && automaticSaveTimers.isEmpty,
      "failure visible in status without retry loop")
    pump(0.2)
    try check(
      automaticSaveJobs.isEmpty && failed.automaticSaveError != nil,
      "conflict does not retry forever")
    activateSession(b)
    activateSession(failed)
    scheduleAutomaticSave(failed)
    try check(automaticSaveTimers[failed.tabID] == nil, "switching does not retry a conflicted file")
    let conflictSource = failed.store.url
    try check(failed.saveConflict && !conflictSaveAs.isHidden, "conflict offers Save As")
    let recoveryURL = root.appendingPathComponent("保留本地内容.kangaroo")
    try check(closePrompt(failed, action: "关闭标签页").buttons.first?.title == "另存为…",
      "conflict prompt offers a separate copy")
    saveDestinationProvider = { _, _ in nil }
    try check(try !closeSessions([failed], decision: { _ in .save }) && current === failed && failed.dirty,
      "cancelling copy preserves the conflicted tab")
    saveDestinationProvider = { session, copy in
      try check(copy && session === failed, "save routes conflict to copy panel")
      return NativeSaveDestination(url: recoveryURL)
    }
    saveDocument()
    saveDestinationProvider = oldProvider
    try check(try BundleDestination.inspect(conflictSource) == externalBytes, "Save As leaves external edit intact")
    let recovered = try BundleStore(url: recoveryURL)
    try check(recovered.originalDocument == localDocument
      && failed.automaticSaveError == nil && conflictSaveAs.isHidden, "Save As retains the local branch")

    let partial = try make("投影冲突")
    let source = partial.store.url
    let projection = source.appendingPathComponent("text.md")
    try Data("外部编辑的 Markdown".utf8).write(to: projection)
    let beforeRescue = try BundleDestination.inspect(source)
    type(" 保留我的输入")
    let localBody = partial.document.children
    try wait("partial external edit is a save conflict") {
      partial.saveConflict && automaticSaveJobs.isEmpty
    }
    let rescueURL = root.appendingPathComponent("本地富文本副本.kangaroo")
    try saveSessionAs(partial, to: rescueURL)
    try check(try BundleDestination.inspect(source) == beforeRescue, "rescue leaves the conflicting source intact")
    let rescued = try BundleStore(url: rescueURL)
    try check(!partial.dirty && !partial.saveConflict && conflictSaveAs.isHidden && rescued.warning == nil
      && rescued.originalDocument.children == localBody, "rescue reopens with the local body")
    _ = try closeSessions([failed, partial], decision: { _ in .discard })

    let moved = try make("原件移走")
    let movedURL = root.appendingPathComponent("外部移动.kangaroo")
    try FileManager.default.moveItem(at: moved.store.url, to: movedURL)
    let movedBefore = try BundleDestination.inspect(movedURL)
    type(" 移走后继续编辑")
    let movedDocument = moved.document
    try wait("missing original offers a recovery copy") {
      moved.saveConflict && automaticSaveJobs.isEmpty && !conflictSaveAs.isHidden
    }
    let destination = NativeSaveDestination(url: root.appendingPathComponent("仅恢复本地内容.kangaroo"))
    try check(try !saveChosenDestination(moved, destination, confirmRecovery: { false })
      && moved.dirty && moved.undo.canUndo && moved.document == movedDocument
      && !FileManager.default.fileExists(atPath: destination.url.path), "declining incomplete rescue keeps edits")
    try check(try saveChosenDestination(moved, destination, confirmRecovery: { true })
      && !moved.dirty && !moved.saveConflict && moved.store.url.path == destination.url.path
      && BundleStore(url: destination.url).originalDocument == movedDocument
      && BundleDestination.inspect(movedURL) == movedBefore, "confirmed memory-only rescue preserves both versions")
    _ = try closeSessions([moved], decision: { _ in .discard })

    let retry = try make("失败后重试")
    let retryDisk = try BundleDestination.inspect(retry.store.url)
    automaticSaveBeforeWrite = { index in if index == 1 { throw BundleFailure("测试磁盘写入失败") } }
    type(" 重试内容")
    try wait("write failure rolls back") {
      retry.automaticSaveError != nil && automaticSaveJobs.isEmpty
    }
    try check(
      try BundleDestination.inspect(retry.store.url) == retryDisk,
      "failed transaction restores all bundle bytes")
    automaticSaveBeforeWrite = nil
    saveDocument()
    try check(
      !retry.dirty && retry.automaticSaveError == nil,
      "manual retry succeeds and clears automatic error")

    let draft = try newUntitledDocument()
    type("只在内存中")
    pump(0.18)
    try check(
      draft.isUntitled && draft.dirty && automaticSaveJobs.isEmpty
        && draft.store.originalDocument == .emptyDocument,
      "untitled edits do not auto-publish or prompt for destination")
    _ = try closeSessions([draft], decision: { _ in .discard })

    let exportedAssets = ProcessInfo.processInfo.environment[
      "KANGAROO_NATIVE_AUTOSAVE_ASSETS_FIXTURE"
    ].map { URL(fileURLWithPath: $0) }
    let assets = try make("附件自动保存", at: exportedAssets)
    let bytes = Data([0, 255, 10, 20])
    try insertAssets([("自动附件.bin", bytes)])
    let insertedCard = mediaViews.first
    let assetDocument = assets.document
    let staged = assets.stagedAssets
    try wait("attachment write completes") { !assets.dirty && automaticSaveJobs.isEmpty }
    try check(
      assets.document == assetDocument && staged == assets.stagedAssets,
      "attachment auto-save preserves memory used by undo")
    refreshAttachmentsFromDisk(assets)
    try check(insertedCard?.matchesFile(in: assets.store.resourceRoot) == true
      && mediaViews.first === insertedCard, "watching a committed attachment keeps its preview")
    for (name, data) in staged {
      try check(
        try Data(contentsOf: assets.store.url.appendingPathComponent(name)) == data,
        "attachment bytes persist")
    }
    undoEdit()
    try wait("attachment removal auto-saves") { !assets.dirty && automaticSaveJobs.isEmpty }
    redoEdit()
    try wait("attachment redo auto-saves") { !assets.dirty && automaticSaveJobs.isEmpty }
    try check(assets.document == assetDocument, "redo restores attachment after auto-save")

    let images = try make("图片清理")
    let imageRoot = images.store.url
    let path = "attachments/images/图片 #1.png"
    let linked = "attachments/images/保留 2.jpg"
    let unused = "attachments/images/旧图.png"
    let ordinary = "attachments/手动添加.png"
    let extra = "attachments/images/data.txt"
    let imageURL = imageRoot.appendingPathComponent(path)
    let fm = FileManager.default
    try AssetTree(files: [path: bytes, linked: bytes, unused: bytes, ordinary: bytes, extra: bytes]).write(into: imageRoot)
    let image: JSONValue = .object(["type": .string("image"),
      "attrs": .object(["src": .string(DocumentAssets.encodedPath(path))])])
    var link = JSONValue.paragraph("保留链接")
    var run = link.children[0]
    run["marks"] = .array([.object(["type": .string("link"),
      "attrs": .object(["href": .string(DocumentAssets.encodedPath(linked))])])])
    link["content"] = .array([run])
    var pictures = images.document
    pictures["content"] = .array([.paragraph("图片清理"), image, image, link])
    change(pictures, session: images, rerender: true)
    try writeNoteInPlace(images)
    try check(!fm.fileExists(atPath: imageRoot.appendingPathComponent(unused).path)
      && [path, linked, ordinary, extra].allSatisfy { fm.fileExists(atPath: imageRoot.appendingPathComponent($0).path) },
      "manual save recycles only unreferenced managed images")
    let renamed = imageRoot.appendingPathComponent("attachments/images/改名.png")
    try fm.moveItem(at: imageURL, to: renamed)
    try writeNoteInPlace(images)
    try check(fm.fileExists(atPath: renamed.path), "keep a referenced file renamed before the watcher runs")
    try fm.moveItem(at: renamed, to: imageURL)
    removeAttachmentReference(at: [1])
    try wait("save one remaining reference") { !images.dirty && automaticSaveJobs.isEmpty }
    try check(fm.fileExists(atPath: imageURL.path), "repeated image survives removal of one reference")
    let pendingRemoval = blockNextWrite()
    removeAttachmentReference(at: [1])
    try waitForStart(pendingRemoval)
    try check(fm.fileExists(atPath: imageURL.path), "no cleanup before commit")
    images.undo.undo()
    automaticSaveBeforeWrite = nil
    pendingRemoval.release.signal()
    try wait("undo during image removal save") { !images.dirty && automaticSaveJobs.isEmpty }
    try check(fm.fileExists(atPath: imageURL.path), "newer edit protects the image")
    images.undo.redo()
    try wait("last image removal saves") { !images.dirty && automaticSaveJobs.isEmpty }
    try check(!fm.fileExists(atPath: imageURL.path) && images.recycledImages[path] != nil,
      "last removal recycles the file")
    images.undo.undo()
    try check(try Data(contentsOf: imageURL) == bytes && images.document.children[1] == image,
      "one undo restores image reference and exact bytes")
    try wait("restored image saves") { !images.dirty && automaticSaveJobs.isEmpty }
    images.undo.redo()
    try wait("redo image cleanup") { !images.dirty && automaticSaveJobs.isEmpty }
    try check(!fm.fileExists(atPath: imageURL.path), "redo recycles image again")
    print("PASS managed image cleanup: orphans, links, duplicate references, save race, undo and redo.")

    let readonly = try make("只读")
    var future = readonly.store.manifest
    future["formatVersion"] = .number(99)
    try future.encoded().write(to: readonly.store.url.appendingPathComponent("manifest.json"))
    readonly.store = try BundleStore(url: readonly.store.url)
    let readonlyBytes = try BundleDestination.inspect(readonly.store.url)
    readonly.document["content"] = .array([.paragraph("不可自动写入")])
    scheduleAutomaticSave(readonly)
    pump(0.18)
    try check(
      automaticSaveJobs.isEmpty && automaticSaveTimers.isEmpty, "read-only store is never queued")
    try check(
      try BundleDestination.inspect(readonly.store.url) == readonlyBytes,
      "future format bytes unchanged")
    activateSession(retry)
    let beforeTermination = retry.store.originalDocument
    terminationApproved = true
    type(" 退出确认后")
    pump(0.12)
    try check(
      automaticSaveTimers.isEmpty && automaticSaveJobs.isEmpty
        && retry.store.originalDocument == beforeTermination,
      "approved termination cannot queue another automatic write")
    retry.undo.undo()
    terminationApproved = previousApproval
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-autosave.png")
    print(
      "PASS native automatic save: debounce, editable background writes, newer input, undo/redo, IME commit/cancel, tab isolation, manual/Save As/close sequencing, external conflicts, rollback/retry, staged attachments, untitled/readonly exclusions and reopen."
    )
  }

  func automaticSaveExitCheck(closeWindow: Bool, saveFirst: Bool, quitAfterClose: Bool) throws {
    guard let session = current else { throw BundleFailure("Missing exit fixture") }
    if closeWindow { showTrash() }
    let scratch = try Session.untitled()
    sessions.append(scratch)
    try FileManager.default.createDirectory(
      at: session.previewDirectory, withIntermediateDirectories: true)
    if let record = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_EXIT_SCRATCH_PATH"] {
      try JSONValue.object([
        "scratch": .string(scratch.untitledDirectory!.path),
        "preview": .string(session.previewDirectory.path),
      ]).encoded().write(to: URL(fileURLWithPath: record))
    }
    automaticSavingEnabled = true
    automaticSaveDelay = 0.02
    automaticSaveBeforeWrite = { index in
      guard index == 0 else { return }
      // NSApplication can start a nested event loop while waiting for its termination reply.
      // Deliver Quit as a run-loop event so queued main-thread save completions can run.
      let started = DispatchSemaphore(value: 0)
      RunLoop.main.perform {
        started.signal()
        if saveFirst { self.saveDocument() }
        if closeWindow && !quitAfterClose {
          _ = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,object: self.window,queue: .main) { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
          }
        }
        if closeWindow { self.window.performClose(nil) } else { NSApp.terminate(nil) }
        if quitAfterClose { NSApp.terminate(nil) }
      }
      guard started.wait(timeout: .now() + 10) == .success else {
        throw BundleFailure("自动保存退出测试未收到窗口事件。")
      }
    }
    var document = session.document
    document["content"] = .array(document.children + [.paragraph("自动保存退出验证")])
    change(document, session: session, rerender: true)
  }
}

extension NativeApp {
  func bottomReturnChecks() throws {
    let canvas = editorScroll.documentView!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bottom-edit-" + UUID().uuidString)
    let target = root.appendingPathComponent("Test.kangaroo")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    if let fixture = ProcessInfo.processInfo.environment["KANGAROO_SCROLL_FIXTURE"] {
      try FileManager.default.copyItem(at: URL(fileURLWithPath: fixture), to: target)
    } else {
      let store = try BundleStore.create(at: target)
      try store.save(.object(["type": .string("doc"), "content": .array((0..<120).map { .paragraph("Line " + String($0)) })]))
    }
    let s = Session(try BundleStore(url: target))
    sessions = [s]
    activeIndex = 0
    setWorkspaceRoot(root)
    render()
    let clip = editorScroll.contentView
    func layout() { window.contentView?.layoutSubtreeIfNeeded() }
    func pump(_ delay: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(delay)); layout() }
    pump(0.6)
    let last = s.document.children.count - 1
    let tail = s.document.children[last]
    restoreSelection(EditorSelection(path: [last], range: NSRange(location: DocumentModel.contentSize(tail), length: 0)))
    layout()
    clip.scroll(to: NSPoint(x: 0, y: max(0, canvas.bounds.height - clip.bounds.height)))
    editorScroll.reflectScrolledClipView(clip)
    pump(0.3)
    automaticSavingEnabled = true
    automaticSaveDelay = 0.12
    let originalCards = mediaViews
    var maxShift: CGFloat = 0
    // Simulate a second editor committing equivalent JSON with different
    // whitespace, key order and the legacy representation of blank paragraphs.
    let docURL = target.appendingPathComponent("document.json")
    let manifestURL = target.appendingPathComponent("manifest.json")
    var plain = s.store.originalDocument
    plain["content"] = .array(plain.children.map { node in
      guard node.type == "paragraph", node["content"] == .array([]) else { return node }
      var fields = node.object
      fields.removeValue(forKey: "content")
      return .object(fields)
    })
    let data = try JSONEncoder().encode(plain)
    var metadata = s.store.manifest
    let nextRevision = JSONValue.number(Decimal(metadata["revision"].int + 1))
    metadata["document"]["sha256"] = .string(BundleStore.hash(data))
    metadata["revision"] = nextRevision
    metadata["document"]["revision"] = nextRevision
    metadata["markdown"]["generatedFromRevision"] = nextRevision
    metadata["externalMarker"] = .bool(true)
    try data.write(to: docURL, options: .atomic)
    try metadata.encoded().write(to: manifestURL, options: .atomic)
    for n in 1...8 {
      guard let text = focused else { throw BundleFailure("Missing focus") }
      text.insertText("Test中文" + String(n), replacementRange: text.selectedRange())
      pump(n % 2 == 0 ? 0.18 : 0.05)
      let offset = clip.bounds.minY
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
      window.sendEvent(event)
      layout()
      maxShift = max(maxShift, abs(offset - clip.bounds.minY))
      pump(0.38)
      maxShift = max(maxShift, abs(offset - clip.bounds.minY))
      guard let line = focused else { throw BundleFailure("Return lost focus") }
      let rect = line.convert(line.bounds, to: clip)
      guard rect.minY >= clip.bounds.minY - 1, rect.maxY <= clip.bounds.maxY + 1, maxShift < 64 else {
        throw BundleFailure("Return displaced viewport: \(rect) in \(clip.bounds), shift \(maxShift)")
      }
      guard mediaViews.elementsEqual(originalCards, by: { $0 === $1 }) else {
        throw BundleFailure("Return rebuilt media")
      }
      guard focused?.nodePath == [last+n], s.automaticSaveError == nil else {
        throw BundleFailure(s.automaticSaveError ?? "Missing caret after Return")
      }
    }
    var deleteShift: CGFloat = 0
    func checkDeletion(_ range: DocumentSelection, forward: Bool, expectedCount: Int) throws {
      let before = s.document
      applyDocumentSelection(range)
      layout()
      let origin = clip.bounds.minY
      func checkViewport(_ operation: String) throws {
        for delay in [0.0, 0.35] {
          if delay > 0 { pump(delay) } else { layout() }
          deleteShift = max(deleteShift, abs(origin - clip.bounds.minY))
          guard let line = focused else { throw BundleFailure("\(operation) lost focus") }
          let rect = line.convert(line.bounds, to: clip)
          guard rect.minY >= clip.bounds.minY - 1, rect.maxY <= clip.bounds.maxY + 1,
            deleteShift < 64, mediaViews.elementsEqual(originalCards, by: { $0 === $1 })
          else { throw BundleFailure("\(operation) displaced viewport: \(rect) in \(clip.bounds), shift \(deleteShift)") }
        }
      }
      let key = forward ? "\u{f728}" : "\u{7f}"
      window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
        isARepeat: false, keyCode: forward ? 117 : 51)!)
      try checkViewport("Delete")
      let after = s.document
      guard documentSelection == nil, after.children.count == expectedCount, after != before,
        focused?.nodePath == [expectedCount - 1], focused?.string == ""
      else {
        throw BundleFailure("Delete forward=\(forward), expected \(expectedCount) blocks, got \(after.children.count), "
          + "focus \(focused?.nodePath ?? []), length \(focused?.string.utf16.count ?? -1), range \(documentSelection != nil)")
      }
      s.undo.undo()
      try checkViewport("Undo deletion")
      guard s.document == before, documentSelection == range else { throw BundleFailure("Lost selection on undo") }
      s.undo.redo()
      try checkViewport("Redo deletion")
      guard s.document == after, documentSelection == nil else { throw BundleFailure("Incorrect redo") }
    }
    guard let line = focused else { throw BundleFailure("Missing last paragraph") }
    line.insertText("尾行中文", replacementRange: line.selectedRange())
    pump(0.2)
    let entries = DocumentModel.textBlocks(in: s.document)
    let end = entries[entries.count - 1]
    // Drag backwards over only the text, then forwards over a whole paragraph including its break.
    try checkDeletion(DocumentSelection(anchor: end.start + end.length, head: end.start),
      forward: false, expectedCount: last + 9)
    try checkDeletion(DocumentSelection(anchor: entries[entries.count - 2].start, head: end.start),
      forward: true, expectedCount: last + 8)
    pump(0.8)
    guard !s.dirty, automaticSaveJobs.isEmpty, s.store.manifest["externalMarker"].bool,
      s.store.manifest["revision"].int > nextRevision.int,
      try BundleStore(url: target).originalDocument == s.document
    else { throw BundleFailure("Stale save after Return") }
    print("PASS bottom Return, media retained, equivalent rewrite, automatic saves and reopen. Max shift", maxShift)
    print("PASS bottom selection deletion, undo and redo. Max shift", deleteShift)
  }
}
