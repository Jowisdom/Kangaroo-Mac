import AppKit
import Darwin
import KangarooCore

/// A private scratch bundle holds files created in the sidebar. Checkpoints
/// live beside it, never in the bundle copied by Save As. Checkpointing must
/// not advance the editor's clean baseline or turn a draft into a saved file.
final class DraftRecovery {
  static var defaultRoot: URL? {
    guard !NativeRuntime.checking else { return nil }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.wisdom.kangaroo.native-preview/Drafts", isDirectory: true)
  }

  // A save panel may return a path that does not exist yet. Resolve its
  // parent separately so a symlink into another process's draft cannot
  // become a permanent destination and disappear on that draft's next save.
  static func contains(_ url: URL, in root: URL?) -> Bool {
    guard let root else { return false }
    let base = root.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    func inside(_ location: URL) -> Bool {
      let path = location.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
      return path == base || path.hasPrefix(base + "/")
    }
    let candidate = url.standardizedFileURL
    return inside(candidate) || inside(candidate.deletingLastPathComponent())
  }

  struct Checkpoint: Codable {
    let version: Int
    let revision: Int
    let document: JSONValue
    let files: [String: String]
    let directories: Set<String>
    let origin: Origin?
  }

  /// A recovery record must never instruct launch to open a filesystem path.
  /// Match only already-open, clean tabs. Retain a display name for the user.
  struct Origin: Codable, Equatable {
    let name: String
    let pathHash: String
    let markdown: Bool
    init(_ store: BundleStore) {
      name = store.url.lastPathComponent
      pathHash = BundleStore.hash(Data(store.url.standardizedFileURL.path.utf8))
      markdown = store.isMarkdownFile
    }
  }

  let directory: URL
  private let lock: Int32
  private let writer = DispatchQueue(label: "com.wisdom.kangaroo.draft", qos: .utility)
  private var cachedFiles = [String: (data: Data, digest: String)]() // writer only
  private var timer: Timer?
  private(set) var writing = false
  private var pending = false
  private(set) var restored = false
  private(set) var origin: Origin?
  private(set) var error: String?
  var notice: String? {
    let english = NativeLanguage.current == "en"
    if let error {
      return english ? "Draft backup failed. Save with ⌘S. \(error)" : "草稿备份失败，请用 ⌘S 保存。\(error)"
    }
    guard restored else { return nil }
    if let origin {
      return english
        ? "Recovered edits to “\(origin.name)” in a separate draft. Files stored only in the original were not copied. Press ⌘S to save a copy."
        : "“\(origin.name)”的未保存修改已恢复为独立草稿。仅在原文档中的附件未复制。按 ⌘S 保存副本。"
    }
    return english ? "Recovered draft. Press ⌘S to save." : "已恢复上次的草稿，按 ⌘S 保存。"
  }

