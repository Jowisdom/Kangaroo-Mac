import AppKit
import KangarooCore

extension NativeApp {
  // Time AppKit edits through layout. Keep timing diagnostic, and assert the
  // resulting model and selection separately so slower test hosts stay usable.
  func editorPerformanceChecks() throws {
    guard let session = current else { throw BundleFailure("Missing editor session") }
    func measure(_ label: String, count: Int = 7, _ action: (Int) throws -> Void) rethrows {
      var times: [Double] = []
      for i in 0..<count {
        try autoreleasepool {
          let start = CACurrentMediaTime()
          try action(i)
          window.contentView?.layoutSubtreeIfNeeded()
          times.append((CACurrentMediaTime() - start) * 1000)
        }
      }
      if count > 10 { print("Frame times (ms)", times.map { Int($0) }) }
      print("PERF \(label) median=\(times.sorted()[count / 2]) max=\(times.max()!) ms")
    }
    for size in [120, 2400] {
      session.undo.removeAllActions()
      let nodes = (0..<size).map { JSONValue.paragraph("第\($0)段 记录今天的工作内容和下一步计划 😀") }
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      render()
      scrollDocument(to: 0)
      refreshViewport()
      let index = size * 3 / 4
      let caret = EditorSelection(path: [index], range: NSRange(location: 3, length: 0))
      restoreSelection(caret)
      refreshViewport()
      guard let text = focused, text.nodePath == [index] else { throw BundleFailure("Missing paragraph") }
      measure("\(size) toolbar") { _ in refreshFormatTools() }
      measure("\(size) typing") { _ in
        text.insertText("字", replacementRange: NSRange(location: NSNotFound, length: 0))
      }
      guard session.document.node(at: [index]).children.first?["text"].string == text.string,
        text.string.contains("字字字字字字字") else { throw BundleFailure("Typing did not reach the document") }
      measure("\(size) selection") { i in
        text.setSelectedRange(NSRange(location: 1, length: i + 1))
        refreshFormatTools()
      }
      restoreSelection(caret)
      let typed = session.document
      let neighbor = textViews.first { $0.nodePath == [index + 1] }
      try measure("\(size) return", count: 3) { _ in
        guard let line = focused, splitBlock(line) else { throw BundleFailure("Split failed") }
      }
      guard session.document.children.count == size + 3, neighbor?.nodePath == [index + 4],
        neighbor?.window === window else { throw BundleFailure("Lost paragraph or rebuilt adjacent lines") }
      let split = session.document
      for _ in 0..<3 { session.undo.undo() }
      guard session.document == typed, focused?.nodePath == [index], neighbor?.nodePath == [index + 1]
      else { throw BundleFailure("Split undo lost text, focus or neighbor") }
      for _ in 0..<3 { session.undo.redo() }
      guard session.document == split, let line = focused, joinBlock(line, backward: true),
        session.document.children.count == size + 2 else { throw BundleFailure("Redo or join failed") }
      if size > 256 {
        scrollDocument(to: 0)
        refreshViewport()
        measure("\(size) scroll", count: 35) { i in
          scrollDocument(to: CGFloat(i + 1) * 96)
          refreshViewport()
        }
        guard textViews.count < 220, textViews.contains(where: { !$0.visibleRect.isEmpty }) else {
          throw BundleFailure("Missing or unbounded viewport")
        }
        restoreSelection(caret)
        refreshViewport()
        for view in textViews {
          let node = session.document.node(at: view.nodePath)
          guard view.string == DocumentModel.plainText(node.children) else {
            throw BundleFailure("Recycled paragraph has a stale path")
          }
        }
      }
    }
    print("PASS native editor performance checks")
  }

  func largeDocumentChecks() throws {
    guard let session = current else { throw BundleFailure("Missing document") }
    let original = session.document
    let before = selection()
    let board = NSPasteboard.withUniqueName()
    defer {
      board.releaseGlobally()
      session.document = original
      session.undo.removeAllActions()
      render()
      restoreSelection(before)
    }
    func check(_ ok: @autoclosure () -> Bool, _ label: String) throws {
      if !ok() { throw BundleFailure("Large document: " + label) }
    }
    var nodes = (0..<2400).map { JSONValue.paragraph("段落 \($0) 中文🙂") }
    for i in stride(from: 0, to: nodes.count, by: 300) {
      nodes[i]["type"] = .string("heading")
      nodes[i]["attrs"]["level"] = .number(2)
    }
    nodes[990] = TableEditing.create(rows: 2, columns: 2)
    nodes[555] = .paragraph(String(repeating: "长行示例 ", count: 120))
    session.document = .object(["type": .string("doc"), "content": .array(nodes)])
    let baseline = session.document
    render()
    scrollDocument(to: 0)
    refreshViewport()
    try check(textViews.count < 200 && !paragraphPages.isEmpty && outline.headings.count == 8, "bounded initial views")
    try check(tableViews[[990]] != nil, "mixed content")
    restoreSelection(EditorSelection(path: [0], range: .init(location: 0, length: 0)))
    scrollDocument(to: .greatestFiniteMagnitude)
    refreshViewport()
    try check(textViews.contains { $0.nodePath == [2399] && !$0.visibleRect.isEmpty }, "scroll to last paragraph")
    try check(textViews.count < 200 && focused?.nodePath == [0], "focus preserved during recycling")
    jumpToOutlineHeading(outline.headings[4])
    refreshViewport()
    try check(focused?.nodePath == [1200] && focused?.visibleRect.isEmpty == false, "offscreen heading")
    let start = try DocumentModel.position(in: baseline, path: [1200], offset: 0)
    let end = try DocumentModel.position(in: baseline, path: [2020], offset: 0)
    applyDocumentSelection(.init(anchor: start, head: end))
    try check(copyDocumentSelection(to: board) && board.string(forType: .string)?.contains("段落 1789") == true,
      "copy includes unmounted blocks")
    try check(replaceDocumentSelection(with: "取代") && session.document.children.count == 1580, "replace across pages")
    session.undo.undo()
    try check(session.document == baseline, "undo restores full document")
    restoreSelection(EditorSelection(path: [23], range: .init(location: nodes[23].children[0]["text"].string.utf16.count, length: 0)))
    refreshViewport()
    guard let origin = focused else { throw BundleFailure("Missing page origin") }
    try check(moveAcrossDocument(origin, forward: true, extending: false) && focused?.nodePath == [24], "page boundary")
    try check(moveToDocumentBoundary(forward: true, extending: false) && focused?.nodePath == [2399], "end key")
    refreshViewport()
    try check(textViews.count < 200, "bounded views after navigation")
    let lastStart = try DocumentModel.position(in: baseline, path: [2399], offset: 0)
    let originY = editorScroll.contentView.bounds.minY
    let table = tableViews[[990]]
    applyDocumentSelection(.init(anchor: lastStart, head: lastStart + DocumentModel.contentSize(nodes[2399])))
    focused?.deleteBackward(nil)
    refreshViewport()
    try check(focused?.nodePath == [2399] && focused?.string == "" && tableViews[[990]] === table
      && abs(editorScroll.contentView.bounds.minY - originY) < 64, "delete on last mounted page")
    session.undo.undo()
    refreshViewport()
    try check(session.document == baseline && textViews.count < 200 && tableViews[[990]] === table
      && abs(editorScroll.contentView.bounds.minY - originY) < 64, "undo on last mounted page")
    print("PASS native large document: 2400 blocks, \(textViews.count) live text views, mixed table, scroll, outline, cross-page copy, replace, undo and keyboard")
  }
}
