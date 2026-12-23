import AppKit
import KangarooCore

extension NativeApp {
  func linkActionChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousHandler = linkSystemActionHandler
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-link-actions-" + UUID().uuidString)
    let store = try BundleStore.create(at: root.appendingPathComponent("links.kangaroo"))
    let session = Session(store)
    let pasteboard = NSPasteboard(
      name: NSPasteboard.Name("native-link-actions-" + UUID().uuidString))
    sessions = [session]
    activeIndex = 0
    var actions: [LinkSystemAction] = []
    linkSystemActionHandler = {
      actions.append($0)
      return true
    }
    defer {
      formatPopover?.close()
      mediaPreview?.close()
      session.undo.removeAllActions()
      linkSystemActionHandler = previousHandler
      sessions = previous
      activeIndex = previousIndex
      pasteboard.releaseGlobally()
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Link actions: " + message) }
    }
    func rejected(_ operation: () throws -> Void, _ message: String) throws {
      do { try operation() } catch { return }
      throw BundleFailure("Link actions: unexpectedly allowed " + message)
    }
    func load(_ href: String) -> BlockTextView {
      let source = EditableLinks.compose(label: "中文链接", href: href)
      var node = JSONValue.text(source)
      node["marks"] = .array([
        .object([
          "type": .string("link"),
          "attrs": .object(["href": .string(MarkdownLinkSource(source)!.href)]),
        ])
      ])
      session.document = .object([
        "type": .string("doc"),
        "content": .array([.object(["type": .string("paragraph"), "content": .array([node])])]),
      ])
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 2, length: 0)))
      return focused!
    }
    func event(
      _ text: BlockTextView, type: NSEvent.EventType, clicks: Int = 1, outside: Bool = false
    ) -> NSEvent {
      window.contentView!.layoutSubtreeIfNeeded()
      let layout = text.layoutManager!
      let container = text.textContainer!
      layout.ensureLayout(for: container)
      let glyph = layout.glyphIndexForCharacter(at: 2)
      let rect = layout.boundingRect(
        forGlyphRange: NSRange(location: glyph, length: 1), in: container)
      var point = NSPoint(
        x: rect.midX + text.textContainerOrigin.x, y: rect.midY + text.textContainerOrigin.y)
      if outside { point.y += 80 }
      return NSEvent.mouseEvent(
        with: type, location: text.convert(point, to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
        pressure: 1)!
    }
    var text = load("https://example.com/a%2Fb")
    let document = session.document
    let single = event(text, type: .leftMouseDown)
    try check(
      !handleLinkDoubleClick(text, event: single) && actions.isEmpty,
      "single click edits without opening")
    text.mouseDown(with: event(text, type: .leftMouseDown, clicks: 2))
    try check(
      actions == [.open(URL(string: "https://example.com/a%2Fb")!)],
      "real double-click callback opens URL once with reserved escapes")
    try check(
      session.document == document && !session.undo.canUndo, "opening does not edit document")
    try check(
      focused!.selectedRange().length == text.string.utf16.count,
      "double click selects complete source")
    try check(
      text.linkSelectionRange == text.selectedRange(), "link selection outline follows source range"
    )
    let webMenu = text.menu(for: event(text, type: .rightMouseDown))!
    try check(
      webMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["打开", "编辑链接", "删除"],
      "web context menu matches original")
    try check(
      linkContextMenu(text, event: event(text, type: .rightMouseDown, outside: true)) == nil,
      "blank area does not target nearest link")
    webMenu.performActionForItem(at: 1)
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    try check(formatPopover?.isShown == true, "actual edit menu opens native editor")
    formatPopover?.close()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-link-actions.png")
    let context = linkActionContext(text, offset: 2)!
    try deleteLink(context)
    try check(
      DocumentModel.plainText(session.document.children).isEmpty, "delete removes source reference")
    session.undo.undo()
    try check(session.document == document, "delete undo exact")
    try check(
      focused!.selectedRange().length == text.string.utf16.count, "delete undo restores selection")
    session.undo.redo()
    try check(DocumentModel.plainText(session.document.children).isEmpty, "delete redo")
    try rejected({ try deleteLink(context) }, "stale context mutation")

    let directory = store.url.appendingPathComponent("attachments")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("中文 file.txt")
    try Data("附件内容".utf8).write(to: file)
    text = load("attachments/中文 file.txt")
    var fileContext = linkActionContext(text, offset: 2)!
    let fileMenu = text.menu(for: event(text, type: .rightMouseDown))!
    try check(
      fileMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "打开", "编辑链接", "复制附件", "选择应用打开", "打开所在目录", "删除",
      ], "file context menu matches original")
    try check(
      fileMenu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil },
      "all native menu icons resolve")
    actions = []
    try openLink(fileContext)
    try revealLink(fileContext)
    try check(
      actions == [.open(file.standardizedFileURL), .reveal(file.standardizedFileURL)],
      "local file opens and reveals correct path")
    try copyLinkFile(fileContext, pasteboard: pasteboard)
    let copied = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
    try check(copied?.first?.path == file.path, "native file clipboard carries file URL")
    let application = root.appendingPathComponent("Fixture.app")
    try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
    try openLink(fileContext, with: application)
    try check(
      actions.last == .openWith(file.standardizedFileURL, application: application),
      "chosen application receives path without shell interpolation")
    let beforeDelete = try Data(contentsOf: file)
    try deleteLink(fileContext)
    try check(
      try Data(contentsOf: file) == beforeDelete, "link deletion does not delete attachment bytes")

    for name in ["保存后 #100%.bin", "问号?.txt", "中文空格.txt"] {
      let relative = "attachments/" + name
      let actual = store.url.appendingPathComponent(relative)
      try Data([0, 255]).write(to: actual)
      text = load(relative)
      let encodedContext = linkActionContext(text, offset: 2)!
      actions = []
      try check(try resolvedLink(encodedContext) == .file(actual),
        "encoded attachment resolution: href=\(encodedContext.link.href), actual=\(actual.path), resolved=\(String(describing: try resolvedLink(encodedContext)))")
      try openLink(encodedContext)
      try revealLink(encodedContext)
      try check(
        actions == [.open(actual), .reveal(actual)],
        "saved encoded attachment opens same path as staged preview")
      try copyLinkFile(encodedContext, pasteboard: pasteboard)
      try check(
        (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first == actual,
        "saved special-character link copies actual file URL")
    }

    session.stagedAssets["attachments/staged.txt"] = Data("尚未保存".utf8)
    text = load("attachments/staged.txt")
    fileContext = linkActionContext(text, offset: 2)!
    actions = []
    try openLink(fileContext)
    let temporary = try existingLinkFile(fileContext)
    try check(
      actions == [.open(temporary)]
        && !FileManager.default.fileExists(
          atPath: directory.appendingPathComponent("staged.txt").path),
      "staged link opens preview without saving")
    try copyLinkFile(
      fileContext, pasteboard: pasteboard, cacheDirectory: root.appendingPathComponent("clipboard"))
    let snapshot = (pasteboard.readObjects(forClasses: [NSURL.self]) as! [URL])[0]
    try FileManager.default.removeItem(at: session.previewDirectory)
    session.stagedAssets = [:]
    try check(
      try Data(contentsOf: snapshot) == Data("尚未保存".utf8),
      "copied staged file survives session preview removal")
    actions = []
    try rejected({ try openLink(fileContext) }, "missing staged file")
    try check(actions.isEmpty, "missing files never launch system operation")
    let missingMenu = linkMenu(fileContext)
    try check(
      !missingMenu.items.contains { $0.title == "打开所在目录" }, "missing file has no reveal action")

    for href in ["javascript:alert(1)", "data:text/plain,hello", "#heading"] {
      text = load(href)
      let blocked = linkActionContext(text, offset: 2)!
      try check(linkMenu(blocked).items.first?.isEnabled == false, "non-opening target disabled")
      actions = []
      try openLink(blocked)
      try check(actions.isEmpty, "non-opening target never launches")
    }
    text = load("https://example.org")
    let target = linkActionContext(text, offset: 2)!
    linkSystemActionHandler = { _ in false }
    try rejected({ try openLink(target) }, "system opening failure")
    linkSystemActionHandler = {
      actions.append($0)
      return true
    }
    try store.save(session.document)
    var manifest = store.manifest
    manifest["formatVersion"] = .number(99)
    try manifest.encoded().write(to: store.url.appendingPathComponent("manifest.json"))
    let readonly = Session(try BundleStore(url: store.url))
    sessions = [readonly]
    activeIndex = 0
    render()
    let readonlyContext = linkActionContext(textViews[0], offset: 2)!
    let readonlyMenu = linkMenu(readonlyContext)
    try check(
      readonly.store.warning != nil && readonlyMenu.items.first!.isEnabled,
      "readonly link can still open")
    try check(
      readonlyMenu.items.filter { ["编辑链接", "删除"].contains($0.title) }.allSatisfy { !$0.isEnabled },
      "readonly mutations disabled")
    try rejected({ try deleteLink(readonlyContext) }, "readonly deletion")
    print(
      "PASS native link actions: double-click hit testing, context menu, editing, file/web opening dispatch, file clipboard, staged-file lifetime, reveal, chosen app, deletion undo, stale/missing/readonly handling."
    )
  }
}