  private init?(directory: URL, create: Bool) throws {
    self.directory = directory
    let info = try FileManager.default.attributesOfItem(atPath: directory.path)
    guard info[.type] as? FileAttributeType == .typeDirectory,
      (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
      let permissions = info[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0
    else { throw BundleFailure("草稿目录不属于当前用户或权限不安全。") }
    let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK
    let file = directory.appendingPathComponent(".owner")
    let fd = open(file.path, flags | (create ? O_CREAT | O_EXCL : 0), 0o600)
    if fd < 0 {
      if !create && (errno == EWOULDBLOCK || errno == ENOENT) { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    lock = fd
  }

  deinit { close(lock) }

  static func create(in root: URL) throws -> DraftRecovery {
    let manager = FileManager.default
    let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: permissions)
    let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: permissions)
    do {
      guard let draft = try DraftRecovery(directory: directory, create: true) else {
        throw BundleFailure("无法创建草稿。")
      }
      return draft
    } catch {
      try? manager.removeItem(at: directory)
      throw error
    }
  }

  // Keep one timer per draft. Continuous typing can't postpone it indefinitely.
  func schedule(_ session: Session, in app: NativeApp) {
    pending = true
    guard timer == nil, !writing else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) {
      [weak app, weak session, weak self] _ in
      guard let session, let app else { return }
      self?.flush(session, in: app)
    }
  }

  func flush(_ session: Session, in app: NativeApp) {
    timer?.invalidate()
    timer = nil
    guard pending, !writing, session.draftRecovery === self else { return }
    pending = false
    writing = true
    // During an IME replacement the editor may have temporarily removed a
    // multi-block selection. Snapshot the committed text until composition ends.
    let document = app.pendingComposition.flatMap { $0.session === session ? $0.original : nil }
      ?? session.document
    let assets = session.saveConflict
      ? AssetTree(files: session.stagedAssets, directories: session.stagedDirectories) : session.stagedTree
    // Published notes have no private bundle until actually recovered. Their
    // checkpoint revision belongs to the empty scratch bundle made on reopen.
    if !session.isUntitled { origin = Origin(session.store) }
    let source = origin
    let revision = session.isUntitled ? session.store.manifest["revision"].int : 0
    writer.async { [self, weak session, weak app] in
      let result = Result { try write(document, revision: revision, assets: assets, origin: source) }
      DispatchQueue.main.async { [self] in
        writing = false
        guard let session, session.draftRecovery === self, let app else { return }
        let oldError = error
        switch result {
        case .success: error = nil
        case .failure(let failure): error = failure.localizedDescription
        }
        if error != oldError, app.current === session { app.refreshTitle() }
        if pending { flush(session, in: app) }
      }
    }
  }

  func discard() {
    pending = false
    timer?.invalidate()
    timer = nil
    // Remove it from the recovery namespace before deleting files. Even a
    // writer in the middle of replacing draft.json cannot recreate the parent.
    let manager = FileManager.default
    let retired = directory.deletingLastPathComponent().appendingPathComponent(".closed-" + directory.lastPathComponent)
    if (try? manager.moveItem(at: directory, to: retired)) != nil {
      try? removeRetiredFiles(in: retired)
    } else {
      try? manager.removeItem(at: directory)
      if writing { writer.async { [self] in try? manager.removeItem(at: directory) } }
    }
  }

  // Delete the lock last so an interruption leaves a recognizable, lockable
  // record for the next launch. Leave unexpected files alone.
  private func removeRetiredFiles(in folder: URL) throws {
    let manager = FileManager.default
    let names = try manager.contentsOfDirectory(atPath: folder.path)
    for name in names {
      let isBlob = name.hasSuffix(".blob") && name.utf8.count == 69 && name.dropLast(5).allSatisfy(\.isHexDigit)
      if name == "未命名.kangaroo" || name == "draft.json" || isBlob || Self.isPendingFile(name) {
        try manager.removeItem(at: folder.appendingPathComponent(name))
      }
    }
    if try manager.contentsOfDirectory(atPath: folder.path) == [".owner"] {
      try manager.removeItem(at: folder.appendingPathComponent(".owner"))
      _ = rmdir(folder.path)
    }
  }

  private static func isPendingFile(_ name: String) -> Bool {
    name.hasPrefix(".pending-") && UUID(uuidString: String(name.dropFirst(9))) != nil
  }

  /// Publish a fully flushed file without creating its parent. Discard can
  /// concurrently retire the directory, and a late writer must not revive it.
  private func publish(_ bytes: Data, at target: URL) throws {
    let temp = directory.appendingPathComponent(".pending-" + UUID().uuidString)
    try bytes.write(to: temp, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: temp) }
    let handle = try FileHandle(forWritingTo: temp)
    defer { try? handle.close() }
    try handle.synchronize()
    guard rename(temp.path, target.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  private func write(_ document: JSONValue, revision: Int, assets staged: AssetTree, origin: Origin?) throws {
    // Unreferenced sidebar files already live in the scratch bundle. Omit
    // attachment bytes retained only for undo in the editing session.
    let assets = staged.files.isEmpty && staged.directories.isEmpty ? staged :
      try staged.selecting(DocumentAssets.references(in: document.children, allowExternal: origin?.markdown == true))
    var files = [String: (data: Data, digest: String)]()
    // Publish immutable bytes before replacing the index. No writer creates
    // directories, so a late write cannot resurrect a closed or saved draft.
    for (path, bytes) in assets.files {
      if let old = cachedFiles[path], old.data == bytes {
        files[path] = old
        continue
      }
      let digest = BundleStore.hash(bytes)
      let url = try BundleStore.safeURL(digest + ".blob", in: directory)
      try publish(bytes, at: url)
      files[path] = (bytes, digest)
    }
    let state = Checkpoint(version: origin == nil ? 1 : 2, revision: revision, document: document,
      files: files.mapValues(\.digest), directories: assets.directories, origin: origin)
    try publish(JSONEncoder().encode(state), at: directory.appendingPathComponent("draft.json"))
    let descriptor = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC)
    if descriptor >= 0 {
      _ = fsync(descriptor)
      Darwin.close(descriptor)
    }
    let retained = Set(state.files.values)
    for old in cachedFiles.values where !retained.contains(old.digest) {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(old.digest + ".blob"))
    }
    cachedFiles = files
  }

