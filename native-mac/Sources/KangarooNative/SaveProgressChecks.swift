import AppKit
import KangarooCore

extension NativeApp {
  func saveProgressChecks() throws {
    guard NativeRuntime.checking else { throw BundleFailure("Isolated save checks only") }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Kangaroo-Worker-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func check(_ test: @autoclosure () throws -> Bool, _ reason: String) throws {
      guard try test() else { throw BundleFailure("Save worker: " + reason) }
    }
    let store = try BundleStore.create(at: root.appendingPathComponent("照片.kangaroo"))
    let note = JSONValue.object(["type": .string("doc"), "content": .array([.paragraph("中文 🦘")])])
    try store.save(note)
    let file = store.url.appendingPathComponent("attachments/会议录像.bin")
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let payload = Data(repeating: 65, count: 16 * 1024 * 1024)
    try payload.write(to: file)
    let other = try BundleStore.create(at: root.appendingPathComponent("已有笔记.kangaroo"))
    let original = try BundleDestination.inspect(store.url)
    let baseline = try BundleDestination.inspect(other.url)
    let job = ManualSaveWork(cancellable: true)
    var heartbeats = 0, captured = false
    let timer = Timer(timeInterval: 0.035, repeats: true) { _ in
      heartbeats += 1
      if heartbeats >= 9, !captured, let panel = NSApp.modalWindow, panel.alphaValue > 0, let view = panel.contentView {
        try? self.mediaScreenshot(view, path: "/private/tmp/kangaroo-native-save-progress.png")
        captured = true
        job.cancel()
      }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer { timer.invalidate() }
    do {
      _ = try job.run(name: other.url.lastPathComponent, owner: window) { token in
        guard !Thread.isMainThread else { throw BundleFailure("Copy ran on UI thread") }
        return try store.saveAs(note, to: other.url, replacing: baseline, checkpoint: { phase in
          if phase == "verify" { Thread.sleep(forTimeInterval: 0.75) }
          try token.checkpoint(phase)
        })
      }
      throw BundleFailure("Cancelled operation published")
    } catch let error as CocoaError where error.code == .userCancelled {}
    timer.invalidate()
    try check(captured && heartbeats >= 9 && NSApp.modalWindow == nil, "main run loop and cancellation")
    try check(try BundleDestination.inspect(other.url) == baseline && BundleDestination.inspect(store.url) == original,
      "cancel changed original or target")
    try check(try !fm.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".kangaroo-save-as-") }),
      "orphan staging")
    let target = root.appendingPathComponent("导出副本.kangaroo")
    let copy = try ManualSaveWork(cancellable: true).run(name: target.lastPathComponent, owner: window) { token in
      try store.saveAs(note, to: target, checkpoint: token.checkpoint)
    }
    try check(try Data(contentsOf: copy.url.appendingPathComponent("attachments/会议录像.bin")) == payload,
      "attachment bytes")
    try check(try BundleDestination.inspect(store.url) == original, "copy touched source")
    let pending = try PublishedNote(copy, retiringDraft: true)
    _ = try pending.accept()
    let nested = copy.url.appendingPathComponent("attachments/会议录像.bin")
    try Data("外部替换".utf8).write(to: nested)
    do {
      _ = try pending.accept()
      throw BundleFailure("Save As accepted a replaced sidebar file")
    } catch is BundleFileConflict {}
    try payload.write(to: nested)
    let moved = try PublishedNote(copy, retiringDraft: true)
    let movedURL = root.appendingPathComponent("同步移动.kangaroo")
    try fm.moveItem(at: copy.url, to: movedURL)
    do {
      _ = try moved.accept()
      throw BundleFailure("Save As accepted a moved publication")
    } catch is BundleFileConflict {}
    try fm.moveItem(at: movedURL, to: copy.url)
    // A malformed scratch package is not a reason to discard sidebar-only
    // files. Even an explicit partial-copy confirmation must not retire it.
    let recent = sessions, originalIndex = activeIndex
    let first = try Session.untitled(), second = try Session.untitled()
    defer {
      sessions = recent; activeIndex = originalIndex
      first.removeUntitledBackingStore(); second.removeUntitledBackingStore()
      render()
    }
    first.document = note
    second.document = note
    sessions = [first, second]; activeIndex = 0; render()
    let cancelled = try prepareToClose([first, second]) { item in
      if item === second { first.document = .object(["type": .string("doc"), "content": .array([.paragraph("晚到的修改")])]) }
      return .discard
    }
    try check(!cancelled && first.dirty, "later edits invalidate earlier close approval")
    let sidebar = first.store.url.appendingPathComponent("attachments/本地资料.txt")
    try fm.createDirectory(at: sidebar.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("副本".utf8).write(to: sidebar)
    try Data("bad manifest".utf8).write(to: first.store.url.appendingPathComponent("manifest.json"))
    let incomplete = root.appendingPathComponent("不能覆盖.kangaroo")
    do {
      _ = try saveChosenDestination(first, NativeSaveDestination(url: incomplete), confirmRecovery: { true })
      throw BundleFailure("Unexpected partial save")
    } catch {
      try check(first.isUntitled && fm.fileExists(atPath: sidebar.path) && !fm.fileExists(atPath: incomplete.path),
        "failed partial copy must keep sidebar files")
    }
    first.automaticSaveError = "Late write"
    first.preservedConflictURL = copy.url
    first.saveConflict = true
    refreshTitle()
    try check(!revealConflictButton.isHidden && revealConflictButton.toolTip == copy.url.path,
      "reveal retained sibling on late swap")
    first.automaticSaveError = nil
    refreshTitle()
    try check(revealConflictButton.isHidden && first.preservedConflictURL == nil,
      "clear the retained-copy action on success")
    print("PASS Save worker: 16 MiB attachment, responsive modal UI, cancelled replacement, staging cleanup and intact copy.")
  }
}
