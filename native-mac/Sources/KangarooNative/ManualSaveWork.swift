import AppKit
import KangarooCore

/// Capture identity *before* each background byte check. The sheet can take
/// time to dismiss. At handoff, check metadata only, including the individual
/// files inside a package (editing a child need not touch the directory).
struct SavedFileStates {
  private var stamps: [(URL, MediaFileState)] = []

  @discardableResult mutating func observe(_ url: URL) throws -> MediaFileState {
    guard let state = MediaFileState(url) else { throw ConflictFailure.stale }
    stamps.append((url, state))
    return state
  }

  mutating func observe(_ store: BundleStore) throws {
    try observe(store.url)
    if store.isMarkdownFile { return }
    let json = store.manifest["document"]["file"].string
    let text = store.manifest["markdown"]["file"].string
    for path in ["manifest.json", json.isEmpty ? "document.json" : json, text.isEmpty ? "text.md" : text] {
      try observe(BundleStore.safeURL(path, in: store.url))
    }
  }

  var unchanged: Bool { stamps.allSatisfy { MediaFileState($0.0) == $0.1 } }
}

/// Keep enough information to detect a change between a worker's return
/// and the UI accepting a Save As result. Neither the modal animation nor a
/// slow network mount should cause us to retire the only draft.
struct PublishedNote {
  let copy: BundleStore
  private let states: SavedFileStates

  init(_ store: BundleStore, retiringDraft: Bool) throws {
    var files = SavedFileStates()
    do {
      try files.observe(store)
      if retiringDraft && !store.isMarkdownFile {
        // Also track sidebar-only files, including those nested in folders.
        func capture(_ folder: URL) throws {
          for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            if try files.observe(item).directory { try capture(item) }
          }
        }
        try capture(store.url)
      }
      guard try store.readOnlyDiskVersion().sameDiskGeneration(as: store) else { throw ConflictFailure.stale }
    } catch {
      throw BundleFileConflict(file: store.url.lastPathComponent)
    }
    copy = store
    states = files
  }

  func accept() throws -> BundleStore {
    guard states.unchanged else { throw BundleFileConflict(file: copy.url.lastPathComponent) }
    return copy
  }
}

/// A copy can spend most of its time reading and checking attachments on a
/// remote volume. Only the detached snapshot and this token cross queues.
final class SaveWorkToken {
  private let lock = NSLock()
  private var cancelled = false
  private var stage: String
  private var copied = 0
  init(_ stage: String) { self.stage = stage }
  var state: (String, Int, Bool) {
    lock.lock(); defer { lock.unlock() }
    return (stage, copied, cancelled)
  }
  func cancel() {
    lock.lock(); defer { lock.unlock() }
    if stage != "commit" { cancelled = true }
  }
  func checkpoint(_ next: String) throws {
    lock.lock(); defer { lock.unlock() }
    if cancelled { throw CocoaError(.userCancelled) }
    if next.hasPrefix("copy:") {
      stage = "copy"
      copied += 1
    } else if !next.isEmpty { stage = next }
  }
}

private final class SaveWorkResult<Value> {
  private let lock = NSLock()
  private var result: Result<Value, Error>?
  func finish(_ result: Result<Value, Error>) {
    lock.lock(); self.result = result; lock.unlock()
  }
  var finished: Result<Value, Error>? {
    lock.lock(); defer { lock.unlock() }
    return result
  }
}

/// Save, Save As and a save during window close have a synchronous decision
/// point. Use an AppKit modal session while the worker runs. No semaphore or
/// main-queue completion is required. Keep a fast operation visually quiet.
final class ManualSaveWork: NSObject {
  private let token: SaveWorkToken
  private let english = NativeLanguage.current == "en"
  private let cancelButton = NSButton()
  private let detail = NSTextField(labelWithString: "")
  private let cancellable: Bool

  init(cancellable: Bool, inspecting: Bool = false) {
    self.cancellable = cancellable
    token = SaveWorkToken(inspecting ? "inspect" : "prepare")
    super.init()
  }

