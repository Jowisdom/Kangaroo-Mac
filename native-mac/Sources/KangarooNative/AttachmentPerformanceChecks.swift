import AppKit
import KangarooCore

extension NativeApp {
  // Measure through the first display. Exclude app launch, fixture setup and warm-up delays.
  func measureAttachmentPerformance(_ url: URL) throws {
    func measure(_ label: String, _ action: () -> Void) {
      let start = CACurrentMediaTime()
      action()
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      print("TIME", label, (CACurrentMediaTime() - start) * 1000)
    }
    guard sessions.isEmpty else { throw BundleFailure("Expected a fresh window") }
    measure("open") { open(url) }
    guard let note = current, !mediaViews.isEmpty, note.store.warning == nil else {
      throw BundleFailure("Expected a note with attachments")
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    let paths = mediaViews.map(\.path)
    let original = note.document
    let other = try Session.untitled()
    defer { other.removeUntitledBackingStore() }
    sessions.append(other)
    for _ in 0..<3 {
      measure("away") { activateSession(other) }
      measure("back") { activateSession(note) }
      guard current === note, paths == mediaViews.map(\.path), note.document == original, !note.dirty else {
        throw BundleFailure("Attachment tab changed on activation")
      }
    }
    print("LIVE", textViews.count, "DEFERRED", mediaViews.filter(\.contentsDeferred).count)
    toggleDetailPanel(.attachment, persist: false)
    for _ in 0..<3 {
      activateSession(other)
      window.displayIfNeeded()
      measure("sidebar") { activateSession(note) }
    }
    for card in mediaViews {
      card.scrollToVisible(card.bounds)
      refreshViewport()
      window.displayIfNeeded()
      guard !card.contentsDeferred, card.bounds.height > 0 else {
        throw BundleFailure("Failed to load a card while scrolling")
      }
    }
    if let pdf = mediaViews.first(where: { $0.kind == "pdf" }) {
      selectMedia(pdf.path)
      activateSession(other)
      guard pdf.pdfSelectionRing?.superview == nil, pdf.resizeHandle.superview == nil else {
        throw BundleFailure("Parked PDF left overlays in the editor")
      }
      activateSession(note)
      guard selectedMediaPath == pdf.path, let restored = mediaViews.first(where: { $0.path == pdf.path }),
        restored.pdfSelectionRing?.superview === editorScroll.documentView,
        restored.resizeHandle.superview === editorScroll.documentView else {
        throw BundleFailure("Missing PDF overlay after activation")
      }
    }
    guard note.document == original && !note.dirty else { throw BundleFailure("Preview modified the note") }
    print("PASS attachment performance", paths.count)
  }

  func attachmentCacheChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let saved = sessions, index = activeIndex
    let detail = visibleDetailPanel
    if let detail { toggleDetailPanel(detail, persist: false) }
    defer {
      sessions = saved
      activeIndex = index
      render()
      if let panel = visibleDetailPanel { toggleDetailPanel(panel, persist: false) }
      if let detail { toggleDetailPanel(detail, persist: false) }
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ ok: @autoclosure () -> Bool, _ reason: String) throws {
      guard ok() else { throw BundleFailure("Attachment cache: " + reason) }
    }
    let store = try BundleStore.create(at: root.appendingPathComponent("Files.kangaroo"))
    var nodes = [JSONValue](), files = [String: Data]()
    for i in 0..<40 {
      let path = "attachments/test-\(i).txt"
      files[path] = Data([UInt8(i)])
      nodes.append(.paragraph("row \(i)"))
      nodes.append(.object(["type": .string("kangarooAttachment"),
        "attrs": .object(["href": .string(path), "id": .string("id-\(i)")])]))
    }
    nodes.append(.paragraph("end"))
    try store.save(.object(["type": .string("doc"), "content": .array(nodes)]), assets: files)
    let note = Session(store), other = Session(try BundleStore.create(at: root.appendingPathComponent("Other.kangaroo")))
    sessions = [note, other]
    activeIndex = 0
    render()
    restoreTabState()
    window.displayIfNeeded()
    guard let last = mediaViews.last, let url = last.url else { throw BundleFailure("Missing last file") }
    try check(attachmentRows.isEmpty && last.contentsDeferred && last.bounds.height == 68, "reserve offscreen row")
    scrollDocument(to: .greatestFiniteMagnitude)
    refreshViewport()
    window.displayIfNeeded()
    try check(!last.contentsDeferred && last.titleLabel.stringValue == "test-39.txt" && last.iconView.image != nil
      && last.openButton.isEnabled && last.bounds.height == 68, "scroll to deferred file")
    try check(textViews.contains { $0.nodePath == [80] && $0.string == "end" }, "mount mixed text")
    selectMedia(last.path)
    let y = editorScroll.contentView.bounds.minY
    activateSession(other)
    activateSession(note)
    try check(mediaViews.last === last && selectedMediaPath == last.path
      && abs(editorScroll.contentView.bounds.minY - y) < 1, "preserve selection, scroll and card")
    toggleDetailPanel(.attachment, persist: false)
    try check(attachmentRows.count == 40 && attachmentRows.last?.state == .on, "load real sidebar")
    let lastRow = attachmentRows.last
    activateSession(other)
    activateSession(note)
    try check(attachmentRows.last === lastRow && lastRow?.state == .on, "reuse unchanged rows")
    activateSession(other)
    try Data([9, 8, 7]).write(to: url, options: .atomic)
    activateSession(note)
    try check(mediaViews.last !== last && mediaViews.last?.fileState?.size == 3, "replace inactive file")
    toggleDetailPanel(.attachment, persist: false)
    try FileManager.default.removeItem(at: url)
    refreshAttachmentsFromDisk(note)
    try check(mediaViews.last?.openButton.isEnabled == false, "deleted file with sidebar closed")
    try Data([1]).write(to: url)
    refreshAttachmentsFromDisk(note)
    try check(mediaViews.last?.openButton.isEnabled == true && !note.dirty, "restore missing file")
    print("PASS attachment cache, viewport, file replacement and hidden sidebar")
  }
}
