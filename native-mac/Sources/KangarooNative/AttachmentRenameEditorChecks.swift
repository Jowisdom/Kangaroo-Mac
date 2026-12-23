import AppKit
import KangarooCore

extension NativeApp {
  func checkRenameMouseEditing(_ editor: AttachmentNameEditor, originalName: String, location: String) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    guard let text = editor.field.currentEditor() as? NSTextView else {
      throw BundleFailure("Missing name editor in " + location)
    }
    func point(_ offset: Int) -> NSPoint {
      let rect = text.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
      return window.convertPoint(fromScreen: NSPoint(x: rect.minX + 0.5, y: rect.midY))
    }
    func event(_ type: NSEvent.EventType, _ position: NSPoint) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: position, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }
    func dispatchMouseDown(_ point: NSPoint) {
      NSApp.sendEvent(event(.leftMouseDown, point))
      while let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
        until: Date(), inMode: .default, dequeue: true) {
        NSApp.sendEvent(next)
        if next.type == .leftMouseUp { break }
      }
    }
    // The field editor is backed by mutable text storage. Use the fixture
    // name for expectations instead of bridging its string after an edit.
    guard text.string == originalName else { throw BundleFailure("Unexpected initial name in " + location) }
    let first = point(1)
    window.postEvent(event(.leftMouseUp, first), atStart: true)
    dispatchMouseDown(first)
    guard editor.field.currentEditor() === text, window.firstResponder === text,
      text.selectedRange() == NSRange(location: 1, length: 0) else {
      throw BundleFailure("Click in " + location + " lost the name editor or missed the caret")
    }
    text.insertText("中", replacementRange: text.selectedRange())
    let expected = (originalName as NSString).replacingCharacters(in: NSRange(location: 1, length: 0), with: "中")
    guard text.string == expected else { throw BundleFailure("Insertion failed in " + location) }
    let end = point(3)
    window.postEvent(event(.leftMouseUp, end), atStart: true)
    window.postEvent(event(.leftMouseDragged, end), atStart: true)
    dispatchMouseDown(point(1))
    guard editor.field.currentEditor() === text, text.selectedRange() == NSRange(location: 1, length: 2) else {
      throw BundleFailure("Drag in " + location + " failed to select filename characters")
    }
    text.insertText("改", replacementRange: text.selectedRange())
    let replaced = (originalName as NSString).replacingCharacters(in: NSRange(location: 1, length: 1), with: "改")
    guard text.string == replaced else { throw BundleFailure("Selection replacement failed in " + location) }
    print("PASS native filename click, insertion, drag selection and replacement in", location)
  }

  func attachmentRenameEditorChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousAuto = automaticSavingEnabled
    let previousDelay = automaticSaveDelay
    let attachmentPaneWasOpen = attachmentPane.superview != nil
    if !attachmentPaneWasOpen { attachmentPaneButton?.performClick(nil) }
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-rename-" + UUID().uuidString)
    let fm = FileManager.default
    let previousErrorHandler = attachmentRenameErrorHandler
    var errors: [Error] = []
    attachmentRenameErrorHandler = { errors.append($0) }
    defer {
      attachmentRenameErrorHandler = previousErrorHandler
      attachmentNameEditor?.dismiss()
      attachmentNameEditor = nil
      sessions.forEach { $0.undo.removeAllActions() }
      sessions = previous
      activeIndex = previousIndex
      automaticSavingEnabled = previousAuto
      automaticSaveDelay = previousDelay
      cancelAutomaticSaveTimer()
      render()
      if !attachmentPaneWasOpen { attachmentPaneButton?.performClick(nil) }
      try? fm.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Attachment rename UI: " + label) }
    }
    let a = Session(try BundleStore.create(at: root.appendingPathComponent("rename.kangaroo")))
    sessions = [a]
    activeIndex = 0
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    let bytes = Data([0, 255, 10])
    try insertAssets([("测试 100%.bin", bytes)])
    let imported = a.document
    let oldPath = try DocumentAssets.relativePath(imported.children[0]["attrs"]["href"].string)!
    let row = attachments.arrangedSubviews.compactMap { $0 as? AttachmentSidebarButton }.first!
    try check(row.canRename, "sidebar exposes rename")
    row.renameAttachment()
    try check(
      attachmentNameEditor != nil && window.firstResponder is NSTextView,
      "inline native name editor receives focus")
    window.contentView?.layoutSubtreeIfNeeded()
    let inlineView = window.contentView!
    let inlineBitmap = inlineView.bitmapImageRepForCachingDisplay(in: inlineView.bounds)!
    inlineView.cacheDisplay(in: inlineView.bounds, to: inlineBitmap)
    try inlineBitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-rename-inline.png"))
    try checkRenameMouseEditing(attachmentNameEditor!, originalName: "测试 100%.bin", location: "sidebar")
    _ = attachmentNameEditor!.control(
      attachmentNameEditor!.field,
      textView: attachmentNameEditor!.field.currentEditor() as! NSTextView,
      doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    try check(
      attachmentNameEditor == nil && a.document == imported, "Escape cancels without editing")
    guard let card = mediaViews.first(where: { $0.path == [0] }) else {
      throw BundleFailure("Missing file card")
    }
    selectMedia(card.path)
    card.renameFile()
    guard let cardEditor = attachmentNameEditor else { throw BundleFailure("Missing card editor") }
    try checkRenameMouseEditing(cardEditor, originalName: "测试 100%.bin", location: "card")
    (cardEditor.field.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try check(attachmentNameEditor == nil && a.stagedTree.files["attachments/测改 100%.bin"] == bytes,
      "Return commits the name edited by mouse without changing its extension")
    a.undo.undo()
    try check(a.document == imported && a.stagedTree.files[oldPath] == bytes, "undo after editing in filename")
    attachmentRows.first?.renameAttachment()
    guard let reopened = attachmentNameEditor else { throw BundleFailure("Attachment rename UI: reopen after Escape") }
    reopened.field.stringValue = "改名 #%.bin"
    reopened.submit()
    let firstRename = a.document
    let newPath = "attachments/改名 #%.bin"
    try check(
      a.stagedTree.files[newPath] == bytes && a.stagedTree.files[oldPath] == nil,
      "unsaved rename remaps bytes")
    try check(
      firstRename.children[0]["attrs"]["id"] == imported.children[0]["attrs"]["id"],
      "rename keeps node identity")
    try check(
      firstRename.children[0]["attrs"]["label"] == .string("改名 #%.bin"),
      "rename updates display label")
    a.undo.undo()
    try check(a.document == imported && a.stagedTree.files[oldPath] == bytes, "unsaved rename undo")
    a.undo.redo()
    try check(
      a.document == firstRename && a.stagedTree.files[newPath] == bytes, "unsaved rename redo")
    try check(saveSession(a), "save staged rename")
    try check(
      try Data(contentsOf: a.store.url.appendingPathComponent(newPath)) == bytes,
      "renamed bytes committed")
    a.undo.undo()
    try check(
      a.document == imported
        && fm.fileExists(atPath: a.store.url.appendingPathComponent(oldPath).path),
      "undo after save renames actual file")
    a.undo.redo()
    try check(
      a.document == firstRename
        && fm.fileExists(atPath: a.store.url.appendingPathComponent(newPath).path),
      "redo after save renames actual file")
    try check(
      try BundleStore(url: a.store.url).originalDocument == a.document,
      "rename commits matching document")
    var linked = JSONValue.text(
      EditableLinks.compose(
        label: "引用", href: a.store.url.appendingPathComponent(newPath).absoluteString))
    linked["marks"] = .array([
      .object([
        "type": .string("link"),
        "attrs": .object([
          "href": .string(a.store.url.appendingPathComponent(newPath).absoluteString)
        ]),
      ])
    ])
    var withLink = a.document
    withLink["content"] = .array(
      withLink.children + [.object(["type": .string("paragraph"), "content": .array([linked])])])
    change(withLink, session: a, rerender: true)
    try renameAttachment(newPath, to: "再次.bin", session: a)
    try check(
      a.document.children.last!.children[0]["marks"].array[0]["attrs"]["href"].string.contains(
        "%E5%86%8D%E6%AC%A1.bin"), "absolute document references update")
    a.undo.undo()
    try check(a.document == withLink, "rename undo restores original absolute reference and label")
    a.undo.redo()
    let occupiedOld = a.store.url.appendingPathComponent(newPath)
    try Data([8]).write(to: occupiedOld)
    let beforeUndoFailure = a.document
    a.undo.undo()
    try check(
      errors.count == 1 && a.undo.canUndo && a.document == beforeUndoFailure,
      "failed undo retains history for retry")
    try check(
      try Data(contentsOf: occupiedOld) == Data([8]), "undo collision preserves external file")
    try fm.removeItem(at: occupiedOld)
    a.undo.undo()
    try check(a.document == withLink && a.undo.canRedo, "undo retries after resolving collision")
    let occupiedRedo = a.store.url.appendingPathComponent("attachments/再次.bin")
    try Data([7]).write(to: occupiedRedo)
    a.undo.redo()
    try check(
      errors.count == 2 && a.undo.canRedo && a.document == withLink,
      "failed redo retains history for retry")
    try fm.removeItem(at: occupiedRedo)
    a.undo.redo()
    try check(a.document == beforeUndoFailure, "redo retries after resolving collision")
    let collision = a.store.url.appendingPathComponent("attachments/collision.bin")
    try Data([9]).write(to: collision)
    let beforeFailure = a.document
    var rejected = false
    do { try renameAttachment("attachments/再次.bin", to: "collision.bin", session: a) } catch {
      rejected = true
    }
    try check(
      rejected && a.document == beforeFailure && (try Data(contentsOf: collision)) == Data([9]),
      "same-name file is never overwritten")
    let folder = root.appendingPathComponent("folder")
    try fm.createDirectory(
      at: folder.appendingPathComponent("空目录"), withIntermediateDirectories: true)
    try bytes.write(to: folder.appendingPathComponent("nested.bin"))
    restoreSelection(
      EditorSelection(path: [a.document.children.count - 1], range: NSRange(location: 0, length: 0))
    )
    try importFiles([folder])
    let folderPath = try DocumentAssets.relativePath(
      a.document.children.first(where: { $0["attrs"]["label"].string == "folder" })!["attrs"][
        "href"
      ].string)!
    automaticSavingEnabled = true
    automaticSaveDelay = 0.03
    try renameAttachment(folderPath, to: "中文目录", session: a)
    try check(
      a.stagedTree.directories.contains("attachments/中文目录/空目录"),
      "unsaved folder rename preserves empty child")
    let deadline = Date().addingTimeInterval(5)
    while (a.dirty || !automaticSaveJobs.isEmpty) && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    try check(
      !a.dirty && automaticSaveJobs.isEmpty && a.stagedTree == AssetTree(),
      "staged rename resumes automatic saving")
    automaticSavingEnabled = false
    cancelAutomaticSaveTimer()
    try check(saveSession(a), "save renamed folder")
    try renameAttachment("attachments/中文目录", to: "完成目录", session: a)
    try check(
      fm.fileExists(atPath: a.store.url.appendingPathComponent("attachments/完成目录/空目录").path),
      "saved folder rename")
    a.undo.undo()
    a.undo.redo()
    try check(
      try BundleStore(url: a.store.url).originalDocument == a.document,
      "folder undo/redo remains disk-consistent")
    if let output = ProcessInfo.processInfo.environment["KANGAROO_NATIVE_RENAME_FIXTURE"] {
      try fm.copyItem(at: a.store.url, to: URL(fileURLWithPath: output))
    }
    let readOnlyStore = try BundleStore.create(at: root.appendingPathComponent("readonly.kangaroo"))
    try bytes.write(to: readOnlyStore.url.appendingPathComponent("attachments/readonly.bin"))
    var manifest = readOnlyStore.manifest
    manifest["formatVersion"] = .number(99)
    try manifest.encoded().write(to: readOnlyStore.url.appendingPathComponent("manifest.json"))
    let readOnly = Session(try BundleStore(url: readOnlyStore.url))
    sessions.append(readOnly)
    activeIndex = sessions.count - 1
    render()
    let readonlyRow = attachments.arrangedSubviews.compactMap { $0 as? AttachmentSidebarButton }
      .first!
    readonlyRow.renameAttachment()
    try check(
      !readonlyRow.canRename && attachmentNameEditor == nil,
      "readonly attachment cannot start rename")
    let stale = Session(try BundleStore.create(at: root.appendingPathComponent("stale.kangaroo")))
    sessions.append(stale)
    activeIndex = sessions.count - 1
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try insertAssets([("first.bin", Data([1])), ("second.bin", Data([2]))])
    try check(saveSession(stale), "commit filenames before external removal")
    let paths = try stale.document.children.filter { $0.type == "kangarooAttachment" }.map {
      try DocumentAssets.relativePath($0["attrs"]["href"].string)!
    }
    try fm.removeItem(at: stale.store.url.appendingPathComponent(paths[1]))
    try renameAttachment(
      paths[0], to: URL(fileURLWithPath: paths[1]).lastPathComponent, session: stale)
    try check(
      try Data(contentsOf: stale.store.url.appendingPathComponent(paths[1])) == Data([1]),
      "rename reuses externally vacated name without stale snapshot collision")
    try check(
      stale.stagedTree == AssetTree(), "old destination snapshot cannot shadow renamed file")
    stale.undo.undo()
    stale.undo.redo()
    try check(
      try BundleStore(url: stale.store.url).originalDocument == stale.document,
      "vacated destination undo/redo")
    activeIndex = 0
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    let view = window.contentView!
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-rename.png"))
    print(
      "PASS native attachment rename: inline Return/Escape, staged files/folders, stable IDs, save then undo/redo, disk/document consistency, absolute references, collisions and empty directories"
    )
  }
}
