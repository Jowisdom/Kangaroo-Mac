import AppKit
import KangarooCore

extension NativeApp {
  // Each stage is launched in its own process by scripts/attachment-sync-check.js.
  // No direct refresh or manual save: exercise the watcher and real debounce timer.
  func attachmentSyncChecks(_ session: Session) throws {
    guard session.store.manifest["documentId"].string == "attachment-sync-check",
      let stage = ProcessInfo.processInfo.environment["KANGAROO_SYNC_STAGE"] else {
      throw BundleFailure("Expected an isolated attachment test bundle")
    }
    let root = session.store.url
    let fm = FileManager.default
    func file(_ name: String) -> URL { root.appendingPathComponent("attachments/" + name) }
    func check(_ ok: Bool, _ message: String) throws {
      if !ok { throw BundleFailure("\(stage): \(message)") }
    }
    if attachmentPane.superview == nil { toggleAttachmentPane() }
    switch stage {
    case "editor":
      guard let card = mediaViews.first else { throw BundleFailure("Missing attachment card") }
      selectMedia(card.path)
      card.renameFile()
      guard let editor = attachmentNameEditor else { throw BundleFailure("No inline editor") }
      editor.field.stringValue = "编辑 #%.txt"
      editor.submit()
    case "watch":
      try fm.moveItem(at: file("重启.txt"), to: file("实时.txt"))
      try Data("replacement".utf8).write(to: file("重启.txt"))
    case "tab":
      let other = try Session.untitled()
      sessions.append(other)
      activateSession(other)
      try fm.moveItem(at: file("实时.txt"), to: file("切回.txt"))
      activateSession(session)
      sessions.removeLast()
      other.removeUntitledBackingStore()
    case "stale-cleanup":
      let previous = MediaFileState(file("重启.txt"))
      guard let previous else { throw BundleFailure("Missing orphan") }
      try Data("changed".utf8).write(to: file("重启.txt"), options: .atomic)
      let path = "attachments/重启.txt"
      try trashUnreferencedAttachments([path], session: session, expected: [path: previous])
      try check(try Data(contentsOf: file("重启.txt")) == Data("changed".utf8), "stale cleanup selection")
    case "ambiguous":
      let contents = AttachmentSidebarContents(session)
      try check(contents.missing.count == 2, "ambiguous files cannot be selected automatically")
      var refused = false
      do { try trashUnreferencedAttachments(contents.unreferenced.map(\.path), session: session) }
      catch is BundleFailure { refused = true }
      try check(refused && fm.fileExists(atPath: file("候选一.txt").path)
        && fm.fileExists(atPath: file("候选二.txt").path), "cleanup must protect all candidates")
      print("PASS ambiguous links and cleanup")
      return
    default: break
    }
    guard let expected = ProcessInfo.processInfo.environment["KANGAROO_SYNC_PATHS"] else {
      throw BundleFailure("Missing expected paths")
    }
    let paths = expected.components(separatedBy: "|").map { "attachments/" + $0 }
    let deadline = Date().addingTimeInterval(6)
    while Date() < deadline {
      if !session.dirty && automaticSaveJobs.isEmpty &&
        mediaViews.compactMap(\.attachmentPath) == paths { break }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    let disk = try BundleStore(url: root)
    try check(!session.dirty && session.document == disk.originalDocument, "automatic save")
    try check(mediaViews.compactMap(\.attachmentPath) == paths, "editor paths")
    try check(attachmentRows.compactMap(\.entry).filter { $0.nodePath != nil }.map(\.path) == paths,
      "sidebar paths")
    try check(AttachmentSidebarContents(session).missing.isEmpty, "missing attachments")
    for (view, path) in zip(mediaViews, paths) {
      try check(view.fileState != nil && view.matchesFile(in: root), "file identity \(path)")
    }
    print("PASS attachment sync \(stage)")
  }
}