  private func reopen(existing: [Session]) throws -> Session? {
    let manager = FileManager.default
    // The owner lock excludes any live writer. Only an interrupted temp file
    // can have this name, never the last committed checkpoint or blob.
    for name in try manager.contentsOfDirectory(atPath: directory.path) where Self.isPendingFile(name) {
      let pending = try BundleStore.safeURL(name, in: directory)
      if try manager.attributesOfItem(atPath: pending.path)[.type] as? FileAttributeType == .typeRegular {
        try? manager.removeItem(at: pending)
      }
    }
    let bundle = try BundleStore.safeURL("未命名.kangaroo", in: directory)
    let index = try BundleStore.safeURL("draft.json", in: directory)
    let checkpoint = manager.fileExists(atPath: index.path)
      ? try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: index)) : nil
    if let state = checkpoint {
      guard state.version == (state.origin == nil ? 1 : 2), state.revision >= 0 else {
        throw BundleFailure("草稿版本不受支持。")
      }
      origin = state.origin
    }
    if !manager.fileExists(atPath: bundle.path) {
      if checkpoint == nil, try manager.contentsOfDirectory(atPath: directory.path) == [".owner"] {
        discard()
        return nil
      }
      guard let origin, let state = checkpoint, state.revision == 0 else {
        throw BundleFailure("草稿的文档包不存在。")
      }
      // A kill between publishing the note and retiring its checkpoint may
      // leave an exact duplicate. Never drop backup-only files or directories.
      if state.files.isEmpty && state.directories.isEmpty && existing.contains(where: {
        !$0.isUntitled && $0.store.warning == nil && !$0.dirty && Origin($0.store) == origin
          && $0.document == state.document
      }) {
        discard()
        return nil
      }
      _ = try BundleStore.create(at: bundle)
    }
    let store = try BundleStore(url: bundle)
    if let warning = store.warning { throw BundleFailure(warning) }
    let session = Session(store)
    let revision = store.manifest["revision"].int
    if let state = checkpoint, state.revision > revision {
      throw BundleFailure("草稿版本与文档不一致。")
    }
    // A disk attachment rename commits the current document and all referenced
    // assets together. An older checkpoint still points at the previous names.
    if let state = checkpoint, state.revision == revision {
      guard state.document.type == "doc", case .array = state.document["content"] else {
        throw BundleFailure("草稿格式无效。")
      }
      try DocumentModel.validate(state.document)
      var assets = AssetTree(directories: state.directories)
      for (path, digest) in state.files {
        guard digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit) else {
          throw BundleFailure("草稿附件校验信息无效。")
        }
        let file = try BundleStore.safeURL(digest + ".blob", in: directory)
        let bytes = try Data(contentsOf: file)
        guard BundleStore.hash(bytes) == digest else { throw BundleFailure("草稿附件不完整。") }
        assets.files[path] = bytes
        cachedFiles[path] = (bytes, digest)
      }
      try assets.validate()
      session.stagedAssets = assets.files
      session.stagedDirectories = assets.directories
      session.document = state.document
      session.editorSelection = EditorSelection.initial(in: state.document)
    }
    session.hasDraftAttachments = !AttachmentSidebarContents(session).unreferenced.isEmpty
    guard origin != nil || session.document != .emptyDocument || session.hasDraftAttachments else {
      // An interrupted, never-edited tab has no user content to reopen.
      if try manager.contentsOfDirectory(atPath: bundle.appendingPathComponent("attachments").path).isEmpty,
        try manager.contentsOfDirectory(atPath: directory.path).allSatisfy({ [".owner", "未命名.kangaroo", "draft.json"].contains($0) }) {
        try manager.removeItem(at: directory)
      }
      return nil
    }
    // Assign ownership last. An unreadable checkpoint must survive a failed open.
    session.untitledDirectory = directory
    session.draftRecovery = self
    restored = true
    return session
  }

  static func recover(in root: URL, existing: [Session] = []) -> (sessions: [Session], failures: Int) {
    let manager = FileManager.default
    guard manager.fileExists(atPath: root.path) else { return ([], 0) }
    var sessions = [Session]()
    var failures = 0
    do {
      for name in try manager.contentsOfDirectory(atPath: root.path).sorted() {
        if name.hasPrefix(".closed-"), UUID(uuidString: String(name.dropFirst(8))) != nil {
          if let directory = try? BundleStore.safeURL(name, in: root),
            let retired = try? DraftRecovery(directory: directory, create: false) {
            try? retired.removeRetiredFiles(in: directory)
          }
          continue
        }
        guard UUID(uuidString: name) != nil else { continue }
        do {
          let directory = try BundleStore.safeURL(name, in: root)
          guard let draft = try DraftRecovery(directory: directory, create: false) else { continue }
          if let session = try draft.reopen(existing: existing) { sessions.append(session) }
        } catch { failures += 1 }
      }
    } catch { failures += 1 }
    return (sessions, failures)
  }
}

