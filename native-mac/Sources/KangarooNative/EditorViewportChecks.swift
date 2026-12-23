import AppKit
import KangarooCore

extension NativeApp {
  func editViewportChecks() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let session = Session(try BundleStore.create(at: directory.appendingPathComponent("Viewport.kangaroo")))
    let board = NSPasteboard.withUniqueName()
    let saved = sessions, index = activeIndex, auto = automaticSavingEnabled
    defer {
      board.releaseGlobally()
      session.undo.removeAllActions()
      sessions = saved
      activeIndex = index
      automaticSavingEnabled = auto
      try? FileManager.default.removeItem(at: directory)
    }
    automaticSavingEnabled = false
    sessions = [session]
    activeIndex = 0
    let clip = editorScroll.contentView
    if let panel = visibleDetailPanel { toggleDetailPanel(panel, persist: false) }
    let i = 583
    let files = session.store.url.appendingPathComponent("attachments")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    func layout() { window.contentView?.layoutSubtreeIfNeeded() }
    func settle() {
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      layout()
    }
    func top(_ path: [Int]) throws -> CGFloat {
      guard let view = textViews.first(where: { $0.nodePath == path }) else {
        throw BundleFailure("Missing row \(path)")
      }
      return view.convert(view.bounds, to: clip).minY - clip.bounds.minY
    }
    func load(_ nodes: [JSONValue], at path: [Int], wait: Bool = true) throws {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: path, range: .init(location: 2, length: 0)))
      layout()
      if wait { settle() }
      scrollDocument(to: clip.bounds.minY + (try top(path)) - min(320, clip.bounds.height / 2))
      refreshViewport()
      if wait { settle() }
    }
    // Compare an untouched row both immediately and after deferred layout.
    // Only the caret should advance when the new content still fits onscreen.
    func track(_ name: String, row: [Int]? = nil, _ action: () -> Void) throws {
      let row = row ?? [i - 1]
      let y = try top(row)
      let cards = mediaViews
      let start = CACurrentMediaTime()
      action()
      layout()
      let duration = (CACurrentMediaTime() - start) * 1000
      let immediate = try top(row) - y
      settle()
      let drift = try top(row) - y
      print("SHIFT", name, immediate, drift, "ms", Int(duration), "cards", cards.count)
      guard abs(immediate) < 1, abs(drift) < 1 else {
        throw BundleFailure("\(name) shifted by \(immediate), then \(drift)")
      }
      guard mediaViews.allSatisfy({ session.document.node(at: $0.path) == $0.node }),
        attachmentRows.allSatisfy({ row in
          guard let entry = row.entry, let path = entry.nodePath else { return true }
          return session.document.node(at: path)["attrs"]["href"].string == entry.path
        }) else { throw BundleFailure("Wrong attachment path after \(name)") }
    }
    var nodes = (0..<1080).map {
      JSONValue.paragraph("第\($0)行 " + String(repeating: "中英文 abcdefg ", count: $0 % 4 == 1 ? 25 : 1))
    }
    let paste = "第一行\n第二行\n第三行\n第四行"
    for mixed in [false, true] {
      if mixed {
        toggleDetailPanel(.attachment, persist: false)
        for n in stride(from: 0, to: nodes.count - 1, by: 10) {
          let file = "file\(n).txt"
          try Data(file.utf8).write(to: files.appendingPathComponent(file))
          nodes[n] = .object(["type": .string("kangarooAttachment"),
            "attrs": .object(["href": .string("attachments/" + file)])])
        }
      }
      try load(nodes, at: [i])
      let originalCards = mediaViews
      let original = session.document
      board.clearContents()
      board.setString(String(repeating: "需要自动换行的内容", count: 18), forType: .string)
      try track("Wrap") { _ = pasteDocument(from: board) }
      guard session.document != original else { throw BundleFailure("Missing wrapped paste") }
      try track("Undo wrap") { session.undo.undo() }
      board.clearContents()
      board.setString(paste, forType: .string)
      try track("Return") { focused?.insertNewline(nil) }
      guard focused?.nodePath == [i + 1] else { throw BundleFailure("Missing split") }
      try track("Backspace") { focused?.deleteBackward(nil) }
      try track("Paste") { _ = pasteDocument(from: board) }
      let pasted = session.document
      guard focused?.nodePath == [i + 3], pasted.children.count == nodes.count + 3 else {
        throw BundleFailure("Missing multiline paste")
      }
      try track("Undo paste") { session.undo.undo() }
      try track("Redo paste") { session.undo.redo() }
      let a = try DocumentModel.position(in: session.document, path: [i], offset: 1)
      let b = try DocumentModel.position(in: session.document, path: [i + 3], offset: 1)
      applyDocumentSelection(DocumentSelection(anchor: a, head: b))
      try track("Delete range") { _ = replaceDocumentSelection(with: "") }
      try track("Undo range") { session.undo.undo() }
      guard session.document == pasted, documentSelection == DocumentSelection(anchor: a, head: b),
        originalCards.elementsEqual(mediaViews, by: { $0 === $1 }) else {
        throw BundleFailure("Lost selection, pasted content or media views")
      }
      if mixed {
        guard let card = mediaViews.first(where: { $0.path == [593] }),
          attachmentRows.contains(where: { $0.entry?.nodePath == [593] }) else { throw BundleFailure("Missing shifted card") }
        card.onSelect?()
        guard selectedMediaPath == card.path else { throw BundleFailure("Stale card handler") }
      }
      var list = nodes
      let items = ["第一个项目", "第二个项目"].map {
        JSONValue.object(["type": .string("listItem"), "content": .array([.paragraph($0)])])
      }
      list[i] = .object(["type": .string("bulletList"), "content": .array(items)])
      try load(list, at: [i, 0, 0])
      try track("List Return", row: [i, 0, 0]) { focused?.insertNewline(nil) }
      guard focused?.nodePath == [i, 1, 0] else { throw BundleFailure("Missing list split") }
      try track("List undo", row: [i, 0, 0]) { session.undo.undo() }
      try track("List redo", row: [i, 0, 0]) { session.undo.redo() }
      try track("List backspace", row: [i, 0, 0]) { focused?.deleteBackward(nil) }
      if mixed { toggleDetailPanel(.attachment, persist: false) }
    }
    nodes[800] = .object(["type": .string("blockquote"), "content": .array([.paragraph("引用")])])
    try load(nodes, at: [i])
    try track("Fallback paste") { _ = pasteDocument(from: board) }
    try track("Fallback undo") { session.undo.undo() }
    try track("Fallback redo") { session.undo.redo() }
    try track("IME") {
      focused?.setMarkedText("ni", selectedRange: .init(location: 2, length: 0),
        replacementRange: .init(location: NSNotFound, length: 0))
    }
    guard pendingComposition != nil else { throw BundleFailure("Missing IME composition") }
    try track("Cancel IME") { _ = cancelComposition() }
    guard pendingComposition == nil, focused?.hasMarkedText() == false else { throw BundleFailure("IME not cancelled") }
    try Data("new".utf8).write(to: files.appendingPathComponent("file590.txt"), options: .atomic)
    try track("Disk refresh") { refreshAttachmentsFromDisk(session) }
    var box = CGRect(x: 0, y: 0, width: 800, height: 240)
    guard let pdf = CGContext(files.appendingPathComponent("wide.pdf") as CFURL, mediaBox: &box, nil) else {
      throw BundleFailure("Missing PDF context")
    }
    pdf.beginPDFPage(nil)
    pdf.fill(box)
    pdf.endPDFPage()
    pdf.closePDF()
    nodes[i - 1] = .object(["type": .string("kangarooPdf"), "attrs": .object([
      "href": .string("attachments/wide.pdf"), "width": .number(360)])])
    try load(nodes, at: [i], wait: false)
    guard let card = mediaViews.first(where: { $0.path == [i - 1] }) else { throw BundleFailure("Missing PDF") }
    try track("PDF", row: [i]) {
      card.loadPreviewIfNeeded()
      let deadline = Date().addingTimeInterval(5)
      while !card.thumbnailLoaded && Date() < deadline { settle() }
    }
    guard card.thumbnailLoaded, card.aspect > 3 else { throw BundleFailure("Missing PDF preview") }

    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 80,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let data = bitmap.representation(using: .png, properties: [:]) else { throw BundleFailure("Missing image") }
    try data.write(to: files.appendingPathComponent("wide.png"))
    nodes[i - 1] = .object(["type": .string("image"), "attrs": .object([
      "src": .string("attachments/wide.png")])])
    try load(nodes, at: [i], wait: false)
    guard let image = mediaViews.first(where: { $0.path == [i - 1] }) else { throw BundleFailure("Missing image card") }
    try track("Image", row: [i]) { image.loadPreviewIfNeeded() }
    guard image.thumbnailLoaded, image.aspect == 4 else { throw BundleFailure("Missing image preview") }
    let mounted = mediaViews
    board.clearContents()
    board.setData(data, forType: .png)
    try track("Paste image", row: [i]) { _ = pasteDocument(from: board) }
    guard let pasted = mediaViews.first(where: { $0.isImage && $0 !== image }), pasted.thumbnailLoaded else {
      throw BundleFailure("Missing inserted image")
    }
    selectMedia(pasted.path)
    try track("Remove image", row: [i]) { deleteMedia() }
    guard mounted.elementsEqual(mediaViews, by: { $0 === $1 }) else {
      throw BundleFailure("Image edit replaced existing previews")
    }
    print("PASS edit viewport")
  }
}
