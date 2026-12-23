import AppKit
import KangarooCore

extension NativeApp {
  func importEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("native-import-ui-" + UUID().uuidString)
    let source = root.appendingPathComponent("原生兼容.textbundle")
    try fm.createDirectory(
      at: source.appendingPathComponent("assets"), withIntermediateDirectories: true)
    defer {
      sessions = previous
      activeIndex = previousIndex
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw BundleFailure("Import editor: " + message) }
    }
    let picture = NSImage(size: NSSize(width: 180, height: 60), flipped: false) { rect in
      NSColor.systemTeal.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
      ("原生文件兼容" as NSString).draw(
        at: NSPoint(x: 18, y: 20),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white,
        ])
      return true
    }
    let png = NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(
      using: .png, properties: [:])!
    try png.write(to: source.appendingPathComponent("assets/example.png"))
    try Data("Native attachment".utf8).write(to: source.appendingPathComponent("assets/report.txt"))
    let markdown =
      "# 原生导入与现有文件兼容\n\n正文 **粗体**、*斜体* 与公式 $x^2+y^2$。\n\n- [ ] ## 待办标题\n- [x] 已完成任务\n\n| 功能 | 状态 |\n| :--- | ---: |\n| Markdown | 完成 |\n\n![原生预览](assets/example.png)\n\n[附件](assets/report.txt \"说明\")\n\n```swift\nlet native = true\n```"
    try Data(markdown.utf8).write(to: source.appendingPathComponent("text.md"))
    sessions = []
    activeIndex = 0
    open(source)
    try check(sessions.count == 1, "open TextBundle creates an active native session")
    let session = current!
    try check(
      session.store.url.pathExtension == "kangaroo" && session.store.url != source
        && !session.dirty, "new compatible bundle opens clean")
    try check(mediaViews.count == 1, "image displayed from copied resource")
    try check(
      textViews.contains { $0.string == "完成" && $0.alignment == .right },
      "legacy table align attribute rendered natively")
    let paragraph = textViews.first { $0.string.hasPrefix("正文") }!
    restoreSelection(
      EditorSelection(path: paragraph.nodePath, range: NSRange(location: 0, length: 2)))
    focused!.insertText("导入后编辑", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(session.dirty, "native editing marks imported document dirty")
    session.undo.undo()
    try check(!session.dirty, "undo returns to imported document")
    session.undo.redo()
    let target =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_IMPORT_FIXTURE"].map {
        URL(fileURLWithPath: $0)
      } ?? root.appendingPathComponent("导入验证.kangaroo")
    try saveCurrentDocumentAs(to: target)
    try check(
      try BundleStore(url: target).originalDocument == session.document,
      "edit and Save As preserve imported structure")
    try check(
      try String(contentsOf: source.appendingPathComponent("text.md"), encoding: .utf8) == markdown,
      "original Markdown is byte-for-byte unchanged")
    try check(
      try Data(contentsOf: source.appendingPathComponent("assets/example.png")) == png,
      "original image unchanged")
    let projection = try String(
      contentsOf: target.appendingPathComponent("text.md"), encoding: .utf8)
    try check(
      projection.contains("[附件](attachments/report.txt \"说明\")"),
      "saved editable link is not double-wrapped")
    try check(projection.contains("- [ ] ## 待办标题"), "task heading survives Markdown projection")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-import.png")
    print(
      "PASS native Markdown/TextBundle open: copied image, table alignment, task heading, math, native edit/undo/redo, Save As/reopen and source isolation."
    )
  }
}