extension Session {
  var draftNotice: String? {
    if let failure = draftCreationError {
      return NativeLanguage.current == "en"
        ? "Could not back up changes. Press ⌘S to save. \(failure)"
        : "无法备份修改，请用 ⌘S 保存。\(failure)"
    }
    return draftRecovery?.notice
  }

  func discardSavedCheckpoint() {
    guard !isUntitled else { return }
    draftCreationTimer?.invalidate()
    draftCreationTimer = nil
    draftCreationError = nil
    draftRecovery?.discard()
    draftRecovery = nil
  }
}

extension NativeApp {
  func hasCommittedDraftEdits(_ session: Session) -> Bool {
    if let pendingComposition, pendingComposition.session === session {
      return session.isDirty(pendingComposition.original)
    }
    return session.dirty
  }

  // Start the private backup independently of the in-place autosave debounce.
  // Do no file I/O in the typing callback, and create nothing for short edits
  // already committed by the time the timer fires.
  func scheduleDraftCheckpoint(_ session: Session) {
    guard draftRecoveryRoot != nil, !terminationApproved, session.store.warning == nil else { return }
    if !session.isUntitled && !hasCommittedDraftEdits(session) && automaticSaveJobs[session.tabID] == nil {
      session.discardSavedCheckpoint()
      return
    }
    if let draft = session.draftRecovery {
      draft.schedule(session, in: self)
    } else if !session.isUntitled && session.draftCreationTimer == nil {
      session.draftCreationTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) {
        [weak self, weak session] _ in
        if let session { self?.flushDraftCheckpoint(session) }
      }
    }
  }

  func flushDraftCheckpoint(_ session: Session) {
    if let timer = session.draftCreationTimer {
      timer.invalidate()
      session.draftCreationTimer = nil
      guard let root = draftRecoveryRoot, !session.isUntitled, !terminationApproved,
        sessions.contains(where: { $0 === session }) else { return }
      do {
        let draft = try DraftRecovery.create(in: root)
        session.draftRecovery = draft
        draft.schedule(session, in: self)
        if session.draftCreationError != nil {
          session.draftCreationError = nil
          if current === session { refreshTitle() }
        }
      } catch {
        session.draftCreationError = error.localizedDescription
        if current === session { refreshTitle() }
        return
      }
    }
    session.draftRecovery?.flush(session, in: self)
  }

  func requireOutsideDrafts(_ url: URL) throws {
    guard !DraftRecovery.contains(url, in: draftRecoveryRoot) else {
      throw BundleFailure(NativeLanguage.current == "en"
        ? "Choose a location outside the private draft folder." : "请选择应用草稿目录之外的位置。")
    }
  }

  func restoreInterruptedDrafts() {
    guard let root = draftRecoveryRoot else { return }
    let result = DraftRecovery.recover(in: root, existing: sessions)
    if !result.sessions.isEmpty {
      let previous = current
      captureTabState()
      result.sessions.forEach(appendDraft)
      activeIndex = sessions.count - 1
      render(switchingFrom: previous)
      restoreTabState()
    }
    if result.failures > 0 {
      let alert = NSAlert()
      let english = NativeLanguage.current == "en"
      alert.messageText = english ? "Some drafts could not be restored" : "部分草稿无法恢复"
      alert.informativeText = english
        ? "Kept \(result.failures) unreadable drafts in \(root.path)."
        : "已保留 \(result.failures) 份无法读取的草稿。位置为 \(root.path)"
      alert.addButton(withTitle: english ? "OK" : "好")
      alert.addButton(withTitle: english ? "Show in Finder" : "在访达中显示")
      alert.beginSheetModal(for: window) { response in
        if response == .alertSecondButtonReturn { NSWorkspace.shared.open(root) }
      }
    }
  }

  func applicationWillResignActive(_ notification: Notification) {
    if let session = current { flushDraftCheckpoint(session) }
  }
}