  @objc func cancel() { token.cancel(); refresh() }
  private func refresh() {
    let (stage, count, cancelled) = token.state
    cancelButton.isEnabled = !cancelled && stage != "commit"
    let message: String
    if cancelled { message = english ? "Cancelling safely…" : "正在安全取消…" }
    else {
      switch stage {
      case "inspect": message = english ? "Checking destination…" : "正在检查目标文件…"
      case "copy": message = english ? "Copying item \(count)…" : "正在复制第 \(count) 项…"
      case "verify", "publish": message = english ? "Verifying the copy…" : "正在校验副本…"
      case "commit": message = english ? "Finishing save…" : "正在完成保存…"
      default: message = english ? "Saving the note and its attachments…" : "正在保存笔记和附件…"
      }
    }
    if detail.stringValue != message { detail.stringValue = message }
  }

  func run<T>(name: String, owner: NSWindow, _ operation: @escaping (SaveWorkToken) throws -> T) throws -> T {
    precondition(Thread.isMainThread)
    let state = SaveWorkResult<T>()
    let token = self.token
    DispatchQueue.global(qos: .userInitiated).async {
      state.finish(Result { try operation(token) })
    }
    if let done = state.finished { return try done.get() }
    let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 408, height: 116),
      styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = english ? "Save Document" : "保存文档"
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    panel.alphaValue = 0
    panel.appearance = owner.appearance
    let nameField = NSTextField(labelWithString: name)
    nameField.font = .systemFont(ofSize: 15, weight: .semibold)
    nameField.lineBreakMode = .byTruncatingMiddle
    nameField.frame = NSRect(x: 22, y: 75, width: 365, height: 22)
    let bar = NSProgressIndicator(frame: NSRect(x: 22, y: 52, width: 364, height: 16))
    bar.isIndeterminate = true
    bar.controlSize = .small
    bar.startAnimation(nil)
    detail.frame = NSRect(x: 22, y: 18, width: cancellable ? 263 : 364, height: 22)
    detail.textColor = .secondaryLabelColor
    detail.font = .systemFont(ofSize: 13)
    cancelButton.frame = NSRect(x: 295, y: 10, width: 100, height: 34)
    cancelButton.title = english ? "Cancel" : "取消"
    cancelButton.bezelStyle = .rounded
    cancelButton.target = self
    cancelButton.action = #selector(cancel)
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.isHidden = !cancellable
    for view in [nameField, bar, detail, cancelButton] as [NSView] { panel.contentView?.addSubview(view) }
    panel.setFrameOrigin(.init(x: owner.frame.midX - panel.frame.width / 2, y: owner.frame.midY - panel.frame.height / 2))
    refresh()
    let start = ProcessInfo.processInfo.systemUptime
    let previous = NSApp.keyWindow
    let timer = Timer(timeInterval: 0.028, repeats: true) { _ in
      guard NSApp.modalWindow === panel else { return }
      if state.finished != nil { NSApp.stopModal(); return }
      if panel.alphaValue == 0 && ProcessInfo.processInfo.systemUptime - start >= 0.20 { panel.alphaValue = 1 }
      self.refresh()
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer {
      timer.invalidate()
      bar.stopAnimation(nil)
      panel.orderOut(nil)
      if previous?.isVisible == true { previous?.makeKey() }
    }
    while true {
      if let result = state.finished { return try result.get() }
      NSApp.runModal(for: panel)
    }
  }
}

extension NativeApp {
  /// Recovery and close flows share the same commit rules as Command-S.
  func writeNoteInPlace(_ session: Session) throws {
    let assets = session.stagedTree, document = session.document
    let source = session.store
    let snapshot = source.detachedSaveCopy()
    let workspace = self.workspace
    let observed = session.attachmentLocations.files
    let clean = !session.isUntitled && session.attachmentLocations.blocked.isEmpty
    let recycled = try ManualSaveWork(cancellable: false).run(name: session.title, owner: window) { _ in
      try snapshot.save(document, assets: assets.files, directories: assets.directories)
      return clean ? ManagedImages.recycle(in: snapshot, workspace: workspace, observed: observed) : [:]
    }
    guard session.store === source else { throw BundleFileConflict(file: source.url.lastPathComponent) }
    session.store = snapshot
    session.markAssetsCommitted(assets, document: document, rendered: current === session ? mediaViews : [])
    recordRecycledImages(recycled, session: session)
    session.automaticSaveError = nil
    if session.document == document { session.discardSavedCheckpoint() }
    else { scheduleDraftCheckpoint(session); scheduleAutomaticSave(session) }
    refreshTitle()
  }
}