extension NativeApp {
  func orderedListImportChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kangaroo-typed-list-" + UUID().uuidString)
    let bundle = root.appendingPathComponent("条目.textbundle")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let previous = sessions, previousIndex = activeIndex
    defer {
      sessions = previous; activeIndex = previousIndex; render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ result: Bool, _ message: String) throws {
      if !result { throw BundleFailure("Ordered-list import: " + message) }
    }
    func marker(_ path: [Int]) throws -> (String, CGFloat) {
      guard let row = formulaGapContainers[path] as? NSStackView,
        let lane = row.arrangedSubviews.first, let label = lane.subviews.first as? NSTextField
      else { throw BundleFailure("Missing ordered-list marker at \(path)") }
      let measured = (label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width
      try check(label.frame.width >= ceil(measured), "clipped " + label.stringValue)
      let paragraph = row.arrangedSubviews[1]
      try check(abs(paragraph.frame.minX - 40) < 1, "typed list body must start at 40pt")
      return (label.stringValue, lane.frame.width)
    }
    let sourceText = "VIII. 八\n  z) 子项\n  aa) 下一项\nIX. 九\n\n正文 a. 原文"
    let file = root.appendingPathComponent("字母罗马.md")
    for source in [file, bundle] {
      let markdown = source == bundle ? bundle.appendingPathComponent("text.md") : source
      try Data(sourceText.utf8).write(to: markdown)
      sessions = []; activeIndex = 0; open(source)
      guard let session = current else { throw BundleFailure("Ordered-list import did not open") }
      window.contentView?.layoutSubtreeIfNeeded()
      let first = try marker([0,0]), last = try marker([0,1])
      try check(first.0 == "VIII." && last.0 == "IX." && first.1 == last.1, "Roman marker lane")
      try check(try marker([0,0,1,0]).0 == "z." && marker([0,0,1,1]).0 == "aa.", "alphabetic rollover")
      guard let row = textViews.first(where: { $0.string == "八" }) else { throw BundleFailure("No editable Roman row") }
      restoreSelection(EditorSelection(path: row.nodePath, range: NSRange(location: 0,length: 1)))
      focused!.insertText("编辑", replacementRange: NSRange(location: NSNotFound, length: 0))
      session.undo.undo()
      try check(!session.dirty, "undo imported text")
      session.undo.redo()
      let target = root.appendingPathComponent(source.lastPathComponent + "已编辑.kangaroo")
      try saveCurrentDocumentAs(to: target)
      let text = try String(contentsOf: target.appendingPathComponent("text.md"),encoding: .utf8)
      try check(text.contains("VIII. 编辑") && text.contains("z. 子项") && text.contains("aa. 下一项") && text.contains("IX. 九"), "saved Markdown marker styles")
      sessions = []; activeIndex = 0; open(target); window.contentView?.layoutSubtreeIfNeeded()
      guard let listIndex = current?.document.children.firstIndex(where: { $0.type == "orderedList" }) else {
        throw BundleFailure("Saved bundle lost its ordered list")
      }
      try check(try marker([listIndex,0]).0 == "VIII." && textViews.contains(where: { $0.string == "编辑" }), "saved bundle reopened")
      try check(try String(contentsOf: markdown, encoding:.utf8) == sourceText, "source preserved")
    }
    print("PASS Roman and alphabetic ordered lists in Markdown and TextBundle, marker widths, edit, undo, save and reopen.")
  }
}

extension NativeApp {
  func batchImportChecks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("KangarooBatch-" + UUID().uuidString)
    let source = root.appendingPathComponent("输入")
    let output = root.appendingPathComponent("输出")
    defer { try? fm.removeItem(at: root) }
    func write(_ file: String, _ content: String) throws {
      let url = source.appendingPathComponent(file)
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(content.utf8).write(to: url)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
      guard try condition() else { throw BundleFailure("Batch import: " + name) }
    }
    try fm.createDirectory(at: output.appendingPathComponent("A.kangaroo"), withIntermediateDirectories: true)
    try write("A.md", "[下篇](sub/B%20C.mdown)")
    try write("A.markdown", "Duplicate")
    try write("sub/B C.mdown", "[返回](../A.md)\n\n![共享图片](../shared.png)")
    try write("sub/D.MKD", "D")
    try write("shared.png", "image bytes")
    try write(".ignored.md", "hidden")
    try write("skip.kangaroo/text.md", "skip")
    try write("示例.textbundle/text.md", "TextBundle")
    try fm.createSymbolicLink(at: source.appendingPathComponent("loop"), withDestinationURL: source)
    let batch = BatchImport.markdown(source)
    var progress = 0
    do {
      _ = try batch.run(to: output, workspace: output, check: {
        if progress == 2 { throw CocoaError(.userCancelled) }
      }) { index, _, _ in progress = index }
      throw BundleFailure("Cancellation was ignored")
    } catch let error as CocoaError where error.code == .userCancelled {}
    try check(try fm.contentsOfDirectory(atPath: output.path) == ["A.kangaroo"], "cancelled batch leaves no copies")
    let files = try batch.run(to: output, workspace: output, check: {}) { _, _, _ in }
    try check(files.map(\.lastPathComponent) == ["A 2.kangaroo","A 3.kangaroo","B C.kangaroo","D.kangaroo"], "extensions, collisions, recursion")
    let b = try BundleStore(url: files[2])
    try check(b.warning == nil && files[2].deletingLastPathComponent().lastPathComponent == "sub", "mirror hierarchy \(files) \(String(describing: b.warning))")
    try check(try String(contentsOf: files[2].appendingPathComponent("text.md"), encoding: .utf8).contains("../../A%203.kangaroo"), "backlink to renamed document")
    try check(try String(contentsOf: files[1].appendingPathComponent("text.md"), encoding: .utf8).contains("../sub/B%20C.kangaroo"), "forward link")
    try check(try Data(contentsOf: files[2].appendingPathComponent("attachments/images/shared.png")) == Data("image bytes".utf8), "shared resource")
    let host = NativeApp()
    host.buildWindow()
    host.window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
    defer { host.window.orderOut(nil); host.stopCalendarReminders(); host.stopPomodoroTicker() }
    host.open(files[1])
    guard let origin = host.current else { throw BundleFailure("Missing imported document") }
    let link = NativeLinkContext(range: .init(anchor: 1, head: 3), label: "下篇",
      href: "../sub/B%20C.kangaroo#second", source: nil)
    let context = LinkActionContext(session: origin, document: origin.document, bundle: origin.store.url, link: link)
    try host.openLink(context)
    try host.openLink(context)
    try check(host.current?.store.url.path == files[2].path && host.sessions.count == 2,
      "cross-document link opens and reuses a tab")
    let named = source.appendingPathComponent("示例.textbundle")
    let metadata = source.appendingPathComponent("Metadata")
    try write("Metadata/info.json", #"{"type":"net.daringfireball.markdown"}"#)
    try write("Metadata/text.markdown", "Metadata")
    try write("示例.textbundle/assets/图.png", "PNG")
    try write("示例.textbundle/assets-old", "ad")
    try fm.createDirectory(at: named.appendingPathComponent("assets/图片"), withIntermediateDirectories: true)
    // Expected digest computed by v3.0 textbundle-import.js inspectSource.
    try check(try TextBundleSource.digest(of: named) == "68deecfba0ffa7b4a19576b7132b463268e0b50b0b84fdbb8a71adef5695888d",
      "TextBundle digest matches original, including UTF-16 sort and empty folder")
    let pair = BatchImport.textBundles([named, metadata, named])
    try write("Metadata/document.json", "{}")
    let rejected = Result { try pair.run(to: output, workspace: output, check: {}) { _, _, _ in } }
    try check((try? rejected.get()) == nil && !fm.fileExists(atPath: output.appendingPathComponent("示例.kangaroo").path), "preflight rejects damaged input")
    try fm.removeItem(at: metadata.appendingPathComponent("document.json"))
    let imported = try pair.run(to: output, workspace: output, check: {}) { _, _, _ in }
    try check(imported.count == 2, "named and metadata-only TextBundle")
    let suite = "KangarooTextBundle." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    host.todoPreferences = defaults
    host.rememberImports(imported)
    host.open(named)
    try check(host.current?.store.url.path == imported[0].path, "reopen batch output outside source folder")
    try write("示例.textbundle/assets/图.png", "changed")
    try check(try host.textBundleTarget(named, choose: { _ in .cancel }) == nil, "asset-only change asks for a decision")
    let original = try BundleDestination.inspect(imported[0])
    try check(try host.textBundleTarget(named, choose: { _ in .existing })?.path == imported[0].path, "existing copy")
    let fresh = try host.textBundleTarget(named, choose: { _ in .newCopy })
    try check(try BundleDestination.inspect(imported[0]) == original && fresh != nil && fresh?.path != imported[0].path,
      "reimport leaves original intact")
    defaults.removeObject(forKey: NativeApp.textBundleRegistryKey)
    try check(try host.textBundleTarget(named, choose: { _ in .cancel })?.path == fresh?.path, "sibling lookup without registry")
    try write("Dairy/blocked.md", "blocked")
    let blocked = Result { try batch.run(to: output, workspace: output, check: {}) { _, _, _ in } }
    try check((try? blocked.get()) == nil && !fm.fileExists(atPath: output.appendingPathComponent("Dairy").path), "reserved diary destination")
    print("PASS native batch import: Markdown trees, cross-links, shared assets, TextBundle validation, cancellation, collisions and workspace boundaries.")
  }
}
